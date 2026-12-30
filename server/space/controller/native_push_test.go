package controller

import (
	"bytes"
	"context"
	"crypto/hpke"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/internal/testutil"
	baserepo "github.com/ente/museum/pkg/repo"
	"github.com/ente/museum/pkg/utils/auth"
	"github.com/ente/museum/space/repo"
	"github.com/spf13/viper"
	"github.com/stretchr/testify/require"
)

type fakeSpaceFCMSender struct {
	mu       sync.Mutex
	hasFCM   bool
	messages []map[string]any
	errByTok map[string]error
}

func (f *fakeSpaceFCMSender) HasFCM() bool { return f.hasFCM }

func (f *fakeSpaceFCMSender) SendFCMMessage(_ context.Context, message map[string]any) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.messages = append(f.messages, message)
	token, _ := message["token"].(string)
	if f.errByTok != nil {
		if err, ok := f.errByTok[token]; ok {
			return err
		}
	}
	return nil
}

func (f *fakeSpaceFCMSender) takeMessages() []map[string]any {
	f.mu.Lock()
	defer f.mu.Unlock()
	out := f.messages
	f.messages = nil
	return out
}

func insertControllerSpaceToken(t *testing.T, repos *repo.Module, userID int64, rawToken string) []byte {
	t.Helper()
	require.NoError(t, (&baserepo.UserAuthRepository{DB: repos.NativePush.DB}).AddToken(userID, ente.Space, rawToken, "127.0.0.1", "space-test"))
	hash := auth.HashToken(rawToken)
	return hash[:]
}

func decryptNativePayload(t *testing.T, priv hpke.PrivateKey, msg map[string]any) ([]byte, spaceNativePushPayload) {
	t.Helper()
	data, ok := msg["data"].(map[string]string)
	require.True(t, ok)
	ctB64 := data["notificationCiphertext"]
	require.NotEmpty(t, ctB64)
	raw, err := testutil.OpenPQ(priv, ctB64, spaceNativePushInfo, nil)
	require.NoError(t, err)
	require.Len(t, raw, spaceNativePushPayloadBytes)
	var payload spaceNativePushPayload
	require.NoError(t, json.Unmarshal(raw, &payload))
	return raw, payload
}

func TestSpaceNativePushEncodingAndPlatformMessages(t *testing.T) {
	priv, pubB64 := testutil.PQKeyPair(t)
	pub, err := base64.StdEncoding.DecodeString(pubB64)
	require.NoError(t, err)

	encoded, err := encodeNativePushPayload(spaceNativePushPayload{
		Version:      1,
		Kind:         spaceActivityComment,
		ActorSpaceID: "space_actor",
		ActorSlug:    "alice",
		PostSpaceID:  "space_owner",
		PostID:       42,
		CommentID:    "c-1",
	})
	require.NoError(t, err)
	require.Len(t, encoded, spaceNativePushPayloadBytes)
	require.True(t, bytes.HasSuffix(encoded, []byte("   ")))
	ct, err := sealNativePushPayload(pub, encoded)
	require.NoError(t, err)

	// Long slug is omitted before failing fixed-size check.
	longEncoded, err := encodeNativePushPayload(spaceNativePushPayload{
		Version:      1,
		Kind:         spaceActivityMessageSent,
		ActorSpaceID: "space_actor",
		ActorSlug:    strings.Repeat("a", 600),
	})
	require.NoError(t, err)
	require.Len(t, longEncoded, spaceNativePushPayloadBytes)
	var decoded spaceNativePushPayload
	require.NoError(t, json.Unmarshal(longEncoded, &decoded))
	require.Empty(t, decoded.ActorSlug)

	now := time.Unix(1_800_000_000, 0)
	androidMsg := buildNativeFCMMessage(repo.SpaceNativePushSubscriptionRecord{FCMToken: "tok-a", Platform: "android"}, ct, now)
	require.NotContains(t, androidMsg, "apns")
	require.Equal(t, map[string]string{"priority": "high", "ttl": "86400s"}, androidMsg["android"])
	_, payload := decryptNativePayload(t, priv, androidMsg)
	require.Equal(t, int64(42), payload.PostID)
	require.Equal(t, "c-1", payload.CommentID)

	iosMsg := buildNativeFCMMessage(repo.SpaceNativePushSubscriptionRecord{FCMToken: "tok-i", Platform: "ios"}, ct, now)
	require.NotContains(t, iosMsg, "android")
	apns, ok := iosMsg["apns"].(map[string]any)
	require.True(t, ok)
	aps := apns["payload"].(map[string]any)["aps"].(map[string]any)
	require.Equal(t, 1, aps["mutable-content"])
	require.Equal(t, "default", aps["sound"])
	require.Equal(t, map[string]string{"title": "Ente Space", "body": "New activity"}, aps["alert"])
}

func TestSpaceNativePushDeliveryUnregisteredAndRateLimit(t *testing.T) {
	_, repos, ctx := setupPostsControllerTest(t)
	aliceID := insertSpaceControllerUser(t, repos, "alice-np-ctrl@example.com", "a-pub")
	bobID := insertSpaceControllerUser(t, repos, "bob-np-ctrl@example.com", "b-pub")
	carolID := insertSpaceControllerUser(t, repos, "carol-np-ctrl@example.com", "c-pub")
	aliceSpace, err := testCreateSpace(ctx, repos, aliceID, "alice_np_ctrl", "k", "a-pub", "s", "n", "p")
	require.NoError(t, err)
	bobSpace, err := testCreateSpace(ctx, repos, bobID, "bob_np_ctrl", "k", "b-pub", "s", "n", "p")
	require.NoError(t, err)
	carolSpace, err := testCreateSpace(ctx, repos, carolID, "carol_np_ctrl", "k", "c-pub", "s", "n", "p")
	require.NoError(t, err)
	require.NoError(t, testAddFriend(ctx, repos, bobID, bobSpace.SpaceID, aliceSpace.SpaceID, "a", aliceSpace.CurrentVersion, "b", bobSpace.CurrentVersion))
	require.NoError(t, testAddFriend(ctx, repos, carolID, carolSpace.SpaceID, aliceSpace.SpaceID, "a", aliceSpace.CurrentVersion, "c", carolSpace.CurrentVersion))

	bobPriv, bobPubB64 := testutil.PQKeyPair(t)
	bobPub, err := base64.StdEncoding.DecodeString(bobPubB64)
	require.NoError(t, err)
	carolPriv, carolPubB64 := testutil.PQKeyPair(t)
	carolPub, err := base64.StdEncoding.DecodeString(carolPubB64)
	require.NoError(t, err)

	pushRepo := &baserepo.PushTokenRepository{DB: repos.NativePush.DB}
	bobHash := insertControllerSpaceToken(t, repos, bobID, "bob-space-token")
	carolHash := insertControllerSpaceToken(t, repos, carolID, "carol-space-token")
	androidPlatform := "android"
	iosPlatform := "ios"
	require.NoError(t, pushRepo.AddToken(bobID, bobHash, ente.PushTokenRequest{
		FCMToken:        "fcm-bob",
		Platform:        &androidPlatform,
		NotificationKey: bobPub,
	}))
	require.NoError(t, pushRepo.AddToken(carolID, carolHash, ente.PushTokenRequest{
		FCMToken:        "fcm-carol",
		Platform:        &iosPlatform,
		NotificationKey: carolPub,
	}))

	fcm := &fakeSpaceFCMSender{hasFCM: true}
	sender := NewSpaceNativePushSender(repos.NativePush, fcm)
	actor := spaceActivityActor(aliceSpace)

	// Self-notification is skipped.
	sender.Notify(SpaceActivity{Kind: spaceActivityMessageSent, Actor: actor, RecipientUserID: aliceID})
	require.Empty(t, fcm.takeMessages())

	// internal.silent suppresses delivery.
	viper.Set("internal.silent", true)
	t.Cleanup(func() { viper.Set("internal.silent", false) })
	sender.Notify(SpaceActivity{Kind: spaceActivityMessageSent, Actor: actor, RecipientUserID: bobID})
	require.Empty(t, fcm.takeMessages())
	viper.Set("internal.silent", false)

	// post_liked carries postSpaceId and postId.
	sender.Notify(SpaceActivity{Kind: spaceActivityPostLiked, Actor: actor, RecipientUserID: bobID, PostOwner: spaceActivityActor(bobSpace), PostID: 77})
	msgs := fcm.takeMessages()
	require.Len(t, msgs, 1)
	_, likePayload := decryptNativePayload(t, bobPriv, msgs[0])
	require.Equal(t, spaceNativePushPayload{
		Version:      1,
		Kind:         spaceActivityPostLiked,
		ActorSpaceID: aliceSpace.SpaceID,
		ActorSlug:    aliceSpace.SpaceSlug,
		PostSpaceID:  bobSpace.SpaceID,
		PostID:       77,
	}, likePayload)

	// comment sends distinct kind per recipient (and skips actor).
	sender.Notify(SpaceActivity{
		Kind:      spaceActivityComment,
		Actor:     actor,
		PostOwner: spaceActivityActor(bobSpace),
		PostID:    88,
		CommentID: "c-88",
		CommentRecipients: []repo.CommentNotificationRecipient{
			{UserID: aliceID, Kind: "comment"},
			{UserID: bobID, Kind: "comment"},
			{UserID: carolID, Kind: "comment_reply"},
		},
	})
	msgs = fcm.takeMessages()
	require.Len(t, msgs, 2)
	byTok := map[string]map[string]any{}
	for _, msg := range msgs {
		byTok[msg["token"].(string)] = msg
	}
	_, bobComment := decryptNativePayload(t, bobPriv, byTok["fcm-bob"])
	_, carolComment := decryptNativePayload(t, carolPriv, byTok["fcm-carol"])
	require.Equal(t, "comment", bobComment.Kind)
	require.Equal(t, "comment_reply", carolComment.Kind)
	require.Equal(t, "c-88", carolComment.CommentID)

	// post_created notifies active friends only.
	sender.Notify(SpaceActivity{Kind: spaceActivityPostCreated, Actor: actor, PostOwner: actor, PostID: 99})
	msgs = fcm.takeMessages()
	require.Len(t, msgs, 2)

	// Unregistered token is pruned only if unchanged.
	fcm.errByTok = map[string]error{"fcm-bob": fmt.Errorf("send failed: %w", ente.ErrPushTokenUnregistered)}
	sender.Notify(SpaceActivity{Kind: spaceActivityPokeSent, Actor: actor, RecipientUserID: bobID})
	require.Len(t, fcm.takeMessages(), 1)
	subs, err := repos.NativePush.ListActiveForUsers(ctx, []int64{bobID})
	require.NoError(t, err)
	require.Empty(t, subs)

	// Rate limit caps at 50 direct sends per actor-recipient pair per hour, without starving other recipients or post broadcasts.
	fcm.errByTok = nil
	require.NoError(t, pushRepo.AddToken(bobID, bobHash, ente.PushTokenRequest{
		FCMToken:        "fcm-bob-restored",
		Platform:        &androidPlatform,
		NotificationKey: bobPub,
	}))
	rlSender := NewSpaceNativePushSender(repos.NativePush, fcm)
	for range 50 {
		rlSender.Notify(SpaceActivity{Kind: spaceActivityMessageSent, Actor: actor, RecipientUserID: carolID})
	}
	require.Len(t, fcm.takeMessages(), 50)
	rlSender.Notify(SpaceActivity{Kind: spaceActivityMessageSent, Actor: actor, RecipientUserID: carolID})
	require.Empty(t, fcm.takeMessages())

	rlSender.Notify(SpaceActivity{Kind: spaceActivityMessageSent, Actor: actor, RecipientUserID: bobID})
	bobMsgs := fcm.takeMessages()
	require.Len(t, bobMsgs, 1)
	require.Equal(t, "fcm-bob-restored", bobMsgs[0]["token"])

	rlSender.Notify(SpaceActivity{Kind: spaceActivityPostCreated, Actor: actor, PostOwner: actor, PostID: 100})
	require.Len(t, fcm.takeMessages(), 2)
}

func TestSpaceNativePushDropsWhenQueueFull(t *testing.T) {
	fcm := &fakeSpaceFCMSender{hasFCM: true}
	sender := NewSpaceNativePushSender(&repo.NativePushRepository{}, fcm)
	for range spaceNativePushMaxInFlight {
		sender.eventSlots <- struct{}{}
	}
	sender.Notify(SpaceActivity{
		Kind:            spaceActivityMessageSent,
		Actor:           SpaceActivityActor{UserID: 1, SpaceID: "space_a", Slug: "alice"},
		RecipientUserID: 2,
	})
	require.Empty(t, fcm.takeMessages())
}

func TestSpaceNativePushDoesNotConsumeQuotaWithoutSubscription(t *testing.T) {
	_, repos, ctx := setupPostsControllerTest(t)
	aliceID := insertSpaceControllerUser(t, repos, "alice-quota@example.com", "aq-pub")
	bobID := insertSpaceControllerUser(t, repos, "bob-quota@example.com", "bq-pub")
	aliceSpace, err := testCreateSpace(ctx, repos, aliceID, "alice_quota", "k", "aq-pub", "s", "n", "p")
	require.NoError(t, err)
	bobSpace, err := testCreateSpace(ctx, repos, bobID, "bob_quota", "k", "bq-pub", "s", "n", "p")
	require.NoError(t, err)
	require.NoError(t, testAddFriend(ctx, repos, bobID, bobSpace.SpaceID, aliceSpace.SpaceID, "a", aliceSpace.CurrentVersion, "b", bobSpace.CurrentVersion))

	fcm := &fakeSpaceFCMSender{hasFCM: true}
	sender := NewSpaceNativePushSender(repos.NativePush, fcm)
	actor := spaceActivityActor(aliceSpace)

	for range 55 {
		sender.Notify(SpaceActivity{Kind: spaceActivityMessageSent, Actor: actor, RecipientUserID: bobID})
		sender.Notify(SpaceActivity{Kind: spaceActivityPostCreated, Actor: actor, PostOwner: actor, PostID: 1})
	}
	require.Empty(t, fcm.takeMessages())

	_, bobPubB64 := testutil.PQKeyPair(t)
	bobPub, err := base64.StdEncoding.DecodeString(bobPubB64)
	require.NoError(t, err)
	bobHash := insertControllerSpaceToken(t, repos, bobID, "bob-quota-token")
	androidPlatform := "android"
	require.NoError(t, (&baserepo.PushTokenRepository{DB: repos.NativePush.DB}).AddToken(bobID, bobHash, ente.PushTokenRequest{
		FCMToken:        "fcm-bob-quota",
		Platform:        &androidPlatform,
		NotificationKey: bobPub,
	}))

	sender.Notify(SpaceActivity{Kind: spaceActivityMessageSent, Actor: actor, RecipientUserID: bobID})
	require.Len(t, fcm.takeMessages(), 1)
	sender.Notify(SpaceActivity{Kind: spaceActivityPostCreated, Actor: actor, PostOwner: actor, PostID: 2})
	require.Len(t, fcm.takeMessages(), 1)
}

func TestCompositeSpaceActivityNotifierFansOutToAll(t *testing.T) {
	first := newRecordingSpaceActivityNotifier()
	second := newRecordingSpaceActivityNotifier()
	composite := NewSpaceActivityNotifier(nil, first, second)
	composite.Notify(SpaceActivity{
		Kind:            spaceActivityFriendRequested,
		Actor:           SpaceActivityActor{UserID: 1, SpaceID: "space_a", Slug: "alice"},
		RecipientUserID: 2,
	})
	require.Equal(t, spaceActivityFriendRequested, requireSpaceActivity(t, first).event)
	require.Equal(t, spaceActivityFriendRequested, requireSpaceActivity(t, second).event)
}
