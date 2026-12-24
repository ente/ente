package dynamiclists

import (
	"bytes"
	"context"
	"database/sql"
	"errors"
	"fmt"
	"net/http"
	"slices"
	"sort"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/ente/museum/pkg/external/listmonk"
	"github.com/ente/museum/pkg/utils/crypto"
	"github.com/sirupsen/logrus"
	"github.com/spf13/viper"
	"github.com/stretchr/testify/require"
)

type syncBuffer struct {
	mu  sync.Mutex
	buf bytes.Buffer
}

func (b *syncBuffer) Write(p []byte) (int, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.buf.Write(p)
}

func (b *syncBuffer) String() string {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.buf.String()
}

func attachLogCapture(t *testing.T) *syncBuffer {
	t.Helper()
	buf := &syncBuffer{}
	origOut := logrus.StandardLogger().Out
	logrus.SetOutput(buf)
	t.Cleanup(func() {
		logrus.SetOutput(origOut)
	})
	return buf
}

type fakeNotifier struct {
	mu       sync.Mutex
	messages []string
}

func (n *fakeNotifier) Notify(message string) {
	n.mu.Lock()
	defer n.mu.Unlock()
	n.messages = append(n.messages, message)
}

func (n *fakeNotifier) dumpAll() string {
	n.mu.Lock()
	defer n.mu.Unlock()
	return strings.Join(n.messages, "\n")
}

type fakeLocker struct {
	mu            sync.Mutex
	locks         map[string]int64
	tryLockCalls  int
	lastLockUntil int64
	releasedLocks []string
	onTryLock     func()
}

func newFakeLocker() *fakeLocker {
	return &fakeLocker{locks: make(map[string]int64)}
}

func (l *fakeLocker) TryLock(lockID string, lockUntil int64) bool {
	l.mu.Lock()
	defer l.mu.Unlock()
	l.tryLockCalls++
	if existing, ok := l.locks[lockID]; ok && existing >= time.Now().UnixMicro() {
		return false
	}
	l.locks[lockID] = lockUntil
	l.lastLockUntil = lockUntil
	if l.onTryLock != nil {
		l.onTryLock()
	}
	return true
}

func (l *fakeLocker) ReleaseLock(lockID string) {
	l.mu.Lock()
	defer l.mu.Unlock()
	delete(l.locks, lockID)
	l.releasedLocks = append(l.releasedLocks, lockID)
}

func (l *fakeLocker) isLocked(lockID string) bool {
	l.mu.Lock()
	defer l.mu.Unlock()
	_, ok := l.locks[lockID]
	return ok
}

func (l *fakeLocker) stats() (tryCalls int, lastUntil int64, released []string) {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.tryLockCalls, l.lastLockUntil, append([]string(nil), l.releasedLocks...)
}

type mockSubscriberRecord struct {
	id     int
	email  string
	status string
	lists  map[int]string
}

type mockListmonk struct {
	mu                sync.Mutex
	lists             map[int]listmonk.List
	subscribers       map[int]*mockSubscriberRecord
	forbidKeyset      bool
	forbidRemove      bool
	addErrByList      map[int]error
	removeErrByList   map[int]error
	listRequests      []listmonk.ListSubscribersOptions
	onAdd             func(ctx context.Context) error
	addCallsCount     int
	removeCallsCount  int
	addCallsByList    map[int]int
	removeCallsByList map[int]int
	reverseIDs        bool
}

func newMockListmonk() *mockListmonk {
	return &mockListmonk{
		lists:             make(map[int]listmonk.List),
		subscribers:       make(map[int]*mockSubscriberRecord),
		addErrByList:      make(map[int]error),
		removeErrByList:   make(map[int]error),
		addCallsByList:    make(map[int]int),
		removeCallsByList: make(map[int]int),
	}
}

func (m *mockListmonk) GetList(ctx context.Context, listID int) (listmonk.List, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	l, ok := m.lists[listID]
	if !ok {
		return listmonk.List{}, &listmonk.APIError{Op: "get_list", StatusCode: http.StatusNotFound, Err: listmonk.ErrListNotFound}
	}
	return l, nil
}

func (m *mockListmonk) ListSubscribers(ctx context.Context, opts listmonk.ListSubscribersOptions) (listmonk.SubscribersPage, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.listRequests = append(m.listRequests, opts)
	if opts.AfterID > 0 && m.forbidKeyset {
		return listmonk.SubscribersPage{}, &listmonk.APIError{Op: "list_subscribers", StatusCode: http.StatusForbidden, Err: listmonk.ErrForbidden}
	}

	ids := make([]int, 0, len(m.subscribers))
	for id := range m.subscribers {
		if opts.AfterID > 0 && id <= opts.AfterID {
			continue
		}
		ids = append(ids, id)
	}
	sort.Ints(ids)
	if opts.Order != "asc" || m.reverseIDs {
		slices.Reverse(ids)
	}

	perPage := opts.PerPage
	if perPage <= 0 {
		perPage = 100
	}
	sliceIDs := ids[:min(perPage, len(ids))]

	results := make([]listmonk.Subscriber, 0, len(sliceIDs))
	for _, id := range sliceIDs {
		rec := m.subscribers[id]
		lists := make([]listmonk.SubscriberList, 0, len(rec.lists))
		for lid, st := range rec.lists {
			lists = append(lists, listmonk.SubscriberList{
				ID:     lid,
				Status: st,
				OptIn:  "single",
			})
		}
		results = append(results, listmonk.Subscriber{
			ID:     rec.id,
			Email:  rec.email,
			Status: rec.status,
			Lists:  lists,
		})
	}

	return listmonk.SubscribersPage{
		Results: results,
		Total:   len(m.subscribers),
		Page:    opts.Page,
		PerPage: perPage,
	}, nil
}

func (m *mockListmonk) AddSubscribersToList(ctx context.Context, subscriberIDs []int, listID int) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.addCallsCount++
	m.addCallsByList[listID]++
	if err := m.addErrByList[listID]; err != nil {
		return err
	}
	if m.onAdd != nil {
		if err := m.onAdd(ctx); err != nil {
			return err
		}
	}
	for _, id := range subscriberIDs {
		if rec, ok := m.subscribers[id]; ok {
			if rec.lists == nil {
				rec.lists = make(map[int]string)
			}
			if _, exists := rec.lists[listID]; !exists {
				rec.lists[listID] = "confirmed"
			}
		}
	}
	return nil
}

func (m *mockListmonk) RemoveConfirmedSubscribersFromList(ctx context.Context, subscriberIDs []int, listID int) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.forbidRemove {
		return &listmonk.APIError{Op: "remove_confirmed_subscribers_from_list", StatusCode: http.StatusForbidden, Err: listmonk.ErrForbidden}
	}
	m.removeCallsCount++
	m.removeCallsByList[listID]++
	if err := m.removeErrByList[listID]; err != nil {
		return err
	}
	for _, id := range subscriberIDs {
		if rec, ok := m.subscribers[id]; ok && rec.lists[listID] == "confirmed" {
			delete(rec.lists, listID)
		}
	}
	return nil
}

func testHashingKey() []byte {
	key := make([]byte, 64)
	for i := range key {
		key[i] = byte(i + 3)
	}
	return key
}

func mustHash(t *testing.T, key []byte, email string) string {
	t.Helper()
	h, err := crypto.GetHash(email, key)
	require.NoError(t, err)
	return h
}

func newTestController(
	t *testing.T,
	mock *mockListmonk,
	locker DistributedLocker,
	notifier Notifier,
	staticListIDs []int,
	listCriteria map[int]CriteriaFunc,
) *Controller {
	t.Helper()
	bindings := make(map[int]string, len(listCriteria))
	registry := make(map[string]CriteriaFunc, len(listCriteria))
	for listID, fn := range listCriteria {
		name := fmt.Sprintf("list-%d", listID)
		bindings[listID] = name
		registry[name] = fn
	}
	ctrl, err := newController(
		nil,
		locker,
		notifier,
		"test-host",
		testHashingKey(),
		listmonk.Credentials{BaseURL: "http://listmonk.test", Username: "u", Password: "p"},
		staticListIDs,
		bindings,
		registry,
	)
	require.NoError(t, err)
	ctrl.client = mock
	return ctrl
}

func TestControllerValidationGuardrails(t *testing.T) {
	key := testHashingKey()
	locker := newFakeLocker()
	creds := listmonk.Credentials{BaseURL: "  http://listmonk.test/  ", Username: " u ", Password: " p "}
	noop := func(context.Context, *sql.DB) ([]string, error) { return []string{"ok"}, nil }

	for _, tc := range []struct {
		name        string
		staticIDs   []int
		bindings    map[int]string
		registry    map[string]CriteriaFunc
		wantErrPart string
		wantLists   int
	}{
		{name: "nil bindings", wantLists: 0},
		{name: "empty bindings", bindings: map[int]string{}, wantLists: 0},
		{name: "valid binding", bindings: map[int]string{10: "paid-users"}, registry: map[string]CriteriaFunc{"paid-users": noop}, wantLists: 1},
		{name: "non-positive list id", bindings: map[int]string{0: "paid-users"}, registry: map[string]CriteriaFunc{"paid-users": noop}, wantErrPart: "positive"},
		{name: "empty criteria name", bindings: map[int]string{10: ""}, registry: map[string]CriteriaFunc{"paid-users": noop}, wantErrPart: "empty"},
		{name: "unknown criteria", bindings: map[int]string{10: "missing"}, wantErrPart: "missing"},
		{name: "nil criteria func", bindings: map[int]string{10: "paid-users"}, registry: map[string]CriteriaFunc{"paid-users": nil}, wantErrPart: "nil"},
		{name: "static list overlap", staticIDs: []int{10}, bindings: map[int]string{10: "paid-users"}, registry: map[string]CriteriaFunc{"paid-users": noop}, wantErrPart: "overlaps"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			ctrl, err := newController(nil, locker, nil, "h", key, creds, tc.staticIDs, tc.bindings, tc.registry)
			if tc.wantErrPart != "" {
				require.Error(t, err)
				require.Contains(t, err.Error(), tc.wantErrPart)
				return
			}
			require.NoError(t, err)
			require.Len(t, ctrl.listCriteria, tc.wantLists)
			if tc.wantLists == 1 {
				got, callErr := ctrl.listCriteria[10](context.Background(), nil)
				require.NoError(t, callErr)
				require.Equal(t, []string{"ok"}, got)
				lmClient := ctrl.client.(*listmonk.Client)
				require.Equal(t, "http://listmonk.test", lmClient.Credentials.BaseURL)
				require.Equal(t, "u", lmClient.Credentials.Username)
				require.Equal(t, "p", lmClient.Credentials.Password)
			}
		})
	}

	_, err := NewController(nil, locker, nil, "h", key, listmonk.Credentials{}, nil, map[int]string{10: "missing"})
	require.Error(t, err)
	require.Contains(t, err.Error(), "missing")

	for _, tc := range []struct {
		name string
		list listmonk.List
	}{
		{name: "public list", list: listmonk.List{ID: 20, Type: "public", OptIn: "single", Status: "active"}},
		{name: "double optin", list: listmonk.List{ID: 20, Type: "private", OptIn: "double", Status: "active"}},
		{name: "archived list", list: listmonk.List{ID: 20, Type: "private", OptIn: "single", Status: "archived"}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			mock := newMockListmonk()
			mock.lists[20] = tc.list
			ctrl := newTestController(t, mock, locker, nil, nil, map[int]CriteriaFunc{
				20: func(context.Context, *sql.DB) ([]string, error) { return nil, nil },
			})
			_, syncErr := ctrl.runSync(context.Background(), []int{20}, logrus.WithField("t", tc.name))
			require.Error(t, syncErr)
			require.Zero(t, mock.addCallsCount)
			require.Zero(t, mock.removeCallsCount)
		})
	}
}

func TestSyncAddBlocklistedRemoveAndSkipMissing(t *testing.T) {
	logBuf := attachLogCapture(t)
	notifier := &fakeNotifier{}
	key := testHashingKey()
	mock := newMockListmonk()
	mock.lists[10] = listmonk.List{ID: 10, Type: "private", OptIn: "single", Status: "active"}
	mock.lists[20] = listmonk.List{ID: 20, Type: "private", OptIn: "single", Status: "active"}

	const (
		emailAddEnabled     = "add-enabled@example.com"
		emailAddBlocklisted = "add-blocklisted@example.com"
		emailRemove         = "remove-me@example.com"
		emailPreservedUnsub = "unsub-keep@example.com"
		emailUnexpectedUnc  = "unconfirmed-skip@example.com"
		emailMissing        = "deleted-subscriber@example.com"
	)

	mock.subscribers[1] = &mockSubscriberRecord{id: 1, email: emailAddEnabled, status: "enabled", lists: map[int]string{99: "confirmed"}}
	mock.subscribers[2] = &mockSubscriberRecord{id: 2, email: emailAddBlocklisted, status: "blocklisted", lists: map[int]string{}}
	mock.subscribers[3] = &mockSubscriberRecord{id: 3, email: emailRemove, status: "enabled", lists: map[int]string{10: "confirmed", 99: "confirmed"}}
	mock.subscribers[4] = &mockSubscriberRecord{id: 4, email: emailPreservedUnsub, status: "enabled", lists: map[int]string{10: "unsubscribed"}}
	mock.subscribers[5] = &mockSubscriberRecord{id: 5, email: emailUnexpectedUnc, status: "enabled", lists: map[int]string{10: "unconfirmed"}}

	locker := newFakeLocker()
	ctrl := newTestController(t, mock, locker, notifier, []int{99}, map[int]CriteriaFunc{
		10: func(context.Context, *sql.DB) ([]string, error) {
			return []string{
				mustHash(t, key, emailAddEnabled),
				mustHash(t, key, emailAddBlocklisted),
				mustHash(t, key, emailMissing),
			}, nil
		},
		20: func(context.Context, *sql.DB) ([]string, error) {
			return []string{
				mustHash(t, key, emailAddEnabled),
				mustHash(t, key, emailMissing),
			}, nil
		},
	})
	ctrl.pageSize = 2

	ctrl.SyncAllScheduled()

	require.False(t, locker.isLocked(syncRunningLock))

	require.Len(t, mock.subscribers, 5)
	require.Equal(t, "confirmed", mock.subscribers[1].lists[10])
	require.Equal(t, "confirmed", mock.subscribers[1].lists[20])
	require.Equal(t, "confirmed", mock.subscribers[1].lists[99])
	require.Equal(t, "blocklisted", mock.subscribers[2].status)
	require.Equal(t, "confirmed", mock.subscribers[2].lists[10])
	_, stillIn10 := mock.subscribers[3].lists[10]
	require.False(t, stillIn10)
	require.Equal(t, "confirmed", mock.subscribers[3].lists[99])
	require.Equal(t, "unsubscribed", mock.subscribers[4].lists[10])
	require.Equal(t, "unconfirmed", mock.subscribers[5].lists[10])

	allLogs := logBuf.String() + "\n" + notifier.dumpAll()
	require.Contains(t, notifier.dumpAll(), "added=3, removed=1, skipped_missing=2, preserved_unsubscribed=1")
	for _, secret := range []string{
		emailAddEnabled, emailAddBlocklisted, emailRemove,
		emailPreservedUnsub, emailUnexpectedUnc, emailMissing,
	} {
		require.NotContains(t, allLogs, secret)
	}
}

func TestMultiCycleUnsubscribePreservation(t *testing.T) {
	key := testHashingKey()
	mock := newMockListmonk()
	mock.lists[10] = listmonk.List{ID: 10, Type: "private", OptIn: "single", Status: "active"}
	const userEmail = "cycle@example.com"
	userHash := mustHash(t, key, userEmail)
	mock.subscribers[1] = &mockSubscriberRecord{id: 1, email: userEmail, status: "enabled", lists: map[int]string{}}

	eligibleNow := true
	ctrl := newTestController(t, mock, newFakeLocker(), nil, nil, map[int]CriteriaFunc{
		10: func(context.Context, *sql.DB) ([]string, error) {
			if eligibleNow {
				return []string{userHash}, nil
			}
			return nil, nil
		},
	})

	_, err := ctrl.runSync(context.Background(), []int{10}, logrus.WithField("cycle", 1))
	require.NoError(t, err)
	require.Equal(t, "confirmed", mock.subscribers[1].lists[10])

	mock.subscribers[1].lists[10] = "unsubscribed"
	eligibleNow = false
	_, err = ctrl.runSync(context.Background(), []int{10}, logrus.WithField("cycle", 2))
	require.NoError(t, err)
	require.Equal(t, "unsubscribed", mock.subscribers[1].lists[10])

	eligibleNow = true
	_, err = ctrl.runSync(context.Background(), []int{10}, logrus.WithField("cycle", 3))
	require.NoError(t, err)
	require.Equal(t, "unsubscribed", mock.subscribers[1].lists[10])
}

func TestStartAsyncSyncRejectsSilentModeBeforeLocking(t *testing.T) {
	previous := viper.Get("internal.silent")
	viper.Set("internal.silent", true)
	t.Cleanup(func() { viper.Set("internal.silent", previous) })

	locker := newFakeLocker()
	ctrl := newTestController(t, newMockListmonk(), locker, nil, nil, map[int]CriteriaFunc{
		10: func(context.Context, *sql.DB) ([]string, error) { return nil, nil },
	})

	require.ErrorIs(t, ctrl.StartAsyncSync([]int{10}, nil), ErrSyncDisabled)
	tryCalls, _, _ := locker.stats()
	require.Zero(t, tryCalls)
}

func TestStartAsyncSyncMultipleLists(t *testing.T) {
	t.Run("empty listIDs returns ErrNoLists before locking", func(t *testing.T) {
		locker := newFakeLocker()
		ctrl := newTestController(t, newMockListmonk(), locker, nil, nil, map[int]CriteriaFunc{
			10: func(context.Context, *sql.DB) ([]string, error) { return nil, nil },
		})

		require.ErrorIs(t, ctrl.StartAsyncSync(nil, nil), ErrNoLists)
		require.ErrorIs(t, ctrl.StartAsyncSync([]int{}, nil), ErrNoLists)
		tryCalls, _, _ := locker.stats()
		require.Zero(t, tryCalls)
	})

	t.Run("mixed known and unknown listIDs returns ErrUnknownList before locking", func(t *testing.T) {
		locker := newFakeLocker()
		list10Called := false
		ctrl := newTestController(t, newMockListmonk(), locker, nil, nil, map[int]CriteriaFunc{
			10: func(context.Context, *sql.DB) ([]string, error) {
				list10Called = true
				return nil, nil
			},
		})

		err := ctrl.StartAsyncSync([]int{10, 99}, nil)
		require.ErrorIs(t, err, ErrUnknownList)
		require.Contains(t, err.Error(), "99")
		tryCalls, _, _ := locker.stats()
		require.Zero(t, tryCalls)
		require.False(t, list10Called)
	})

	t.Run("syncs deduplicated subset in one pass and clones input slice", func(t *testing.T) {
		key := testHashingKey()
		notifier := &fakeNotifier{}
		mock := newMockListmonk()
		mock.lists[10] = listmonk.List{ID: 10, Type: "private", OptIn: "single", Status: "active"}
		mock.lists[20] = listmonk.List{ID: 20, Type: "private", OptIn: "single", Status: "active"}
		mock.lists[30] = listmonk.List{ID: 30, Type: "private", OptIn: "single", Status: "active"}

		const (
			email1 = "u1@example.com"
			email2 = "u2@example.com"
			email3 = "u3@example.com"
		)
		mock.subscribers[1] = &mockSubscriberRecord{id: 1, email: email1, status: "enabled", lists: map[int]string{}}
		mock.subscribers[2] = &mockSubscriberRecord{id: 2, email: email2, status: "enabled", lists: map[int]string{}}
		mock.subscribers[3] = &mockSubscriberRecord{id: 3, email: email3, status: "enabled", lists: map[int]string{30: "confirmed"}}

		locker := newFakeLocker()
		ctrl := newTestController(t, mock, locker, notifier, nil, map[int]CriteriaFunc{
			10: func(context.Context, *sql.DB) ([]string, error) {
				return []string{mustHash(t, key, email1)}, nil
			},
			20: func(context.Context, *sql.DB) ([]string, error) {
				return []string{mustHash(t, key, email2)}, nil
			},
			30: func(context.Context, *sql.DB) ([]string, error) {
				return []string{mustHash(t, key, email1)}, nil
			},
		})
		ctrl.pageSize = 2

		input := []int{20, 10, 20}
		require.NoError(t, ctrl.StartAsyncSync(input, nil))
		input[0] = 30

		require.Eventually(t, func() bool {
			return !ctrl.syncRunning.Load() && !locker.isLocked(syncRunningLock)
		}, 2*time.Second, 10*time.Millisecond)

		require.Equal(t, "confirmed", mock.subscribers[1].lists[10])
		require.Empty(t, mock.subscribers[1].lists[20])
		require.Equal(t, "confirmed", mock.subscribers[2].lists[20])
		require.Empty(t, mock.subscribers[2].lists[10])
		require.Equal(t, "confirmed", mock.subscribers[3].lists[30])
		require.Empty(t, mock.subscribers[1].lists[30])

		require.Equal(t, 1, mock.addCallsByList[10])
		require.Equal(t, 1, mock.addCallsByList[20])
		require.Zero(t, mock.addCallsByList[30])
		require.Zero(t, mock.removeCallsByList[30])
		require.Len(t, mock.listRequests, 2)
		require.Contains(t, notifier.dumpAll(), "lists=[10 20]")
	})
}

func TestSingleFlightLockTTLAndRecovery(t *testing.T) {
	t.Run("lock acquisition, TTL budget, and release behavior", func(t *testing.T) {
		start := time.Date(2026, 12, 5, 2, 0, 0, 0, time.UTC)

		for _, tc := range []struct {
			name            string
			preLock         bool
			tryLockAdvance  time.Duration
			beforeRelAdv    time.Duration
			wantOK          bool
			wantCause       error
			wantDeadlineIn  time.Duration
			wantReleased    bool
			wantStillLocked bool
		}{
			{
				name:           "default 3h run budget plus 5m safety buffer",
				wantOK:         true,
				wantDeadlineIn: 3 * time.Hour,
				wantReleased:   true,
			},
			{
				name:            "distributed lock contention",
				preLock:         true,
				wantOK:          false,
				wantStillLocked: true,
			},
			{
				name:           "slow TryLock subtracts elapsed time from run budget",
				tryLockAdvance: 10 * time.Minute,
				wantOK:         true,
				wantDeadlineIn: 3*time.Hour - 10*time.Minute,
				wantReleased:   true,
			},
			{
				name:           "TryLock exceeding maxRunDuration cancels immediately",
				tryLockAdvance: 3*time.Hour + time.Minute,
				wantOK:         true,
				wantCause:      errSyncRunTimeout,
				wantReleased:   true,
			},
			{
				name:            "late release after lock expiry skips ReleaseLock",
				beforeRelAdv:    6 * time.Hour,
				wantOK:          true,
				wantDeadlineIn:  3 * time.Hour,
				wantReleased:    false,
				wantStillLocked: true,
			},
		} {
			t.Run(tc.name, func(t *testing.T) {
				locker := newFakeLocker()
				if tc.preLock {
					locker.TryLock(syncRunningLock, time.Now().Add(10*time.Minute).UnixMicro())
				}
				current := start
				if tc.tryLockAdvance > 0 {
					locker.onTryLock = func() {
						current = current.Add(tc.tryLockAdvance)
					}
				}
				ctrl := newTestController(t, newMockListmonk(), locker, nil, nil, nil)
				ctrl.now = func() time.Time { return current }

				runCtx, release, ok := ctrl.acquireSyncLock()
				require.Equal(t, tc.wantOK, ok)
				require.Equal(t, tc.wantOK, ctrl.syncRunning.Load())
				if !ok {
					require.Equal(t, tc.wantStillLocked, locker.isLocked(syncRunningLock))
					return
				}

				if tc.wantCause != nil {
					require.ErrorIs(t, context.Cause(runCtx), tc.wantCause)
				} else {
					deadline, hasDeadline := runCtx.Deadline()
					require.True(t, hasDeadline)
					require.WithinDuration(t, time.Now().Add(tc.wantDeadlineIn), deadline, 5*time.Second)
				}

				current = current.Add(tc.beforeRelAdv)
				release()
				require.False(t, ctrl.syncRunning.Load())
				require.Equal(t, tc.wantStillLocked, locker.isLocked(syncRunningLock))
				_, lastUntil, released := locker.stats()
				require.Equal(t, start.Add(3*time.Hour+5*time.Minute).UnixMicro(), lastUntil)
				if tc.wantReleased {
					require.Equal(t, []string{syncRunningLock}, released)
				} else {
					require.Empty(t, released)
				}
			})
		}
	})

	t.Run("in-process single-flight blocks concurrent runs on same host", func(t *testing.T) {
		mock := newMockListmonk()
		mock.lists[10] = listmonk.List{ID: 10, Type: "private", OptIn: "single", Status: "active"}
		locker := newFakeLocker()

		started := make(chan struct{})
		unblock := make(chan struct{})
		ctrl := newTestController(t, mock, locker, nil, nil, map[int]CriteriaFunc{
			10: func(context.Context, *sql.DB) ([]string, error) {
				close(started)
				<-unblock
				return nil, nil
			},
		})

		require.NoError(t, ctrl.StartAsyncSync([]int{10}, logrus.WithField("t", "first")))
		<-started

		tryCallsBefore, _, _ := locker.stats()
		require.ErrorIs(t, ctrl.StartAsyncSync([]int{10}, logrus.WithField("t", "second")), ErrSyncInProgress)
		ctrl.SyncAllScheduled()
		tryCallsAfter, _, _ := locker.stats()
		require.Equal(t, tryCallsBefore, tryCallsAfter)

		close(unblock)
		require.Eventually(t, func() bool {
			return !ctrl.syncRunning.Load() && !locker.isLocked(syncRunningLock)
		}, 2*time.Second, 10*time.Millisecond)
	})

	t.Run("max run duration timeout aborts sync immediately and releases unexpired lock", func(t *testing.T) {
		key := testHashingKey()
		h1 := mustHash(t, key, "u1@example.com")
		h2 := mustHash(t, key, "u2@example.com")
		mock := newMockListmonk()
		mock.lists[10] = listmonk.List{ID: 10, Type: "private", OptIn: "single", Status: "active"}
		mock.subscribers[1] = &mockSubscriberRecord{id: 1, email: "u1@example.com", status: "enabled", lists: map[int]string{}}
		mock.subscribers[2] = &mockSubscriberRecord{id: 2, email: "u2@example.com", status: "enabled", lists: map[int]string{}}
		locker := newFakeLocker()
		ctrl := newTestController(t, mock, locker, nil, nil, map[int]CriteriaFunc{
			10: func(context.Context, *sql.DB) ([]string, error) {
				return []string{h1, h2}, nil
			},
		})
		ctrl.pageSize = 1
		ctrl.maxRunDuration = 40 * time.Millisecond
		mock.onAdd = func(ctx context.Context) error {
			<-ctx.Done()
			return context.Cause(ctx)
		}

		runCtx, release, ok := ctrl.acquireSyncLock()
		require.True(t, ok)

		_, err := ctrl.runSync(runCtx, []int{10}, logrus.WithField("t", "timeout"))
		require.ErrorIs(t, err, errSyncRunTimeout)
		require.Equal(t, 1, mock.addCallsCount)

		release()
		require.False(t, locker.isLocked(syncRunningLock))
		require.False(t, ctrl.syncRunning.Load())
	})

	t.Run("panic recovery releases unexpired lock and clears single-flight", func(t *testing.T) {
		mock := newMockListmonk()
		mock.lists[10] = listmonk.List{ID: 10, Type: "private", OptIn: "single", Status: "active"}
		locker := newFakeLocker()

		ctrl := newTestController(t, mock, locker, nil, nil, map[int]CriteriaFunc{
			10: func(context.Context, *sql.DB) ([]string, error) {
				panic("boom")
			},
		})

		ctrl.SyncAllScheduled()

		require.False(t, locker.isLocked(syncRunningLock))
		require.False(t, ctrl.syncRunning.Load())
	})
}

func TestScanErrorGuardrailsAndPartialTelemetry(t *testing.T) {
	t.Run("403 keyset aborts sync, logs partial progress, and leaks no PII", func(t *testing.T) {
		logBuf := attachLogCapture(t)
		notifier := &fakeNotifier{}
		key := testHashingKey()
		mock := newMockListmonk()
		mock.forbidKeyset = true
		mock.lists[10] = listmonk.List{ID: 10, Type: "private", OptIn: "single", Status: "active"}

		const (
			emailAdd    = "page1-add@example.com"
			emailRemove = "page1-remove@example.com"
			emailPage2  = "page2-user@example.com"
		)
		mock.subscribers[1] = &mockSubscriberRecord{id: 1, email: emailAdd, status: "enabled", lists: map[int]string{}}
		mock.subscribers[2] = &mockSubscriberRecord{id: 2, email: emailRemove, status: "enabled", lists: map[int]string{10: "confirmed"}}
		mock.subscribers[3] = &mockSubscriberRecord{id: 3, email: emailPage2, status: "enabled", lists: map[int]string{}}

		current := time.Date(2026, 12, 6, 2, 0, 0, 0, time.UTC)
		ctrl := newTestController(t, mock, newFakeLocker(), notifier, nil, map[int]CriteriaFunc{
			10: func(context.Context, *sql.DB) ([]string, error) {
				current = current.Add(250 * time.Millisecond)
				return []string{mustHash(t, key, emailAdd), mustHash(t, key, emailPage2)}, nil
			},
		})
		ctrl.pageSize = 2
		ctrl.now = func() time.Time { return current }

		ctrl.SyncAllScheduled()

		require.Len(t, mock.listRequests, 2)
		for _, req := range mock.listRequests {
			require.Equal(t, "asc", req.Order)
		}
		require.Equal(t, "confirmed", mock.subscribers[1].lists[10])
		_, stillIn10 := mock.subscribers[2].lists[10]
		require.False(t, stillIn10)

		allLogs := logBuf.String()
		notifs := notifier.dumpAll()
		require.Contains(t, allLogs, "Dynamic listmonk cron sync failed")
		require.Contains(t, allLogs, "pages_fetched=1")
		require.Contains(t, allLogs, "subscribers_scanned=2")
		require.Contains(t, allLogs, "duration_ms=250")
		require.Contains(t, notifs, "pages_fetched=1, scanned=2, added=1, removed=1, duration_ms=250")
		for _, secret := range []string{emailAdd, emailRemove, emailPage2} {
			require.NotContains(t, allLogs+"\n"+notifs, secret)
		}
	})

	t.Run("403 on removal aborts sync", func(t *testing.T) {
		mock := newMockListmonk()
		mock.forbidRemove = true
		mock.lists[10] = listmonk.List{ID: 10, Type: "private", OptIn: "single", Status: "active"}
		mock.subscribers[1] = &mockSubscriberRecord{id: 1, email: "a@example.com", status: "enabled", lists: map[int]string{10: "confirmed"}}

		ctrl := newTestController(t, mock, newFakeLocker(), nil, nil, map[int]CriteriaFunc{
			10: func(context.Context, *sql.DB) ([]string, error) { return nil, nil },
		})

		_, err := ctrl.runSync(context.Background(), []int{10}, logrus.WithField("t", "403-rem"))
		require.ErrorIs(t, err, listmonk.ErrForbidden)
	})

	t.Run("non-ascending subscriber IDs abort sync", func(t *testing.T) {
		mock := newMockListmonk()
		mock.lists[10] = listmonk.List{ID: 10, Type: "private", OptIn: "single", Status: "active"}
		mock.subscribers[1] = &mockSubscriberRecord{id: 1, email: "a@example.com", status: "enabled"}
		mock.subscribers[2] = &mockSubscriberRecord{id: 2, email: "b@example.com", status: "enabled"}
		mock.reverseIDs = true

		ctrl := newTestController(t, mock, newFakeLocker(), nil, nil, map[int]CriteriaFunc{
			10: func(context.Context, *sql.DB) ([]string, error) { return nil, nil },
		})
		_, err := ctrl.runSync(context.Background(), []int{10}, logrus.WithField("t", "reverse-id"))
		require.Error(t, err)
	})
}

func TestMalformedCriteriaHashesFailClosed(t *testing.T) {
	logBuf := attachLogCapture(t)
	key := testHashingKey()
	validHash := mustHash(t, key, "existing@example.com")

	hasher, err := crypto.NewHasher(key)
	require.NoError(t, err)
	got, ok := decodeEmailHash(validHash)
	require.True(t, ok)
	require.Equal(t, hasher.SumBytes("existing@example.com"), got)

	for _, invalid := range []string{
		"",
		"YWJj",
		strings.Repeat("A", 44),
		validHash + "\n",
		strings.Repeat("A", 40) + "\n\n\n\n",
		strings.Repeat("!", 44),
	} {
		_, ok := decodeEmailHash(invalid)
		require.False(t, ok, "expected %q to be rejected", invalid)
	}

	require.Zero(t, testing.AllocsPerRun(100, func() {
		_, _ = decodeEmailHash(validHash)
	}))

	const rawEmail = "leaked-raw@example.com"
	for _, tc := range []struct {
		name   string
		hashes []string
	}{
		{name: "raw email", hashes: []string{rawEmail}},
		{name: "short base64", hashes: []string{"YWJj"}},
		{name: "mixed valid and malformed", hashes: []string{validHash, rawEmail}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			mock := newMockListmonk()
			mock.lists[10] = listmonk.List{ID: 10, Type: "private", OptIn: "single", Status: "active"}
			mock.subscribers[1] = &mockSubscriberRecord{
				id:     1,
				email:  "existing@example.com",
				status: "enabled",
				lists:  map[int]string{10: "confirmed"},
			}

			ctrl := newTestController(t, mock, newFakeLocker(), nil, nil, map[int]CriteriaFunc{
				10: func(context.Context, *sql.DB) ([]string, error) { return tc.hashes, nil },
			})

			_, err := ctrl.runSync(context.Background(), []int{10}, logrus.WithField("t", tc.name))
			require.Error(t, err)
			require.NotContains(t, err.Error(), rawEmail)
			require.NotContains(t, logBuf.String(), rawEmail)
			require.Empty(t, mock.listRequests)
			require.Zero(t, mock.addCallsCount)
			require.Zero(t, mock.removeCallsCount)
			require.Equal(t, "confirmed", mock.subscribers[1].lists[10])
		})
	}
}

func TestMultiListIsolationSkipsUnhealthyListsAndReportsFailure(t *testing.T) {
	logBuf := attachLogCapture(t)
	notifier := &fakeNotifier{}
	key := testHashingKey()
	mock := newMockListmonk()

	mock.lists[10] = listmonk.List{ID: 10, Type: "private", OptIn: "single", Status: "archived"}
	mock.lists[20] = listmonk.List{ID: 20, Type: "private", OptIn: "single", Status: "active"}
	mock.lists[30] = listmonk.List{ID: 30, Type: "private", OptIn: "single", Status: "active"}
	mock.lists[40] = listmonk.List{ID: 40, Type: "private", OptIn: "single", Status: "active"}

	const (
		emailAdd    = "healthy-add@example.com"
		emailRemove = "healthy-remove@example.com"
		rawEmail    = "bad-criteria-raw@example.com"
	)
	mock.subscribers[1] = &mockSubscriberRecord{
		id:     1,
		email:  emailAdd,
		status: "enabled",
		lists:  map[int]string{10: "confirmed", 20: "confirmed", 30: "confirmed"},
	}
	mock.subscribers[2] = &mockSubscriberRecord{
		id:     2,
		email:  emailRemove,
		status: "enabled",
		lists:  map[int]string{40: "confirmed"},
	}

	ctrl := newTestController(t, mock, newFakeLocker(), notifier, nil, map[int]CriteriaFunc{
		10: func(context.Context, *sql.DB) ([]string, error) { return nil, nil },
		20: func(context.Context, *sql.DB) ([]string, error) { return nil, errors.New("criteria query timeout") },
		30: func(context.Context, *sql.DB) ([]string, error) { return []string{rawEmail}, nil },
		40: func(context.Context, *sql.DB) ([]string, error) { return []string{mustHash(t, key, emailAdd)}, nil },
	})

	ctrl.SyncAllScheduled()

	require.Equal(t, "confirmed", mock.subscribers[1].lists[40])
	_, stillIn40 := mock.subscribers[2].lists[40]
	require.False(t, stillIn40)
	require.Equal(t, "confirmed", mock.subscribers[1].lists[10])
	require.Equal(t, "confirmed", mock.subscribers[1].lists[20])
	require.Equal(t, "confirmed", mock.subscribers[1].lists[30])

	allLogs := logBuf.String()
	notifs := notifier.dumpAll()
	require.Contains(t, allLogs, "Dynamic listmonk cron sync failed")
	require.Contains(t, allLogs, `failed_lists="[10 20 30]"`)
	require.Contains(t, allLogs, "pages_fetched=1")
	require.Contains(t, allLogs, "subscribers_scanned=2")
	require.Contains(t, notifs, "failed_lists=[10 20 30]")
	require.Contains(t, notifs, "pages_fetched=1, scanned=2, added=1, removed=1")
	for _, secret := range []string{emailAdd, emailRemove, rawEmail} {
		require.NotContains(t, allLogs+"\n"+notifs, secret)
	}
}

func TestMultiListMutationFailureIsolationAcrossPages(t *testing.T) {
	for _, tc := range []struct {
		name              string
		failOp            string
		wantList10AddCall int
		wantList10RemCall int
		wantList10Added   int
		wantSub1In10      string
	}{
		{
			name:              "add failure on page 1",
			failOp:            "add",
			wantList10AddCall: 1,
			wantList10RemCall: 0,
			wantList10Added:   0,
		},
		{
			name:              "remove failure on page 1",
			failOp:            "remove",
			wantList10AddCall: 1,
			wantList10RemCall: 1,
			wantList10Added:   1,
			wantSub1In10:      "confirmed",
		},
	} {
		t.Run(tc.name, func(t *testing.T) {
			logBuf := attachLogCapture(t)
			notifier := &fakeNotifier{}
			key := testHashingKey()
			mock := newMockListmonk()

			mock.lists[10] = listmonk.List{ID: 10, Type: "private", OptIn: "single", Status: "active"}
			mock.lists[20] = listmonk.List{ID: 20, Type: "private", OptIn: "single", Status: "active"}

			const (
				emailPage1Add    = "p1-add@example.com"
				emailPage1Remove = "p1-remove@example.com"
				emailPage2Add    = "p2-add@example.com"
				emailPage2Remove = "p2-remove@example.com"
				emailMissing     = "missing@example.com"
			)

			mock.subscribers[1] = &mockSubscriberRecord{id: 1, email: emailPage1Add, status: "enabled", lists: map[int]string{}}
			mock.subscribers[2] = &mockSubscriberRecord{id: 2, email: emailPage1Remove, status: "enabled", lists: map[int]string{10: "confirmed", 20: "confirmed"}}
			mock.subscribers[3] = &mockSubscriberRecord{id: 3, email: emailPage2Add, status: "enabled", lists: map[int]string{}}
			mock.subscribers[4] = &mockSubscriberRecord{id: 4, email: emailPage2Remove, status: "enabled", lists: map[int]string{10: "confirmed", 20: "confirmed"}}

			mutErr := &listmonk.APIError{Op: tc.failOp, StatusCode: http.StatusForbidden, Err: listmonk.ErrForbidden}
			if tc.failOp == "add" {
				mock.addErrByList[10] = mutErr
			} else {
				mock.removeErrByList[10] = mutErr
			}

			eligible := []string{
				mustHash(t, key, emailPage1Add),
				mustHash(t, key, emailPage2Add),
				mustHash(t, key, emailMissing),
			}
			ctrl := newTestController(t, mock, newFakeLocker(), notifier, nil, map[int]CriteriaFunc{
				10: func(context.Context, *sql.DB) ([]string, error) { return eligible, nil },
				20: func(context.Context, *sql.DB) ([]string, error) { return eligible, nil },
			})
			ctrl.pageSize = 2

			ctrl.SyncAllScheduled()

			require.Len(t, mock.listRequests, 3)
			require.Equal(t, tc.wantList10AddCall, mock.addCallsByList[10])
			require.Equal(t, tc.wantList10RemCall, mock.removeCallsByList[10])
			require.Equal(t, 2, mock.addCallsByList[20])
			require.Equal(t, 2, mock.removeCallsByList[20])

			require.Equal(t, tc.wantSub1In10, mock.subscribers[1].lists[10])
			require.Equal(t, "confirmed", mock.subscribers[2].lists[10])
			require.Empty(t, mock.subscribers[3].lists[10])
			require.Equal(t, "confirmed", mock.subscribers[4].lists[10])

			require.Equal(t, "confirmed", mock.subscribers[1].lists[20])
			_, sub2In20 := mock.subscribers[2].lists[20]
			require.False(t, sub2In20)
			require.Equal(t, "confirmed", mock.subscribers[3].lists[20])
			_, sub4In20 := mock.subscribers[4].lists[20]
			require.False(t, sub4In20)

			allLogs := logBuf.String()
			notifs := notifier.dumpAll()
			require.Contains(t, allLogs, "Skipping dynamic list due to mutation failure")
			require.Contains(t, allLogs, "Dynamic listmonk cron sync failed")
			require.Contains(t, allLogs, `failed_lists="[10]"`)
			require.Contains(t, allLogs, "pages_fetched=3")
			require.Contains(t, allLogs, "subscribers_scanned=4")
			require.Contains(t, allLogs, fmt.Sprintf(`lists="[{10 3 0 0 0 0 %d 0} {20 3 0 0 0 1 2 2}]"`, tc.wantList10Added))
			require.Contains(t, notifs, "failed_lists=[10]")
			require.Contains(t, notifs, fmt.Sprintf("pages_fetched=3, scanned=4, added=%d, removed=2", 2+tc.wantList10Added))
			for _, secret := range []string{emailPage1Add, emailPage1Remove, emailPage2Add, emailPage2Remove, emailMissing} {
				require.NotContains(t, allLogs+"\n"+notifs, secret)
			}
		})
	}

	t.Run("stops scanning when all lists fail mutation on first page", func(t *testing.T) {
		key := testHashingKey()
		mock := newMockListmonk()
		mock.lists[10] = listmonk.List{ID: 10, Type: "private", OptIn: "single", Status: "active"}
		mock.subscribers[1] = &mockSubscriberRecord{id: 1, email: "p1@example.com", status: "enabled", lists: map[int]string{10: "confirmed"}}
		mock.subscribers[2] = &mockSubscriberRecord{id: 2, email: "p2@example.com", status: "enabled", lists: map[int]string{}}
		mock.subscribers[3] = &mockSubscriberRecord{id: 3, email: "p3@example.com", status: "enabled", lists: map[int]string{}}
		mock.removeErrByList[10] = &listmonk.APIError{Op: "remove", StatusCode: http.StatusForbidden, Err: listmonk.ErrForbidden}

		ctrl := newTestController(t, mock, newFakeLocker(), nil, nil, map[int]CriteriaFunc{
			10: func(context.Context, *sql.DB) ([]string, error) {
				return []string{mustHash(t, key, "p3@example.com")}, nil
			},
		})
		ctrl.pageSize = 2

		summary, err := ctrl.runSync(context.Background(), []int{10}, logrus.WithField("t", "all-failed"))
		require.ErrorIs(t, err, listmonk.ErrForbidden)
		require.Len(t, mock.listRequests, 1)
		require.Equal(t, 1, summary.PagesFetched)
		require.Equal(t, 2, summary.SubscribersScanned)
		require.Equal(t, []int{10}, summary.FailedLists)
		require.Zero(t, summary.Lists[10].SkippedMissingSubscribers)
	})
}
