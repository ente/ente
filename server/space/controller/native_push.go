package controller

import (
	"bytes"
	"context"
	"crypto/hpke"
	"encoding/base64"
	"encoding/json"
	"errors"
	"strconv"
	"sync"
	"time"

	"github.com/ente/museum/ente"
	util "github.com/ente/museum/pkg/utils"
	"github.com/ente/museum/space/repo"
	log "github.com/sirupsen/logrus"
	"github.com/spf13/viper"
	"github.com/ulule/limiter/v3"
)

const (
	spaceNativePushVersion        = 1
	spaceNativePushInfo           = "ente-space-push-v1"
	spaceNativePushPayloadBytes   = 512
	spaceNativePushSendRate       = "50-H"
	spaceNativePushConcurrency    = 10
	spaceNativePushSendTimeout    = 30 * time.Second
	spaceNativePushLookupTimeout  = 5 * time.Second
	spaceNativePushMaxInFlight    = 64
	spaceNativePushFriendPageSize = 500
)

type SpaceFCMSender interface {
	HasFCM() bool
	SendFCMMessage(ctx context.Context, message map[string]any) error
}

type SpaceNativePushSender struct {
	nativePushRepo *repo.NativePushRepository
	fcm            SpaceFCMSender
	sendLimiter    *limiter.Limiter
	eventSlots     chan struct{}
	sendSlots      chan struct{}
}

type spaceNativePushPayload struct {
	Version      int    `json:"v"`
	Kind         string `json:"kind"`
	ActorSpaceID string `json:"actorSpaceId"`
	ActorSlug    string `json:"actorSlug,omitempty"`
	PostSpaceID  string `json:"postSpaceId,omitempty"`
	PostID       int64  `json:"postId,omitempty"`
	CommentID    string `json:"commentId,omitempty"`
}

type spaceNativePushDelivery struct {
	payload       spaceNativePushPayload
	subscriptions []repo.SpaceNativePushSubscriptionRecord
}

func NewSpaceNativePushSender(
	nativePushRepo *repo.NativePushRepository,
	fcm SpaceFCMSender,
) *SpaceNativePushSender {
	return &SpaceNativePushSender{
		nativePushRepo: nativePushRepo,
		fcm:            fcm,
		sendLimiter:    util.NewRateLimiter(spaceNativePushSendRate),
		eventSlots:     make(chan struct{}, spaceNativePushMaxInFlight),
		sendSlots:      make(chan struct{}, spaceNativePushConcurrency),
	}
}

func (n *SpaceNativePushSender) available() bool {
	return n != nil &&
		n.nativePushRepo != nil &&
		n.fcm != nil &&
		n.fcm.HasFCM() &&
		!viper.GetBool("internal.silent")
}

func (n *SpaceNativePushSender) Notify(activity SpaceActivity) {
	if !n.available() {
		return
	}
	select {
	case n.eventSlots <- struct{}{}:
		defer func() { <-n.eventSlots }()
	default:
		log.WithField("event", activity.Kind).Warn("Space native push queue full; dropping notification")
		return
	}
	if activity.Kind == spaceActivityPostCreated {
		n.notifyPostCreated(activity)
		return
	}
	deliveries := n.buildDeliveries(activity)
	if len(deliveries) == 0 {
		return
	}
	n.sendDeliveries(deliveries)
}

func (n *SpaceNativePushSender) notifyPostCreated(activity SpaceActivity) {
	rateKey := strconv.FormatInt(activity.Actor.UserID, 10) + ":" + spaceActivityPostCreated
	payload := spaceNativePushPayload{
		Version:      spaceNativePushVersion,
		Kind:         spaceActivityPostCreated,
		ActorSpaceID: activity.Actor.SpaceID,
		ActorSlug:    activity.Actor.Slug,
		PostSpaceID:  activity.Actor.SpaceID,
		PostID:       activity.PostID,
	}
	rateChecked := false
	afterToken := ""
	for {
		lookupCtx, cancel := context.WithTimeout(context.Background(), spaceNativePushLookupTimeout)
		subscriptions, err := n.nativePushRepo.ListActiveFriendSubscriptionsPage(
			lookupCtx,
			activity.Actor.SpaceID,
			afterToken,
			spaceNativePushFriendPageSize,
		)
		cancel()
		if err != nil {
			log.WithField("event", spaceActivityPostCreated).WithError(err).
				Error("Failed to list Space native push subscriptions")
			return
		}
		if len(subscriptions) == 0 {
			return
		}
		if !rateChecked {
			rateChecked = true
			if !n.allowSend(activity.Actor.UserID, rateKey) {
				return
			}
		}
		n.sendDeliveries([]spaceNativePushDelivery{{payload: payload, subscriptions: subscriptions}})
		if len(subscriptions) < spaceNativePushFriendPageSize {
			return
		}
		afterToken = subscriptions[len(subscriptions)-1].FCMToken
	}
}

func (n *SpaceNativePushSender) buildDeliveries(activity SpaceActivity) []spaceNativePushDelivery {
	actorKey := strconv.FormatInt(activity.Actor.UserID, 10)
	if activity.Kind == spaceActivityComment {
		if len(activity.CommentRecipients) == 0 {
			return nil
		}
		seen := make(map[int64]struct{}, len(activity.CommentRecipients))
		userIDs := make([]int64, 0, len(activity.CommentRecipients))
		for _, recipient := range activity.CommentRecipients {
			if recipient.UserID <= 0 || recipient.UserID == activity.Actor.UserID {
				continue
			}
			if _, exists := seen[recipient.UserID]; exists {
				continue
			}
			seen[recipient.UserID] = struct{}{}
			userIDs = append(userIDs, recipient.UserID)
		}
		if len(userIDs) == 0 {
			return nil
		}
		lookupCtx, cancel := context.WithTimeout(context.Background(), spaceNativePushLookupTimeout)
		subscriptions, err := n.nativePushRepo.ListActiveForUsers(lookupCtx, userIDs)
		cancel()
		if err != nil {
			log.WithField("event", activity.Kind).WithError(err).
				Error("Failed to list Space native push subscriptions")
			return nil
		}
		byUser := make(map[int64][]repo.SpaceNativePushSubscriptionRecord, len(userIDs))
		for _, sub := range subscriptions {
			byUser[sub.UserID] = append(byUser[sub.UserID], sub)
		}
		deliveries := make([]spaceNativePushDelivery, 0, len(activity.CommentRecipients))
		dispatched := make(map[int64]struct{}, len(userIDs))
		for _, recipient := range activity.CommentRecipients {
			if _, done := dispatched[recipient.UserID]; done {
				continue
			}
			userSubs := byUser[recipient.UserID]
			if len(userSubs) == 0 {
				continue
			}
			dispatched[recipient.UserID] = struct{}{}
			if !n.allowSend(activity.Actor.UserID, actorKey+":"+strconv.FormatInt(recipient.UserID, 10)) {
				continue
			}
			kind := recipient.Kind
			if kind != "comment_reply" && kind != "comment_reaction" {
				kind = spaceActivityComment
			}
			deliveries = append(deliveries, spaceNativePushDelivery{
				payload: spaceNativePushPayload{
					Version:      spaceNativePushVersion,
					Kind:         kind,
					ActorSpaceID: activity.Actor.SpaceID,
					ActorSlug:    activity.Actor.Slug,
					PostSpaceID:  activity.PostOwner.SpaceID,
					PostID:       activity.PostID,
					CommentID:    activity.CommentID,
				},
				subscriptions: userSubs,
			})
		}
		return deliveries
	}

	if activity.RecipientUserID <= 0 || activity.RecipientUserID == activity.Actor.UserID {
		return nil
	}
	lookupCtx, cancel := context.WithTimeout(context.Background(), spaceNativePushLookupTimeout)
	subscriptions, err := n.nativePushRepo.ListActiveForUsers(lookupCtx, []int64{activity.RecipientUserID})
	cancel()
	if err != nil {
		log.WithField("event", activity.Kind).WithError(err).
			Error("Failed to list Space native push subscriptions")
		return nil
	}
	if len(subscriptions) == 0 {
		return nil
	}
	if !n.allowSend(activity.Actor.UserID, actorKey+":"+strconv.FormatInt(activity.RecipientUserID, 10)) {
		return nil
	}
	payload := spaceNativePushPayload{
		Version:      spaceNativePushVersion,
		Kind:         activity.Kind,
		ActorSpaceID: activity.Actor.SpaceID,
		ActorSlug:    activity.Actor.Slug,
	}
	if activity.PostID > 0 {
		payload.PostSpaceID = activity.PostOwner.SpaceID
		payload.PostID = activity.PostID
	}
	return []spaceNativePushDelivery{{payload: payload, subscriptions: subscriptions}}
}

func (n *SpaceNativePushSender) allowSend(actorUserID int64, rateKey string) bool {
	limitContext, err := n.sendLimiter.Get(
		context.Background(),
		rateKey,
	)
	if err != nil {
		log.WithFields(log.Fields{
			"actor_user_id": actorUserID,
			"rate_key":      rateKey,
		}).WithError(err).Error("Failed to check Space native push rate limit")
		return false
	}
	if limitContext.Reached {
		return false
	}
	if limitContext.Remaining == 0 {
		log.WithFields(log.Fields{
			"actor_user_id": actorUserID,
			"rate_key":      rateKey,
			"reset_at":      limitContext.Reset,
		}).Warn("Space native push rate limit reached")
	}
	return true
}

func (n *SpaceNativePushSender) sendDeliveries(deliveries []spaceNativePushDelivery) {
	var wg sync.WaitGroup
	for _, delivery := range deliveries {
		plaintext, err := encodeNativePushPayload(delivery.payload)
		if err != nil {
			log.WithField("event", delivery.payload.Kind).WithError(err).
				Error("Failed to encode Space native push payload")
			continue
		}
		for _, sub := range delivery.subscriptions {
			wg.Add(1)
			n.sendSlots <- struct{}{}
			go func(sub repo.SpaceNativePushSubscriptionRecord, plaintext []byte, kind string) {
				defer wg.Done()
				defer func() { <-n.sendSlots }()
				n.sendSubscription(kind, plaintext, sub)
			}(sub, plaintext, delivery.payload.Kind)
		}
	}
	wg.Wait()
}

func (n *SpaceNativePushSender) sendSubscription(
	event string,
	paddedPlaintext []byte,
	sub repo.SpaceNativePushSubscriptionRecord,
) {
	ciphertext, err := sealNativePushPayload(sub.NotificationPublicKey, paddedPlaintext)
	if err != nil {
		log.WithField("event", event).WithError(err).
			Warn("Failed to encrypt Space native push payload")
		return
	}
	message := buildNativeFCMMessage(sub, ciphertext, time.Now())
	ctx, cancel := context.WithTimeout(context.Background(), spaceNativePushSendTimeout)
	defer cancel()
	if err := n.fcm.SendFCMMessage(ctx, message); err != nil {
		if errors.Is(err, ente.ErrPushTokenUnregistered) {
			if deleteErr := n.nativePushRepo.DeleteIfUnchanged(context.Background(), sub.FCMToken, sub.UpdatedAt, sub.NotificationPublicKey); deleteErr != nil {
				log.WithField("event", event).WithError(deleteErr).
					Error("Failed to delete unregistered Space native push subscription")
			}
			return
		}
		log.WithField("event", event).WithError(err).
			Warn("Failed to send Space native push notification")
	}
}

func encodeNativePushPayload(payload spaceNativePushPayload) ([]byte, error) {
	encoded, err := json.Marshal(payload)
	if err != nil {
		return nil, err
	}
	if len(encoded) > spaceNativePushPayloadBytes {
		payload.ActorSlug = ""
		encoded, err = json.Marshal(payload)
		if err != nil {
			return nil, err
		}
	}
	if len(encoded) > spaceNativePushPayloadBytes {
		return nil, errors.New("space native push payload exceeds fixed size")
	}
	if len(encoded) < spaceNativePushPayloadBytes {
		encoded = append(encoded, bytes.Repeat([]byte{' '}, spaceNativePushPayloadBytes-len(encoded))...)
	}
	return encoded, nil
}

func sealNativePushPayload(publicKeyBytes, paddedPlaintext []byte) (string, error) {
	publicKey, err := hpke.MLKEM768X25519().NewPublicKey(publicKeyBytes)
	if err != nil {
		return "", err
	}
	ciphertext, err := hpke.Seal(
		publicKey,
		hpke.HKDFSHA256(),
		hpke.ChaCha20Poly1305(),
		[]byte(spaceNativePushInfo),
		paddedPlaintext,
	)
	if err != nil {
		return "", err
	}
	return base64.StdEncoding.EncodeToString(ciphertext), nil
}

func buildNativeFCMMessage(
	sub repo.SpaceNativePushSubscriptionRecord,
	ciphertextB64 string,
	now time.Time,
) map[string]any {
	message := map[string]any{
		"token": sub.FCMToken,
		"data": map[string]string{
			"notificationCiphertext": ciphertextB64,
		},
	}
	if sub.Platform == "android" {
		message["android"] = map[string]string{
			"priority": "high",
			"ttl":      "86400s",
		}
	} else {
		message["apns"] = map[string]any{
			"headers": map[string]string{
				"apns-push-type":  "alert",
				"apns-priority":   "10",
				"apns-expiration": strconv.FormatInt(now.Add(24*time.Hour).Unix(), 10),
			},
			"payload": map[string]any{
				"aps": map[string]any{
					"mutable-content": 1,
					"sound":           "default",
					"alert": map[string]string{
						"title": "Ente Space",
						"body":  "New activity",
					},
				},
			},
		}
	}
	return message
}
