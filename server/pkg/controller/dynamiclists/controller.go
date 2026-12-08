package dynamiclists

import (
	"context"
	"database/sql"
	"encoding/base64"
	"errors"
	"fmt"
	"maps"
	"slices"
	"strings"
	"sync/atomic"
	"time"

	"github.com/ente/museum/pkg/external/listmonk"
	"github.com/ente/museum/pkg/utils/crypto"
	emailUtil "github.com/ente/museum/pkg/utils/email"
	"github.com/sirupsen/logrus"
	"github.com/spf13/viper"
)

const (
	syncRunningLock = "listmonk_dynamic_lists_sync_running"

	defaultPageSize          = 10000
	defaultMutationBatchSize = 500
	defaultMaxRunDuration    = 3 * time.Hour
	defaultLockSafetyBuffer  = 5 * time.Minute

	emailHashBytesLen   = 32
	emailHashEncodedLen = 44
	emailHashDecodeCap  = 33
)

var (
	ErrNotConfigured  = errors.New("listmonk dynamic lists is not configured")
	ErrSyncDisabled   = errors.New("dynamic list sync is disabled in silent mode")
	ErrNoLists        = errors.New("at least one dynamic list id is required")
	ErrUnknownList    = errors.New("unknown dynamic list")
	ErrSyncInProgress = errors.New("dynamic list sync is already in progress")
	errSyncRunTimeout = errors.New("dynamic list sync exceeded max run duration")
)

type listmonkClient interface {
	GetList(ctx context.Context, listID int) (listmonk.List, error)
	ListSubscribers(ctx context.Context, opts listmonk.ListSubscribersOptions) (listmonk.SubscribersPage, error)
	AddSubscribersToList(ctx context.Context, subscriberIDs []int, listID int) error
	RemoveConfirmedSubscribersFromList(ctx context.Context, subscriberIDs []int, listID int) error
}

type DistributedLocker interface {
	TryLock(lockID string, lockUntil int64) bool
	ReleaseLock(lockID string)
}

type Notifier interface {
	Notify(message string)
}

type listStats struct {
	ListID                    int `json:"listID"`
	EligibleCount             int `json:"eligibleCount"`
	AlreadySubscribed         int `json:"alreadySubscribed"`
	PreservedUnsubscribed     int `json:"preservedUnsubscribed"`
	SkippedUnknownStatus      int `json:"skippedUnknownStatus"`
	SkippedMissingSubscribers int `json:"skippedMissingSubscribers"`
	Added                     int `json:"added"`
	Removed                   int `json:"removed"`
}

type syncSummary struct {
	StartedAt          time.Time
	CompletedAt        time.Time
	PagesFetched       int
	SubscribersScanned int
	Lists              map[int]*listStats
	FailedLists        []int
}

type Controller struct {
	db             *sql.DB
	client         listmonkClient
	locker         DistributedLocker
	notifier       Notifier
	hostName       string
	hashingKey     []byte
	listCriteria   map[int]CriteriaFunc
	pageSize       int
	maxRunDuration time.Duration
	now            func() time.Time
	syncRunning    atomic.Bool
}

func NewController(
	db *sql.DB,
	locker DistributedLocker,
	notifier Notifier,
	hostName string,
	hashingKey []byte,
	credentials listmonk.Credentials,
	staticListIDs []int,
	listBindings map[int]string,
) (*Controller, error) {
	return newController(
		db,
		locker,
		notifier,
		hostName,
		hashingKey,
		credentials,
		staticListIDs,
		listBindings,
		criteriaRegistry(),
	)
}

func newController(
	db *sql.DB,
	locker DistributedLocker,
	notifier Notifier,
	hostName string,
	hashingKey []byte,
	credentials listmonk.Credentials,
	staticListIDs []int,
	listBindings map[int]string,
	registry map[string]CriteriaFunc,
) (*Controller, error) {
	copiedCriteria := make(map[int]CriteriaFunc, len(listBindings))
	for listID, name := range listBindings {
		if listID <= 0 {
			return nil, fmt.Errorf("dynamic list id must be positive, got %d", listID)
		}
		if name == "" {
			return nil, fmt.Errorf("dynamic list %d criteria name cannot be empty", listID)
		}
		fn, ok := registry[name]
		if !ok {
			return nil, fmt.Errorf("dynamic list %d references unknown criteria %q", listID, name)
		}
		if fn == nil {
			return nil, fmt.Errorf("dynamic list criteria %q has nil function", name)
		}
		if slices.Contains(staticListIDs, listID) {
			return nil, fmt.Errorf("dynamic list %d overlaps with static listmonk.list-ids", listID)
		}
		copiedCriteria[listID] = fn
	}

	credentials.BaseURL = strings.TrimSpace(credentials.BaseURL)
	credentials.Username = strings.TrimSpace(credentials.Username)
	credentials.Password = strings.TrimSpace(credentials.Password)

	var client listmonkClient
	if credentials.BaseURL != "" && credentials.Username != "" && credentials.Password != "" {
		client = listmonk.NewClient(credentials)
	}

	return &Controller{
		db:             db,
		client:         client,
		locker:         locker,
		notifier:       notifier,
		hostName:       hostName,
		hashingKey:     hashingKey,
		listCriteria:   copiedCriteria,
		pageSize:       defaultPageSize,
		maxRunDuration: defaultMaxRunDuration,
		now:            time.Now,
	}, nil
}

func (c *Controller) isConfigured() bool {
	return c.client != nil && c.locker != nil && len(c.hashingKey) > 0
}

func (c *Controller) SyncAllScheduled() {
	logger := logrus.WithField("req_ctx", "listmonk_dynamic_lists_cron")
	silent := viper.GetBool("internal.silent")
	configured := c.isConfigured()
	listCount := len(c.listCriteria)
	if silent || !configured || listCount == 0 {
		logger.WithFields(logrus.Fields{
			"silent":     silent,
			"configured": configured,
			"list_count": listCount,
		}).Info("Skipping dynamic listmonk sync")
		return
	}

	runCtx, release, ok := c.acquireSyncLock()
	if !ok {
		logger.Info("Skipping dynamic listmonk sync because another sync is already running")
		return
	}
	c.executeLockedSync(runCtx, release, "cron", "cron", slices.Sorted(maps.Keys(c.listCriteria)), logger)
}

func (c *Controller) StartAsyncSync(listIDs []int, logger *logrus.Entry) error {
	if viper.GetBool("internal.silent") {
		return ErrSyncDisabled
	}
	if !c.isConfigured() {
		return ErrNotConfigured
	}
	if len(listIDs) == 0 {
		return ErrNoLists
	}

	normalized := slices.Clone(listIDs)
	slices.Sort(normalized)
	normalized = slices.Compact(normalized)

	var unknown []int
	for _, listID := range normalized {
		if _, ok := c.listCriteria[listID]; !ok {
			unknown = append(unknown, listID)
		}
	}
	if len(unknown) > 0 {
		return fmt.Errorf("%w: %v", ErrUnknownList, unknown)
	}

	runCtx, release, ok := c.acquireSyncLock()
	if !ok {
		return ErrSyncInProgress
	}

	if logger == nil {
		logger = logrus.WithField("list_ids", normalized)
	}

	go c.executeLockedSync(runCtx, release, "manual", "async", normalized, logger)
	return nil
}

func (c *Controller) executeLockedSync(
	runCtx context.Context,
	release func(),
	trigger string,
	logKind string,
	listIDs []int,
	logger *logrus.Entry,
) {
	defer release()
	defer func() {
		if r := recover(); r != nil {
			logger.WithField("panic", r).Errorf("Dynamic listmonk %s sync panicked", logKind)
			c.notifyFailure(trigger+" sync panicked", listIDs)
		}
	}()

	summary, err := c.runSync(runCtx, listIDs, logger)
	c.logAndNotify(logger, trigger, logKind, summary, listIDs, err)
}

func (c *Controller) acquireSyncLock() (context.Context, func(), bool) {
	if !c.syncRunning.CompareAndSwap(false, true) {
		return nil, nil, false
	}

	runStart := c.now()
	runDeadline := runStart.Add(c.maxRunDuration)
	lockUntil := runDeadline.Add(defaultLockSafetyBuffer)
	if !c.locker.TryLock(syncRunningLock, lockUntil.UnixMicro()) {
		c.syncRunning.Store(false)
		return nil, nil, false
	}

	remaining := runDeadline.Sub(c.now())
	runCtx, cancel := context.WithTimeoutCause(context.Background(), remaining, errSyncRunTimeout)

	release := func() {
		cancel()
		if c.now().Before(lockUntil) {
			c.locker.ReleaseLock(syncRunningLock)
		}
		c.syncRunning.Store(false)
	}

	return runCtx, release, true
}

type targetSyncState struct {
	listID    int
	eligible  map[[32]byte]bool
	stats     *listStats
	additions []int
	removals  []int
	failed    bool
}

func (c *Controller) runSync(
	ctx context.Context,
	listIDs []int,
	logger *logrus.Entry,
) (summary syncSummary, err error) {
	summary = syncSummary{
		StartedAt: c.now(),
		Lists:     make(map[int]*listStats, len(listIDs)),
	}
	defer func() {
		summary.CompletedAt = c.now()
	}()

	targets, failedLists, prepErr := c.prepareTargets(ctx, listIDs, logger)
	summary.FailedLists = failedLists
	for _, t := range targets {
		summary.Lists[t.listID] = t.stats
	}
	if cause := context.Cause(ctx); cause != nil {
		return summary, cause
	}
	if len(targets) == 0 {
		return summary, prepErr
	}

	scanErr := c.scanAndReconcile(ctx, targets, &summary, logger)
	slices.Sort(summary.FailedLists)
	return summary, errors.Join(prepErr, scanErr)
}

func (c *Controller) prepareTargets(
	ctx context.Context,
	listIDs []int,
	logger *logrus.Entry,
) ([]*targetSyncState, []int, error) {
	targets := make([]*targetSyncState, 0, len(listIDs))
	var failedLists []int
	var errs []error

	for _, listID := range listIDs {
		if cause := context.Cause(ctx); cause != nil {
			return targets, failedLists, cause
		}
		var target *targetSyncState
		stageErr := c.validateTargetList(ctx, listID)
		if stageErr == nil {
			target, stageErr = c.loadEligibleSet(ctx, listID)
		}
		if stageErr != nil {
			if cause := context.Cause(ctx); cause != nil {
				return targets, failedLists, cause
			}
			if logger != nil {
				logger.WithError(stageErr).WithField("list_id", listID).Error("Skipping dynamic list due to preparation failure")
			}
			failedLists = append(failedLists, listID)
			errs = append(errs, stageErr)
			continue
		}
		targets = append(targets, target)
	}

	return targets, failedLists, errors.Join(errs...)
}

func (c *Controller) validateTargetList(ctx context.Context, listID int) error {
	list, err := c.client.GetList(ctx, listID)
	if err != nil {
		return fmt.Errorf("validate list %d: %w", listID, err)
	}
	if list.ID != listID {
		return fmt.Errorf("list %d returned unexpected id %d", listID, list.ID)
	}
	if list.Status != "active" {
		return fmt.Errorf("list %d status is %q, expected active", listID, list.Status)
	}
	if list.Type != "private" {
		return fmt.Errorf("list %d type is %q, expected private", listID, list.Type)
	}
	if list.OptIn != "single" {
		return fmt.Errorf("list %d optin is %q, expected single", listID, list.OptIn)
	}
	return nil
}

func (c *Controller) loadEligibleSet(
	ctx context.Context,
	listID int,
) (*targetSyncState, error) {
	criteriaFn, ok := c.listCriteria[listID]
	if !ok {
		return nil, ErrUnknownList
	}
	hashes, err := criteriaFn(ctx, c.db)
	if err != nil {
		return nil, fmt.Errorf("evaluate criteria for list %d: %w", listID, err)
	}

	eligible := make(map[[32]byte]bool, len(hashes))
	invalidHashes := 0
	for _, encoded := range hashes {
		key, ok := decodeEmailHash(encoded)
		if !ok {
			invalidHashes++
			continue
		}
		eligible[key] = false
	}
	if invalidHashes > 0 {
		return nil, fmt.Errorf("criteria for list %d returned %d malformed email hash(es)", listID, invalidHashes)
	}
	return &targetSyncState{
		listID:   listID,
		eligible: eligible,
		stats: &listStats{
			ListID:        listID,
			EligibleCount: len(eligible),
		},
	}, nil
}

func decodeEmailHash(encoded string) ([32]byte, bool) {
	if len(encoded) != emailHashEncodedLen {
		return [32]byte{}, false
	}
	var src [emailHashEncodedLen]byte
	copy(src[:], encoded)
	var dst [emailHashDecodeCap]byte
	n, err := base64.StdEncoding.Decode(dst[:], src[:])
	if err != nil || n != emailHashBytesLen {
		return [32]byte{}, false
	}
	var key [32]byte
	copy(key[:], dst[:emailHashBytesLen])
	return key, true
}

func (c *Controller) scanAndReconcile(
	ctx context.Context,
	targets []*targetSyncState,
	summary *syncSummary,
	logger *logrus.Entry,
) error {
	hasher, err := crypto.NewHasher(c.hashingKey)
	if err != nil {
		return fmt.Errorf("create email hasher: %w", err)
	}

	afterID := 0
	pageNum := 1
	activeTargets := len(targets)
	var mutationErrs []error

	for activeTargets > 0 {
		page, err := c.client.ListSubscribers(ctx, listmonk.ListSubscribersOptions{
			Page:    1,
			PerPage: c.pageSize,
			Order:   "asc",
			AfterID: afterID,
		})
		if err != nil {
			return errors.Join(append(mutationErrs, fmt.Errorf("fetch listmonk subscribers page %d: %w", pageNum, err))...)
		}

		summary.PagesFetched++
		if len(page.Results) == 0 {
			break
		}

		for _, t := range targets {
			if t.failed {
				continue
			}
			t.additions = t.additions[:0]
			t.removals = t.removals[:0]
		}
		prevID := afterID

		for _, sub := range page.Results {
			summary.SubscribersScanned++
			if sub.ID <= prevID {
				orderErr := fmt.Errorf("listmonk subscriber id %d is not strictly ascending after %d on page %d", sub.ID, prevID, pageNum)
				return errors.Join(append(mutationErrs, orderErr)...)
			}
			prevID = sub.ID

			normalizedEmail := emailUtil.NormalizeEmail(sub.Email)
			if normalizedEmail == "" {
				continue
			}
			hashBytes := hasher.SumBytes(normalizedEmail)

			for _, t := range targets {
				if t.failed {
					continue
				}
				_, isEligible := t.eligible[hashBytes]
				if isEligible {
					t.eligible[hashBytes] = true
				}
				status, inList := findSubscriberListStatus(sub, t.listID)
				switch {
				case !inList:
					if isEligible {
						t.additions = append(t.additions, sub.ID)
					}
				case status == "unsubscribed":
					t.stats.PreservedUnsubscribed++
				case isEligible:
					t.stats.AlreadySubscribed++
				case status == "confirmed":
					t.removals = append(t.removals, sub.ID)
				default:
					t.stats.SkippedUnknownStatus++
				}
			}
		}

		for _, t := range targets {
			if t.failed {
				continue
			}
			added, mutErr := c.applyBatched(ctx, t.additions, t.listID, "add subscribers to", c.client.AddSubscribersToList)
			t.stats.Added += added
			if mutErr == nil {
				var removed int
				removed, mutErr = c.applyBatched(ctx, t.removals, t.listID, "remove subscribers from", c.client.RemoveConfirmedSubscribersFromList)
				t.stats.Removed += removed
			}
			if mutErr != nil {
				if cause := context.Cause(ctx); cause != nil {
					return errors.Join(append(mutationErrs, cause)...)
				}
				t.failed = true
				activeTargets--
				summary.FailedLists = append(summary.FailedLists, t.listID)
				mutationErrs = append(mutationErrs, mutErr)
				if logger != nil {
					logger.WithError(mutErr).WithField("list_id", t.listID).Error("Skipping dynamic list due to mutation failure")
				}
			}
		}

		if activeTargets == 0 {
			break
		}

		effectivePerPage := c.pageSize
		if page.PerPage > 0 {
			effectivePerPage = page.PerPage
		}
		if len(page.Results) < effectivePerPage {
			break
		}
		pageNum++
		afterID = prevID
	}

	for _, t := range targets {
		if t.failed {
			continue
		}
		for _, seen := range t.eligible {
			if !seen {
				t.stats.SkippedMissingSubscribers++
			}
		}
	}

	return errors.Join(mutationErrs...)
}

func (c *Controller) applyBatched(
	ctx context.Context,
	ids []int,
	listID int,
	opDesc string,
	fn func(context.Context, []int, int) error,
) (int, error) {
	applied := 0
	for chunk := range slices.Chunk(ids, defaultMutationBatchSize) {
		if err := fn(ctx, chunk, listID); err != nil {
			return applied, fmt.Errorf("%s list %d: %w", opDesc, listID, err)
		}
		applied += len(chunk)
	}
	return applied, nil
}

func findSubscriberListStatus(sub listmonk.Subscriber, listID int) (string, bool) {
	for _, l := range sub.Lists {
		if l.ID == listID {
			return l.Status, true
		}
	}
	return "", false
}

func (c *Controller) logAndNotify(logger *logrus.Entry, trigger string, logKind string, summary syncSummary, listIDs []int, err error) {
	durationMs := summary.CompletedAt.Sub(summary.StartedAt).Milliseconds()
	perList := make([]listStats, 0, len(listIDs))
	var added, removed, missing, preserved int
	for _, listID := range listIDs {
		if stats, ok := summary.Lists[listID]; ok {
			perList = append(perList, *stats)
			added += stats.Added
			removed += stats.Removed
			missing += stats.SkippedMissingSubscribers
			preserved += stats.PreservedUnsubscribed
		}
	}

	fields := logrus.Fields{
		"trigger":             trigger,
		"pages_fetched":       summary.PagesFetched,
		"subscribers_scanned": summary.SubscribersScanned,
		"duration_ms":         durationMs,
		"lists":               perList,
	}
	if err == nil {
		logger.WithFields(fields).Info("Completed dynamic listmonk sync")
		if c.notifier != nil {
			c.notifier.Notify(fmt.Sprintf(
				"Dynamic Listmonk sync (%s) completed on `%s`: lists=%v, scanned=%d, added=%d, removed=%d, skipped_missing=%d, preserved_unsubscribed=%d, duration_ms=%d",
				trigger, c.hostName, listIDs, summary.SubscribersScanned, added, removed, missing, preserved, durationMs,
			))
		}
		return
	}

	if len(summary.FailedLists) > 0 {
		fields["failed_lists"] = summary.FailedLists
	}
	logger.WithFields(fields).WithError(err).Errorf("Dynamic listmonk %s sync failed", logKind)

	if c.notifier != nil {
		failedPart := ""
		if len(summary.FailedLists) > 0 {
			failedPart = fmt.Sprintf("failed_lists=%v, ", summary.FailedLists)
		}
		c.notifier.Notify(fmt.Sprintf(
			"Dynamic Listmonk %s sync failed on `%s`: lists=%v, %spages_fetched=%d, scanned=%d, added=%d, removed=%d, duration_ms=%d",
			trigger, c.hostName, listIDs, failedPart, summary.PagesFetched, summary.SubscribersScanned, added, removed, durationMs,
		))
	}
}

func (c *Controller) notifyFailure(reason string, listIDs []int) {
	if c.notifier == nil {
		return
	}
	c.notifier.Notify(fmt.Sprintf("Dynamic Listmonk %s on `%s` for lists %v", reason, c.hostName, listIDs))
}
