package repo

import (
	"context"
	"encoding/base64"
	"fmt"
	"testing"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/internal/testutil"
	baserepo "github.com/ente/museum/pkg/repo"
	"github.com/ente/museum/pkg/utils/auth"
	"github.com/stretchr/testify/require"
)

func insertNativePushToken(t *testing.T, module *Module, userID int64, app ente.App, rawToken string) []byte {
	t.Helper()
	require.NoError(t, (&baserepo.UserAuthRepository{DB: module.Sessions.DB}).AddToken(userID, app, rawToken, "127.0.0.1", "space-test"))
	tokenHash := auth.HashToken(rawToken)
	return tokenHash[:]
}

func registerSharedPushToken(
	t *testing.T,
	module *Module,
	userID int64,
	sessionHash []byte,
	fcmToken, platform string,
	publicKey []byte,
) {
	t.Helper()
	require.NoError(t, (&baserepo.PushTokenRepository{DB: module.NativePush.DB}).AddToken(
		userID,
		sessionHash,
		ente.PushTokenRequest{
			FCMToken:        fcmToken,
			Platform:        &platform,
			NotificationKey: publicKey,
		},
	))
}

func testNativePushPublicKey(t *testing.T) []byte {
	t.Helper()
	_, pub := testutil.PQKeyPair(t)
	raw, err := base64.StdEncoding.DecodeString(pub)
	require.NoError(t, err)
	return raw
}

func TestNativePushFilteringReassignmentAndRevocation(t *testing.T) {
	ctx := context.Background()
	module := newSpaceTestModule(t)
	authRepo := &baserepo.UserAuthRepository{DB: module.NativePush.DB}
	aliceID := insertSpaceUser(t, module, "alice-native-push@example.com", "alice-pub")
	bobID := insertSpaceUser(t, module, "bob-native-push@example.com", "bob-pub")

	aliceSpaceHash := insertNativePushToken(t, module, aliceID, ente.Space, "alice-space-1")
	aliceSpace2Hash := insertNativePushToken(t, module, aliceID, ente.Space, "alice-space-2")
	aliceKeylessHash := insertNativePushToken(t, module, aliceID, ente.Space, "alice-keyless-1")
	alicePhotosHash := insertNativePushToken(t, module, aliceID, ente.Photos, "alice-photos-1")
	aliceLockerHash := insertNativePushToken(t, module, aliceID, ente.Locker, "alice-locker-1")
	aliceDeletedHash := insertNativePushToken(t, module, aliceID, ente.Space, "alice-deleted-1")
	bobSpaceHash := insertNativePushToken(t, module, bobID, ente.Space, "bob-space-1")
	key1 := testNativePushPublicKey(t)
	key2 := testNativePushPublicKey(t)

	// Rotating token on a Space session replaces the prior token for that session.
	registerSharedPushToken(t, module, aliceID, aliceSpaceHash, "tok-old", "ios", key1)
	registerSharedPushToken(t, module, aliceID, aliceSpaceHash, "tok-shared", "ios", key1)
	require.Equal(t, int64(0), countSpaceRows(t, module, `SELECT COUNT(*) FROM push_tokens WHERE fcm_token = 'tok-old'`))
	registerSharedPushToken(t, module, aliceID, aliceSpace2Hash, "tok-space-2", "android", key1)
	registerSharedPushToken(t, module, aliceID, aliceKeylessHash, "tok-keyless", "ios", nil)
	registerSharedPushToken(t, module, aliceID, alicePhotosHash, "tok-photos", "ios", key1)
	registerSharedPushToken(t, module, aliceID, aliceLockerHash, "tok-locker", "android", key1)
	registerSharedPushToken(t, module, aliceID, aliceDeletedHash, "tok-deleted-session", "ios", key1)
	_, err := module.NativePush.DB.Exec(`UPDATE tokens SET is_deleted = TRUE WHERE token_hash = $1`, aliceDeletedHash)
	require.NoError(t, err)

	// Only active Space sessions with a notification key are eligible.
	aliceSubs, err := module.NativePush.ListActiveForUsers(ctx, []int64{aliceID})
	require.NoError(t, err)
	require.Len(t, aliceSubs, 2)
	require.Equal(t, "tok-shared", aliceSubs[0].FCMToken)
	require.Equal(t, "tok-space-2", aliceSubs[1].FCMToken)

	// Revoking one Space session automatically removes its push_tokens row.
	_, err = authRepo.RemoveTokenByHash(aliceID, aliceSpace2Hash)
	require.NoError(t, err)
	aliceSubs, err = module.NativePush.ListActiveForUsers(ctx, []int64{aliceID})
	require.NoError(t, err)
	require.Len(t, aliceSubs, 1)
	require.Equal(t, "tok-shared", aliceSubs[0].FCMToken)

	// Same FCM token registered by Bob atomically reassigns the row to Bob.
	registerSharedPushToken(t, module, bobID, bobSpaceHash, "tok-shared", "android", key2)
	aliceSubs, err = module.NativePush.ListActiveForUsers(ctx, []int64{aliceID})
	require.NoError(t, err)
	require.Empty(t, aliceSubs)

	bobSubs, err := module.NativePush.ListActiveForUsers(ctx, []int64{bobID})
	require.NoError(t, err)
	require.Len(t, bobSubs, 1)
	require.Equal(t, "tok-shared", bobSubs[0].FCMToken)
	require.Equal(t, "android", bobSubs[0].Platform)
	require.Equal(t, key2, bobSubs[0].NotificationPublicKey)

	// DeleteIfUnchanged protects newer row when updated_at or notification_public_key changes.
	staleUpdatedAt := bobSubs[0].UpdatedAt
	key3 := testNativePushPublicKey(t)
	_, err = module.NativePush.DB.Exec(`
		UPDATE push_tokens
		SET updated_at = updated_at + 1000
		WHERE fcm_token = 'tok-shared'
	`)
	require.NoError(t, err)
	require.NoError(t, module.NativePush.DeleteIfUnchanged(ctx, "tok-shared", staleUpdatedAt, key2))
	bobSubs, err = module.NativePush.ListActiveForUsers(ctx, []int64{bobID})
	require.NoError(t, err)
	require.Len(t, bobSubs, 1)

	require.NoError(t, module.NativePush.DeleteIfUnchanged(ctx, "tok-shared", bobSubs[0].UpdatedAt, key3))
	bobSubs, err = module.NativePush.ListActiveForUsers(ctx, []int64{bobID})
	require.NoError(t, err)
	require.Len(t, bobSubs, 1)

	require.NoError(t, module.NativePush.DeleteIfUnchanged(ctx, "tok-shared", bobSubs[0].UpdatedAt, key2))
	bobSubs, err = module.NativePush.ListActiveForUsers(ctx, []int64{bobID})
	require.NoError(t, err)
	require.Empty(t, bobSubs)

	// RemoveTokensForApps(Space) removes Space push_tokens while keeping Photos/Locker rows.
	registerSharedPushToken(t, module, bobID, bobSpaceHash, "tok-bob-revoke", "android", key2)
	_, err = authRepo.RemoveTokensForApps(bobID, []ente.App{ente.Space})
	require.NoError(t, err)
	bobSubs, err = module.NativePush.ListActiveForUsers(ctx, []int64{bobID})
	require.NoError(t, err)
	require.Empty(t, bobSubs)
	require.Equal(t, int64(1), countSpaceRows(t, module, `SELECT COUNT(*) FROM push_tokens WHERE fcm_token = 'tok-photos'`))
	require.Equal(t, int64(1), countSpaceRows(t, module, `SELECT COUNT(*) FROM push_tokens WHERE fcm_token = 'tok-locker'`))
}

func TestNativePushFiltersInactiveAndPaginatesFriends(t *testing.T) {
	ctx := context.Background()
	module := newSpaceTestModule(t)
	key := testNativePushPublicKey(t)

	authorID := insertSpaceUser(t, module, "author-np@example.com", "author-pub")
	authorSpace, err := testCreateSpace(ctx, module, authorID, "author_np", "k", "author-pub", "s", "n", "p")
	require.NoError(t, err)
	authorHash := insertNativePushToken(t, module, authorID, ente.Space, "author-token")
	registerSharedPushToken(t, module, authorID, authorHash, "fcm-0-author", "ios", key)

	var expectedTokens []string
	for i := 1; i <= 7; i++ {
		friendID := insertSpaceUser(t, module, fmt.Sprintf("friend-%d-np@example.com", i), fmt.Sprintf("fp-%d", i))
		friendSpace, err := testCreateSpace(ctx, module, friendID, fmt.Sprintf("friend_%d_np", i), "k", fmt.Sprintf("fp-%d", i), "s", "n", "p")
		require.NoError(t, err)
		require.NoError(t, testAddFriend(ctx, module, friendID, friendSpace.SpaceID, authorSpace.SpaceID, "a", authorSpace.CurrentVersion, "f", friendSpace.CurrentVersion))
		token := fmt.Sprintf("fcm-%d-friend", i)
		switch i {
		case 4:
			// Soft-deleted session token must be excluded.
			tokenHash := insertNativePushToken(t, module, friendID, ente.Space, fmt.Sprintf("friend-token-%d", i))
			registerSharedPushToken(t, module, friendID, tokenHash, token, "android", key)
			_, err = module.NativePush.DB.Exec(`UPDATE tokens SET is_deleted = TRUE WHERE token_hash = $1`, tokenHash)
			require.NoError(t, err)
		case 5:
			// Deleted user (encrypted_email IS NULL) must be excluded.
			tokenHash := insertNativePushToken(t, module, friendID, ente.Space, fmt.Sprintf("friend-token-%d", i))
			registerSharedPushToken(t, module, friendID, tokenHash, token, "android", key)
			_, err = module.NativePush.DB.Exec(`UPDATE users SET encrypted_email = NULL WHERE user_id = $1`, friendID)
			require.NoError(t, err)
		case 6:
			// Photos token must be excluded.
			photosHash := insertNativePushToken(t, module, friendID, ente.Photos, fmt.Sprintf("friend-photos-%d", i))
			registerSharedPushToken(t, module, friendID, photosHash, token, "android", key)
		case 7:
			// Keyless Space row must be excluded.
			tokenHash := insertNativePushToken(t, module, friendID, ente.Space, fmt.Sprintf("friend-token-%d", i))
			registerSharedPushToken(t, module, friendID, tokenHash, token, "ios", nil)
		default:
			tokenHash := insertNativePushToken(t, module, friendID, ente.Space, fmt.Sprintf("friend-token-%d", i))
			registerSharedPushToken(t, module, friendID, tokenHash, token, "android", key)
			expectedTokens = append(expectedTokens, token)
		}
	}

	// Stranger is excluded.
	strangerID := insertSpaceUser(t, module, "stranger-np@example.com", "stranger-pub")
	_, err = testCreateSpace(ctx, module, strangerID, "stranger_np", "k", "stranger-pub", "s", "n", "p")
	require.NoError(t, err)
	strangerHash := insertNativePushToken(t, module, strangerID, ente.Space, "stranger-token")
	registerSharedPushToken(t, module, strangerID, strangerHash, "fcm-9-stranger", "android", key)

	var collected []string
	after := ""
	pages := 0
	for {
		page, err := module.NativePush.ListActiveFriendSubscriptionsPage(ctx, authorSpace.SpaceID, after, 2)
		require.NoError(t, err)
		if len(page) == 0 {
			break
		}
		pages++
		for _, sub := range page {
			collected = append(collected, sub.FCMToken)
		}
		if len(page) < 2 {
			break
		}
		after = page[len(page)-1].FCMToken
	}
	require.Equal(t, 2, pages)
	require.Equal(t, expectedTokens, collected)
}
