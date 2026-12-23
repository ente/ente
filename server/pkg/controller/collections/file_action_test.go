package collections

import (
	"errors"
	"strings"
	"testing"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/internal/testutil"
	"github.com/ente/museum/pkg/controller/access"
	"github.com/ente/museum/pkg/repo"
	"github.com/ente/museum/pkg/utils/auth"
	"github.com/stretchr/testify/require"
)

func TestCollectionActionCreationApp(t *testing.T) {
	db, collectionRepo, ownerID, adminID := setupCollectionShareTest(t)
	t.Cleanup(func() {
		_, err := db.Exec(`DELETE FROM collection_actions`)
		require.NoError(t, err)
	})
	controller := &CollectionController{
		AccessCtrl:            access.NewAccessController(collectionRepo, nil),
		CollectionRepo:        collectionRepo,
		FileRepo:              &repo.FileRepository{DB: db},
		CollectionActionsRepo: &repo.CollectionActionsRepository{DB: db},
	}
	for _, app := range []ente.App{ente.Photos, ente.Locker} {
		for _, action := range []string{ente.ActionRemove, ente.ActionDeleteSuggested} {
			t.Run(string(app)+"/"+action, func(t *testing.T) {
				collection, err := collectionRepo.Create(ente.Collection{
					Owner: ente.CollectionUser{ID: ownerID}, App: string(app), Type: "album",
					EncryptedKey: "key", KeyDecryptionNonce: "nonce", Name: "collection", UpdationTime: 1,
				})
				require.NoError(t, err)
				addShareTestShare(t, collectionRepo, collection.ID, ownerID, adminID, ente.ADMIN)
				fileIDs := []int64{
					addShareTestOwnerFile(t, db, collection.ID, ownerID),
					addShareTestOwnerFile(t, db, collection.ID, ownerID),
				}
				ctx := newBatchShareTestContext(adminID)
				ctx.Set(auth.AppContextKey, app)
				if action == ente.ActionRemove {
					err = controller.RemoveFilesV3(ctx, adminID, ente.RemoveFilesV3Request{CollectionID: collection.ID, FileIDs: fileIDs})
				} else {
					err = controller.SuggestDeleteInSharedCollection(ctx, ente.SuggestDeleteRequest{CollectionID: collection.ID, FileIDs: fileIDs})
				}
				require.NoError(t, err)
				rows, err := db.Query(`SELECT app, action, file_id FROM collection_actions
				    WHERE collection_id = $1 ORDER BY file_id`, collection.ID)
				require.NoError(t, err)
				defer rows.Close()
				actions := make(map[string][]int64)
				for rows.Next() {
					var storedApp, storedAction string
					var fileID int64
					require.NoError(t, rows.Scan(&storedApp, &storedAction, &fileID))
					require.Equal(t, string(app), storedApp)
					actions[storedAction] = append(actions[storedAction], fileID)
				}
				require.NoError(t, rows.Err())
				want := map[string][]int64{ente.ActionRemove: fileIDs}
				if action == ente.ActionDeleteSuggested {
					want[ente.ActionDeleteSuggested] = fileIDs
				}
				require.Equal(t, want, actions)
			})
		}
	}
}

func TestSuggestDeleteRollsBackRemoval(t *testing.T) {
	db, collectionRepo, ownerID, adminID := setupCollectionShareTest(t)
	otherID := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 3, Email: "other@example.com", CreationTime: 1})
	id := createShareTestCollection(t, collectionRepo, ownerID)
	addShareTestShare(t, collectionRepo, id, ownerID, adminID, ente.ADMIN)
	ownerFile := addShareTestOwnerFile(t, db, id, ownerID)
	otherFile := addShareTestOwnerFile(t, db, id, otherID)
	_, err := db.Exec(`UPDATE collection_files SET c_owner_id = $1 WHERE collection_id = $2 AND file_id = $3`, ownerID, id, otherFile)
	require.NoError(t, err)
	collectionRepo.FileRepo = &repo.FileRepository{DB: db}
	controller := newBatchShareTestController(db, collectionRepo)
	controller.FileRepo = collectionRepo.FileRepo
	controller.CollectionActionsRepo = &repo.CollectionActionsRepository{DB: db}
	ctx := newBatchShareTestContext(adminID)
	req := ente.SuggestDeleteRequest{CollectionID: id, FileIDs: []int64{ownerFile, otherFile}}

	_, err = db.Exec(`ALTER TABLE collection_actions ADD CONSTRAINT test_fail_suggestion CHECK (action <> 'DELETE_SUGGESTED') NOT VALID`)
	require.NoError(t, err)
	t.Cleanup(func() {
		_, err := db.Exec(`ALTER TABLE collection_actions DROP CONSTRAINT IF EXISTS test_fail_suggestion`)
		require.NoError(t, err)
		_, err = db.Exec(`DELETE FROM collection_actions WHERE collection_id = $1`, id)
		require.NoError(t, err)
	})
	require.ErrorContains(t, controller.SuggestDeleteInSharedCollection(ctx, req), "test_fail_suggestion")
	active, err := collectionRepo.FilterActiveFileIDsInCollection(ctx, id, req.FileIDs)
	require.NoError(t, err)
	require.Equal(t, req.FileIDs, active)

	_, err = db.Exec(`ALTER TABLE collection_actions DROP CONSTRAINT test_fail_suggestion`)
	require.NoError(t, err)
	require.NoError(t, controller.SuggestDeleteInSharedCollection(ctx, req))
	active, err = collectionRepo.FilterActiveFileIDsInCollection(ctx, id, req.FileIDs)
	require.NoError(t, err)
	require.Empty(t, active)
	var removes, suggestions int
	require.NoError(t, db.QueryRow(`SELECT count(*) FILTER (WHERE action = 'REMOVE'),
            count(*) FILTER (WHERE action = 'DELETE_SUGGESTED')
        FROM collection_actions WHERE collection_id = $1`, id).Scan(&removes, &suggestions))
	require.Equal(t, 1, removes)
	require.Equal(t, 2, suggestions)
}

func TestMoveFilesRejectsSameCollection(t *testing.T) {
	const collectionID = int64(1)
	err := (&CollectionController{}).MoveFiles(nil, ente.MoveFilesRequest{
		FromCollectionID: collectionID,
		ToCollectionID:   collectionID,
	})
	var apiErr *ente.ApiError
	if !errors.As(err, &apiErr) || apiErr.Code != ente.BadRequest {
		t.Fatalf("MoveFiles() error = %v, want %s", err, ente.BadRequest)
	}
}

func TestCollectionFileActionsRejectInvalidItems(t *testing.T) {
	controller := &CollectionController{}
	valid := ente.CollectionFileItem{
		ID:                 1,
		EncryptedKey:       b64OfLen(encryptedCollectionKeyLen),
		KeyDecryptionNonce: b64OfLen(secretboxNonceBytes),
	}
	if err := validateCollectionFileItems([]ente.CollectionFileItem{valid}); err != nil {
		t.Fatalf("valid item rejected: %v", err)
	}
	add := func(files []ente.CollectionFileItem) error { return controller.AddFiles(nil, 1, files, 1) }
	restore := func(files []ente.CollectionFileItem) error { return controller.RestoreFiles(nil, 1, 1, files) }
	move := func(files []ente.CollectionFileItem) error {
		return controller.MoveFiles(nil, ente.MoveFilesRequest{FromCollectionID: 1, ToCollectionID: 2, Files: files})
	}
	copyFiles := func(files []ente.CollectionFileItem) error {
		return controller.IsCopyAllowed(nil, 1, ente.CopyFileSyncRequest{SrcCollectionID: 1, DstCollection: 2, CollectionFileItems: files})
	}
	tests := []struct {
		name    string
		invalid ente.CollectionFileItem
		call    func([]ente.CollectionFileItem) error
	}{
		{"add missing ID", ente.CollectionFileItem{EncryptedKey: valid.EncryptedKey, KeyDecryptionNonce: valid.KeyDecryptionNonce}, add},
		{"add short key", ente.CollectionFileItem{ID: 2, EncryptedKey: b64OfLen(encryptedCollectionKeyLen - 1), KeyDecryptionNonce: valid.KeyDecryptionNonce}, add},
		{"restore missing key", ente.CollectionFileItem{ID: 2, KeyDecryptionNonce: valid.KeyDecryptionNonce}, restore},
		{"move missing nonce", ente.CollectionFileItem{ID: 2, EncryptedKey: valid.EncryptedKey}, move},
		{"copy missing ID", ente.CollectionFileItem{EncryptedKey: valid.EncryptedKey, KeyDecryptionNonce: valid.KeyDecryptionNonce}, copyFiles},
		{"copy short key", ente.CollectionFileItem{ID: 2, EncryptedKey: b64OfLen(encryptedCollectionKeyLen - 1), KeyDecryptionNonce: valid.KeyDecryptionNonce}, copyFiles},
		{"copy invalid base64 key", ente.CollectionFileItem{ID: 2, EncryptedKey: strings.Repeat("!", len(valid.EncryptedKey)), KeyDecryptionNonce: valid.KeyDecryptionNonce}, copyFiles},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			err := tt.call([]ente.CollectionFileItem{valid, tt.invalid})
			var apiErr *ente.ApiError
			if !errors.As(err, &apiErr) || apiErr.Code != ente.BadRequest {
				t.Fatalf("error = %v, want %s", err, ente.BadRequest)
			}
		})
	}
}
