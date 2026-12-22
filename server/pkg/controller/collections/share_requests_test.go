package collections

import (
	"encoding/json"
	"fmt"
	"testing"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/pkg/utils/auth"
	"github.com/stretchr/testify/require"
)

func TestValidateCollectionShareRequest(t *testing.T) {
	ctx := newBatchShareTestContext(2)
	ctx.Set(auth.AppContextKey, ente.Photos)
	ids := make([]int64, ente.MaxCollectionShareBatchSize+1)
	for i := range ids {
		ids[i] = int64(i + 1)
	}
	for _, size := range []int{1, ente.MaxCollectionShareBatchSize} {
		recipient, err := validateCollectionShareRequest(ctx, 1, ids[:size])
		require.NoError(t, err)
		require.Equal(t, int64(2), recipient)
	}

	for _, test := range []struct {
		name    string
		inviter int64
		ids     []int64
		want    error
	}{
		{"missing inviter", 0, ids[:1], ente.ErrBadRequest},
		{"negative inviter", -1, ids[:1], ente.ErrBadRequest},
		{"self invitation", 2, ids[:1], ente.ErrBadRequest},
		{"empty batch", 1, nil, ente.ErrBadRequest},
		{"oversized batch", 1, ids, ente.ErrBatchSizeTooLarge},
		{"invalid ID", 1, []int64{1, 0}, ente.ErrBadRequest},
		{"duplicate ID", 1, []int64{1, 2, 1}, ente.ErrBadRequest},
	} {
		t.Run(test.name, func(t *testing.T) {
			_, err := validateCollectionShareRequest(ctx, test.inviter, test.ids)
			require.ErrorIs(t, err, test.want)
		})
	}
}

func TestShareRequestsRequirePhotosSession(t *testing.T) {
	ctx := newBatchShareTestContext(2)
	_, err := validateCollectionShareRequest(ctx, 1, []int64{3})
	require.ErrorIs(t, err, ente.ErrAuthenticationRequired)

	ctx.Set(auth.AppContextKey, ente.Locker)
	_, err = validateCollectionShareRequest(ctx, 1, []int64{3})
	require.ErrorIs(t, err, ente.ErrPermissionDenied)

	ctx.Set(auth.AppContextKey, ente.Photos)
	ctx.Request.Header.Del("X-Auth-User-ID")
	_, err = validateCollectionShareRequest(ctx, 1, []int64{3})
	require.ErrorIs(t, err, ente.ErrAuthenticationRequired)
}

func TestAcceptCollectionShareRequestAutoAcceptFuture(t *testing.T) {
	db, collectionRepo, owner, recipient := setupCollectionShareTest(t)
	controller := newBatchShareTestController(db, collectionRepo)
	ctx := newBatchShareTestContext(recipient)
	ctx.Set(auth.AppContextKey, ente.Photos)
	invite := func() int64 {
		t.Helper()
		id := createShareTestCollection(t, collectionRepo, owner)
		addShareTestShare(t, collectionRepo, id, owner, recipient, ente.VIEWER)
		_, err := db.Exec(`UPDATE collection_shares SET acceptance_status = 'PENDING', invited_by_user_id = $1
			WHERE collection_id = $2`, owner, id)
		require.NoError(t, err)
		return id
	}
	checkPreference := func(want int) {
		t.Helper()
		var count int
		require.NoError(t, db.QueryRow(`SELECT COUNT(*) FROM collection_share_auto_accept
			WHERE recipient_user_id = $1 AND inviter_user_id = $2`, recipient, owner).Scan(&count))
		require.Equal(t, want, count)
	}

	_, err := db.Exec(`INSERT INTO remote_store(user_id, key_name, key_value) VALUES ($1, 'internalUser', 'true')`, recipient)
	require.NoError(t, err)
	var req ente.AcceptCollectionShareRequest
	for _, flag := range []string{"", `,"autoAcceptFuture":false`} {
		body := fmt.Sprintf(`{"inviterUserID":%d,"collectionIDs":[%d]%s}`, owner, invite(), flag)
		require.NoError(t, json.Unmarshal([]byte(body), &req))
		require.NoError(t, controller.AcceptCollectionShareRequest(ctx, req))
		checkPreference(0)
	}
	req.AutoAcceptFuture = true
	_, err = db.Exec(`DELETE FROM remote_store WHERE user_id = $1 AND key_name = 'internalUser'`, recipient)
	require.NoError(t, err)
	require.NoError(t, controller.AcceptCollectionShareRequest(ctx, req))
	checkPreference(0)
	_, err = db.Exec(`INSERT INTO remote_store(user_id, key_name, key_value) VALUES ($1, 'internalUser', 'true')`, recipient)
	require.NoError(t, err)
	require.NoError(t, controller.AcceptCollectionShareRequest(ctx, req))
	require.NoError(t, controller.AcceptCollectionShareRequest(ctx, req))
	checkPreference(1)

	req.AutoAcceptFuture = false
	require.NoError(t, controller.AcceptCollectionShareRequest(ctx, req))
	require.NoError(t, controller.DeclineCollectionShareRequest(ctx, ente.DeclineCollectionShareRequest{
		InviterUserID: owner, CollectionIDs: []int64{invite()},
	}))
	checkPreference(1)
}
