package controller

import (
	"bytes"
	"context"
	"crypto/hpke"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	gotime "time"
	"unicode"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/pkg/repo"
	"github.com/ente/museum/pkg/utils/config"
	"github.com/ente/museum/pkg/utils/time"
	"github.com/ente/stacktrace"
	log "github.com/sirupsen/logrus"
	"github.com/spf13/viper"
	"golang.org/x/oauth2"
	"golang.org/x/oauth2/google"
)

type PushController struct {
	PushRepo     *repo.PushTokenRepository
	TaskLockRepo *repo.TaskLockRepository
	HostName     string
	fcm          *fcmClient
}

type PushToken struct {
	UserID         int64
	FCMToken       *string
	APNSToken      *string
	CreatedAt      int64
	UpdatedAt      int64
	LastNotifiedAt int64
}

const pushIntervalInMinutes = 60

const concurrentPushesInOneShot = 500

const fcmSendConcurrency = 10

const taskLockName = "fcm-push-lock"

const taskLockDurationInMinutes = 5

// As proposed by https://firebase.google.com/docs/cloud-messaging/manage-tokens#ensuring-registration-token-freshness
const tokenExpiryDurationInDays = 61

const fcmSendScope = "https://www.googleapis.com/auth/firebase.messaging"

const fcmSendTimeout = 30 * gotime.Second

const maxPushTokenLength = 4096

func NewPushController(pushRepo *repo.PushTokenRepository, taskLockRepo *repo.TaskLockRepository, hostName string) *PushController {
	client, err := newFCMClient()
	if err != nil {
		log.Error(fmt.Errorf("error creating FCM client: %v", err))
	}
	return &PushController{PushRepo: pushRepo, TaskLockRepo: taskLockRepo, HostName: hostName, fcm: client}
}

// fcmClient sends pushes via the FCM HTTP v1 API directly. We avoid the Firebase
// Admin SDK because it pulls in the entire google.golang.org/api + Firestore +
// OpenTelemetry tree just to send a push.
type fcmClient struct {
	httpClient *http.Client
	projectID  string
}

func newFCMClient() (*fcmClient, error) {
	credentialsFile, err := config.CredentialFilePath("fcm-service-account.json")
	if err != nil {
		return nil, stacktrace.Propagate(err, "")
	}
	if credentialsFile == "" {
		// Can happen when running locally
		return nil, nil
	}
	data, err := os.ReadFile(credentialsFile)
	if err != nil {
		return nil, stacktrace.Propagate(err, "")
	}
	creds, err := google.CredentialsFromJSONWithType(context.Background(), data, google.ServiceAccount, fcmSendScope)
	if err != nil {
		return nil, stacktrace.Propagate(err, "")
	}
	client := oauth2.NewClient(context.Background(), creds.TokenSource)
	client.Timeout = fcmSendTimeout
	return &fcmClient{
		httpClient: client,
		projectID:  creds.ProjectID,
	}, nil
}

func (c *PushController) AddToken(userID int64, sessionTokenHash []byte, token ente.PushTokenRequest) error {
	fcmToken := strings.TrimSpace(token.FCMToken)
	if fcmToken == "" || len(fcmToken) > maxPushTokenLength || strings.IndexFunc(fcmToken, unicode.IsSpace) >= 0 {
		return ente.NewBadRequestWithMessage("invalid fcmToken")
	}
	token.FCMToken = fcmToken
	if token.NotificationKey != nil {
		if _, err := hpke.MLKEM768X25519().NewPublicKey(token.NotificationKey); err != nil {
			return ente.NewBadRequestWithMessage("invalid notification public key")
		}
	}
	return stacktrace.Propagate(c.PushRepo.AddToken(userID, sessionTokenHash, token), "")
}

func (c *PushController) RemoveTokenForSession(userID int64, sessionTokenHash []byte) error {
	return stacktrace.Propagate(c.PushRepo.RemoveTokenForSession(userID, sessionTokenHash), "")
}

func (c *PushController) NotifyAlbumShare(ctx context.Context, recipients, collectionIDs []int64) {
	c.notifyEncryptedPush(ctx, recipients, "album_shared", collectionIDs...)
}

func (c *PushController) NotifyFileLike(ctx context.Context, recipients []int64, collectionID int64) {
	c.notifyEncryptedPush(ctx, recipients, "file_liked", collectionID)
}

func (c *PushController) NotifyFileComment(ctx context.Context, recipients []int64, collectionID int64) {
	c.notifyEncryptedPush(ctx, recipients, "file_commented", collectionID)
}

func (c *PushController) NotifyCommentReply(ctx context.Context, recipientID, collectionID int64) {
	c.notifyEncryptedPush(ctx, []int64{recipientID}, "comment_replied", collectionID)
}

func (c *PushController) notifyEncryptedPush(ctx context.Context, recipients []int64, eventType string, collectionIDs ...int64) {
	if viper.GetBool("internal.silent") || c.fcm == nil || len(recipients) == 0 || len(collectionIDs) == 0 {
		return
	}
	event := map[string]any{"eventType": eventType, "collectionIDs": collectionIDs}
	const maxPushPlaintextBytes = 1536
	payload, err := json.Marshal(event)
	if len(payload) > maxPushPlaintextBytes {
		event["collectionIDs"] = []int64{}
		payload, err = json.Marshal(event)
	}
	if err != nil {
		log.WithError(err).Warn("failed to encode encrypted push event")
		return
	}
	ctx = context.WithoutCancel(ctx)
	lookupCtx, cancel := context.WithTimeout(ctx, 5*gotime.Second)
	tokens, err := c.PushRepo.GetTokensForEncryptedPush(lookupCtx, recipients)
	cancel()
	if err != nil {
		log.WithError(err).Warn("encrypted push token lookup failed; saved activity is unchanged")
		return
	}
	c.sendEncryptedPushes(ctx, tokens, payload)
}

func (c *PushController) sendEncryptedPushes(ctx context.Context, tokens []ente.PushToken, payload []byte) {
	var unregisteredTokens []string
	for _, token := range tokens {
		if token.NotificationPublicKey == nil {
			continue
		}
		publicKey, err := hpke.MLKEM768X25519().NewPublicKey(token.NotificationPublicKey)
		if err != nil {
			log.WithError(err).Warn("invalid notification public key")
			continue
		}
		ciphertext, err := hpke.Seal(publicKey, hpke.HKDFSHA256(), hpke.ChaCha20Poly1305(),
			[]byte("ente-push"), payload)
		if err != nil {
			log.WithError(err).Warn("notification encryption failed")
			continue
		}
		err = c.fcm.sendMessage(ctx, map[string]any{
			"token":   token.FCMToken,
			"data":    map[string]string{"notificationCiphertext": base64.StdEncoding.EncodeToString(ciphertext)},
			"android": map[string]string{"priority": "high", "ttl": "86400s"},
			"apns": map[string]any{
				"headers": map[string]string{
					"apns-push-type":  "alert",
					"apns-priority":   "10",
					"apns-expiration": strconv.FormatInt(gotime.Now().Add(24*gotime.Hour).Unix(), 10),
				},
				"payload": map[string]any{"aps": map[string]any{
					"mutable-content": 1,
					"alert":           map[string]string{"title": "Ente", "body": "New activity"},
				}},
			},
		})
		if err != nil {
			log.WithError(err).Warn("encrypted push failed; saved activity is unchanged")
			if errors.Is(err, errUnregisteredToken) {
				unregisteredTokens = append(unregisteredTokens, token.FCMToken)
			}
		}
	}
	c.pruneTokens(unregisteredTokens)
}

func (c *PushController) HasFCM() bool {
	return c != nil && c.fcm != nil
}

func (c *PushController) SendFCMMessage(ctx context.Context, message map[string]any) error {
	if viper.GetBool("internal.silent") || c == nil || c.fcm == nil {
		return nil
	}
	return c.fcm.sendMessage(ctx, message)
}

func (c *PushController) RemoveTokensForUser(userID int64) error {
	return stacktrace.Propagate(c.PushRepo.RemoveTokensForUser(userID), "")
}

func (c *PushController) SendPushes() {
	lockStatus, err := c.TaskLockRepo.AcquireLock(taskLockName,
		time.MicrosecondsAfterMinutes(taskLockDurationInMinutes), c.HostName)
	if err != nil {
		log.Error("Unable to acquire lock to send pushes", err)
		return
	}
	if !lockStatus {
		log.Info("Skipping sending pushes since there is an existing lock to send pushes")
		return
	}
	defer c.releaseTaskLock()

	tokens, err := c.PushRepo.GetTokensToBeNotified(time.MicrosecondsBeforeMinutes(pushIntervalInMinutes),
		concurrentPushesInOneShot)
	if err != nil {
		log.Error(fmt.Errorf("error fetching tokens to be notified: %v", err))
		return
	}

	err = c.sendFCMPushes(tokens, map[string]string{"action": "sync"})
	if err != nil {
		log.Error(fmt.Errorf("error sending pushes: %v", err))
		return
	}

	c.updateLastNotificationTime(tokens)
}

func (c *PushController) ClearExpiredTokens() {
	err := c.PushRepo.RemoveTokensOlderThan(time.NDaysFromNow(-1 * tokenExpiryDurationInDays))
	if err != nil {
		log.Errorf("Error while removing older tokens %s", err)
	} else {
		log.Info("Cleared expired FCM tokens")
	}
}

func (c *PushController) releaseTaskLock() {
	err := c.TaskLockRepo.ReleaseLock(taskLockName)
	if err != nil {
		log.Errorf("Error while releasing lock %s", err)
	}
}

func (c *PushController) updateLastNotificationTime(pushTokens []ente.PushToken) {
	err := c.PushRepo.SetLastNotificationTimeToNow(pushTokens)
	if err != nil {
		log.Error(fmt.Errorf("error updating last notified at times: %v", err))
	}
}

func (c *PushController) sendFCMPushes(pushTokens []ente.PushToken, payload map[string]string) error {
	silent := viper.GetBool("internal.silent")
	if silent || c.fcm == nil {
		if len(pushTokens) > 0 {
			log.Info("Skipping sending pushes to " + strconv.Itoa(len(pushTokens)) + " devices")
		}
		return nil
	}
	if len(pushTokens) == 0 {
		return nil
	}

	log.Info("Sending pushes to " + strconv.Itoa(len(pushTokens)) + " devices")
	var successCount, failureCount int64
	var lastErr atomic.Value
	var unregisteredMu sync.Mutex
	var unregisteredTokens []string
	var wg sync.WaitGroup
	sem := make(chan struct{}, fcmSendConcurrency)
	for _, pushToken := range pushTokens {
		wg.Add(1)
		sem <- struct{}{}
		go func(token string) {
			defer wg.Done()
			defer func() { <-sem }()
			if err := c.fcm.send(context.Background(), token, payload); err != nil {
				atomic.AddInt64(&failureCount, 1)
				lastErr.Store(err.Error())
				if errors.Is(err, errUnregisteredToken) {
					unregisteredMu.Lock()
					unregisteredTokens = append(unregisteredTokens, token)
					unregisteredMu.Unlock()
				}
			} else {
				atomic.AddInt64(&successCount, 1)
			}
		}(pushToken.FCMToken)
	}
	wg.Wait()

	if successCount == 0 && failureCount > 0 {
		msg, _ := lastErr.Load().(string)
		log.Error("Failed to send any pushes to " + strconv.FormatInt(failureCount, 10) +
			" devices; last error: " + msg)
	} else {
		log.Info("Send push result: success count: " + strconv.FormatInt(successCount, 10) +
			", failure count: " + strconv.FormatInt(failureCount, 10))
	}

	c.pruneTokens(unregisteredTokens)
	return nil
}

func (c *PushController) pruneTokens(fcmTokens []string) {
	if len(fcmTokens) == 0 {
		return
	}
	if err := c.PushRepo.RemoveTokensByFCM(fcmTokens); err != nil {
		log.Error(fmt.Errorf("error pruning %d unregistered FCM tokens: %w", len(fcmTokens), err))
		return
	}
	log.Info("Pruned " + strconv.Itoa(len(fcmTokens)) + " unregistered FCM tokens")
}

func (c *fcmClient) send(ctx context.Context, token string, data map[string]string) error {
	return c.sendMessage(ctx, map[string]any{
		"token":   token,
		"data":    data,
		"android": map[string]any{"priority": "high"},
		"apns": map[string]any{
			"headers": map[string]string{
				"apns-push-type": "background",
				"apns-priority":  "5",
				"apns-topic":     "io.ente.frame",
			},
			"payload": map[string]any{"aps": map[string]any{"content-available": 1}},
		},
	})
}

func (c *fcmClient) sendMessage(ctx context.Context, message map[string]any) error {
	body, err := json.Marshal(map[string]any{"message": message})
	if err != nil {
		return stacktrace.Propagate(err, "")
	}
	url := fmt.Sprintf("https://fcm.googleapis.com/v1/projects/%s/messages:send", c.projectID)
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, url, bytes.NewReader(body))
	if err != nil {
		return stacktrace.Propagate(err, "")
	}
	req.Header.Set("Content-Type", "application/json")
	resp, err := c.httpClient.Do(req)
	if err != nil {
		return stacktrace.Propagate(err, "")
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		b, _ := io.ReadAll(io.LimitReader(resp.Body, 2048))
		if fcmErrorCode(b) == "UNREGISTERED" {
			return fmt.Errorf("%w (status %d)", errUnregisteredToken, resp.StatusCode)
		}
		return fmt.Errorf("status %d: %s", resp.StatusCode, string(b))
	}
	return nil
}

var errUnregisteredToken = ente.ErrPushTokenUnregistered

func fcmErrorCode(body []byte) string {
	var e struct {
		Error struct {
			Details []struct {
				ErrorCode string `json:"errorCode"`
			} `json:"details"`
		} `json:"error"`
	}
	if json.Unmarshal(body, &e) != nil {
		return ""
	}
	for _, d := range e.Error.Details {
		if d.ErrorCode != "" {
			return d.ErrorCode
		}
	}
	return ""
}
