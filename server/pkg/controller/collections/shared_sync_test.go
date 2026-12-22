package collections

import (
	"database/sql"
	"encoding/base64"
	"errors"
	"testing"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/internal/testutil"
	"github.com/ente/museum/pkg/repo"
	"github.com/ente/museum/pkg/utils/crypto"
	"github.com/stretchr/testify/require"
)

func TestSharedCollectionSyncReturnsShareesForEachCollection(t *testing.T) {
	db, collectionRepo, ownerID, shareeID := setupCollectionShareTest(t)
	otherID := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 3, Email: "other@example.com", CreationTime: 1})
	pendingID := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 4, Email: "pending@example.com", CreationTime: 1})
	first := createShareTestCollection(t, collectionRepo, ownerID)
	second := createShareTestCollection(t, collectionRepo, ownerID)
	addShareTestShare(t, collectionRepo, first, ownerID, shareeID, ente.VIEWER)
	addShareTestShare(t, collectionRepo, second, ownerID, shareeID, ente.ADMIN)
	addShareTestShare(t, collectionRepo, first, ownerID, otherID, ente.ADMIN)
	addShareTestShare(t, collectionRepo, second, ownerID, otherID, ente.ADMIN)
	require.NoError(t, collectionRepo.UnShare(second, otherID))
	addShareTestShare(t, collectionRepo, first, ownerID, pendingID, ente.VIEWER)
	addShareTestShare(t, collectionRepo, second, ownerID, pendingID, ente.VIEWER)
	_, err := db.Exec(`UPDATE collection_shares SET acceptance_status = 'PENDING' WHERE to_user_id = $1`, pendingID)
	require.NoError(t, err)

	collections, err := collectionRepo.GetCollectionsSharedWithUser(shareeID, 0, ente.Photos, nil)
	require.NoError(t, err)
	require.Len(t, collections, 2)
	shareesByCollection := make(map[int64][]ente.CollectionUser)
	for _, collection := range collections {
		shareesByCollection[collection.ID] = collection.Sharees
	}
	viewer := ente.CollectionUser{ID: shareeID, Email: "sharee@example.com", Role: ente.VIEWER}
	require.ElementsMatch(t, []ente.CollectionUser{viewer, {ID: otherID, Email: "other@example.com", Role: ente.ADMIN}}, shareesByCollection[first])
	require.ElementsMatch(t, []ente.CollectionUser{
		{ID: shareeID, Email: "sharee@example.com", Role: ente.ADMIN},
		{ID: pendingID, Email: "pending@example.com", Role: ente.VIEWER},
	}, shareesByCollection[second])
}

func TestSharedCollectionSyncUsesShareAndCollectionChanges(t *testing.T) {
	db, collectionRepo, ownerID, shareeID := setupCollectionShareTest(t)
	collectionID := createShareTestCollection(t, collectionRepo, ownerID)
	addShareTestShare(t, collectionRepo, collectionID, ownerID, shareeID, ente.VIEWER)

	sharedMetadata := ente.MagicMetadata{
		Version: 1,
		Count:   1,
		Data:    "sharee-metadata",
		Header:  "sharee-header",
	}
	if _, err := db.Exec(
		`UPDATE collection_shares SET magic_metadata = $1, updation_time = 2
		 WHERE collection_id = $2 AND to_user_id = $3`,
		sharedMetadata,
		collectionID,
		shareeID,
	); err != nil {
		t.Fatal(err)
	}

	limit := int64(10)
	changes, err := collectionRepo.GetCollectionsSharedWithUser(shareeID, 1, ente.Photos, &limit)
	if err != nil {
		t.Fatal(err)
	}
	if len(changes) != 1 {
		t.Fatalf("share-only changes = %d, want 1", len(changes))
	}
	if changes[0].UpdationTime != 2 {
		t.Fatalf("share-only updationTime = %d, want 2", changes[0].UpdationTime)
	}
	if changes[0].SharedMagicMetadata == nil || changes[0].SharedMagicMetadata.Data != sharedMetadata.Data {
		t.Fatalf("share-only metadata = %+v, want %+v", changes[0].SharedMagicMetadata, sharedMetadata)
	}

	if _, err := db.Exec(
		`UPDATE collections SET name = 'renamed collection', updation_time = 3
		 WHERE collection_id = $1`,
		collectionID,
	); err != nil {
		t.Fatal(err)
	}
	changes, err = collectionRepo.GetCollectionsSharedWithUser(shareeID, 2, ente.Photos, &limit)
	if err != nil {
		t.Fatal(err)
	}
	if len(changes) != 1 {
		t.Fatalf("collection-only changes = %d, want 1", len(changes))
	}
	if changes[0].UpdationTime != 3 || changes[0].Name != "renamed collection" {
		t.Fatalf("collection-only change = %+v", changes[0])
	}
}

func TestDeletedCollectionWithActiveShareSyncsAsDeleted(t *testing.T) {
	db, collectionRepo, ownerID, shareeID := setupCollectionShareTest(t)
	collectionID := createShareTestCollection(t, collectionRepo, ownerID)
	addShareTestShare(t, collectionRepo, collectionID, ownerID, shareeID, ente.VIEWER)

	if _, err := db.Exec(`UPDATE collection_shares SET updation_time = 2 WHERE collection_id = $1`, collectionID); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`UPDATE collections SET is_deleted = TRUE, updation_time = 3 WHERE collection_id = $1`, collectionID); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`UPDATE users SET encrypted_email = NULL, email_decryption_nonce = NULL WHERE user_id = $1`, ownerID); err != nil {
		t.Fatal(err)
	}

	changes, err := collectionRepo.GetCollectionsSharedWithUser(shareeID, 0, ente.Photos, nil)
	if err != nil {
		t.Fatal(err)
	}
	if len(changes) != 1 {
		t.Fatalf("changes after collection deletion = %d, want 1", len(changes))
	}
	tombstone := changes[0]
	if !tombstone.IsDeleted || tombstone.UpdationTime != 3 {
		t.Fatalf("tombstone deletion state = %+v, want time 3", tombstone)
	}
	if tombstone.Owner.Email != "" || len(tombstone.Sharees) != 0 || len(tombstone.PublicURLs) != 0 {
		t.Fatalf("deleted collection contains sharing details: %+v", tombstone)
	}
	var shareDeleted bool
	if err := db.QueryRow(`SELECT is_deleted FROM collection_shares WHERE collection_id = $1 AND to_user_id = $2`, collectionID, shareeID).Scan(&shareDeleted); err != nil {
		t.Fatal(err)
	}
	if shareDeleted {
		t.Fatal("diff sync unexpectedly changed the share row")
	}

	changes, err = collectionRepo.GetCollectionsSharedWithUser(shareeID, 3, ente.Photos, nil)
	if err != nil {
		t.Fatal(err)
	}
	if len(changes) != 0 {
		t.Fatalf("replayed tombstones = %d, want 0", len(changes))
	}
}

func TestPendingShareSyncsAsOneRemovalWithoutKeys(t *testing.T) {
	db, collectionRepo, ownerID, shareeID := setupCollectionShareTest(t)
	collectionID := createShareTestCollection(t, collectionRepo, ownerID)
	_, err := collectionRepo.Share(collectionID, ownerID, shareeID, "share-key", "pq-key", ente.ADMIN, 2, ownerID, false, false)
	require.NoError(t, err)
	metadata := ente.MagicMetadata{Version: 1, Count: 1, Data: "secret", Header: "header"}
	_, err = db.Exec(`UPDATE collection_shares SET acceptance_status = 'PENDING', magic_metadata = $1
		WHERE collection_id = $2 AND to_user_id = $3`, metadata, collectionID, shareeID)
	require.NoError(t, err)
	_, err = db.Exec(`UPDATE collections SET pub_magic_metadata = $1, updation_time = 3 WHERE collection_id = $2`, metadata, collectionID)
	require.NoError(t, err)

	changes, err := collectionRepo.GetCollectionsSharedWithUser(shareeID, 1, ente.Photos, nil)
	require.NoError(t, err)
	require.Equal(t, []ente.Collection{{
		ID: collectionID, Owner: ente.CollectionUser{ID: ownerID}, Type: "album",
		IsDeleted: true, UpdationTime: 2, Sharees: []ente.CollectionUser{}, PublicURLs: []ente.PublicURL{},
	}}, changes)

	changes, err = collectionRepo.GetCollectionsSharedWithUser(shareeID, 2, ente.Photos, nil)
	require.NoError(t, err)
	require.Empty(t, changes)
}

func TestPendingShareKeysAndAccess(t *testing.T) {
	db, collectionRepo, ownerID, shareeID := setupCollectionShareTest(t)
	_, err := db.Exec(`INSERT INTO remote_store(user_id, key_name, key_value) VALUES ($1, 'internalUser', 'true')`, shareeID)
	require.NoError(t, err)
	controller := newBatchShareTestController(db, collectionRepo)
	controller.UserRepo = &repo.UserRepository{DB: db}
	albumID := createShareTestCollection(t, collectionRepo, ownerID)
	classical := base64.StdEncoding.EncodeToString([]byte("album key"))
	_, err = collectionRepo.Share(albumID, ownerID, shareeID, classical, "pq-key", ente.ADMIN, 2, ownerID, false, false)
	require.NoError(t, err)
	_, err = db.Exec(`UPDATE collection_shares SET acceptance_status = 'PENDING', invited_by_user_id = $1
		WHERE collection_id = $2`, ownerID, albumID)
	require.NoError(t, err)

	invitation := func(acceptsPQ bool) ente.PendingCollectionShare {
		t.Helper()
		shares, err := controller.GetPendingCollectionShares(t.Context(), shareeID, acceptsPQ, controller.ReaderPQPublicKey(shareeID))
		require.NoError(t, err)
		require.Len(t, shares, 1)
		return shares[0]
	}
	legacy := invitation(false)
	require.Equal(t, classical, legacy.EncryptedKey)
	require.Empty(t, legacy.PQEncryptedKey)
	require.Empty(t, legacy.PQWrappedEncryptedKey)
	pq := invitation(true)
	require.Equal(t, "pq-key", pq.PQEncryptedKey)
	require.Empty(t, pq.EncryptedKey)
	require.Empty(t, pq.PQWrappedEncryptedKey)

	require.NoError(t, controller.UserRepo.SetKeyAttributes(shareeID, ente.KeyAttributes{
		KEKSalt: "salt", EncryptedKey: "key", KeyDecryptionNonce: "nonce", PublicKey: "public-key",
		EncryptedSecretKey: "secret-key", SecretKeyDecryptionNonce: "secret-nonce", MemLimit: 1, OpsLimit: 1,
	}))
	key, publicKey := testutil.PQKeyPair(t)
	_, err = controller.UserRepo.SetPQKeyAttributesIfAbsent(shareeID, ente.PQKeyAttributes{
		PublicKey: publicKey, EncryptedSecretKey: "pq-secret-key", SecretKeyDecryptionNonce: "pq-secret-nonce",
	})
	require.NoError(t, err)
	_, err = db.Exec(`UPDATE collection_shares SET pq_encrypted_key = NULL WHERE collection_id = $1`, albumID)
	require.NoError(t, err)
	wrapped := invitation(true)
	require.Empty(t, wrapped.EncryptedKey)
	require.Empty(t, wrapped.PQEncryptedKey)
	opened, err := testutil.OpenPQ(key, wrapped.PQWrappedEncryptedKey, crypto.PQInfoCollectionKeyWrapped, crypto.PQAAD(albumID))
	require.NoError(t, err)
	require.Equal(t, "album key", string(opened))

	_, _, err = controller.GetDiffV2(newBatchShareTestContext(shareeID), albumID, shareeID, 0, false)
	require.ErrorIs(t, err, sql.ErrNoRows)
	require.NoError(t, collectionRepo.UnShare(albumID, shareeID))
	shares, err := controller.GetPendingCollectionShares(t.Context(), shareeID, true, controller.ReaderPQPublicKey(shareeID))
	require.NoError(t, err)
	require.Empty(t, shares)
	_, _, err = controller.GetDiffV2(newBatchShareTestContext(shareeID), albumID, shareeID, 0, false)
	require.ErrorIs(t, err, sql.ErrNoRows)
}

func TestUnshareEmitsOneRedactedTombstone(t *testing.T) {
	db, collectionRepo, ownerID, shareeID := setupCollectionShareTest(t)
	collectionID := createShareTestCollection(t, collectionRepo, ownerID)
	addShareTestShare(t, collectionRepo, collectionID, ownerID, shareeID, ente.VIEWER)

	metadata := ente.MagicMetadata{Version: 1, Count: 1, Data: "secret", Header: "header"}
	if _, err := db.Exec(
		`UPDATE collections
		 SET encrypted_name = 'encrypted-name', name_decryption_nonce = 'name-nonce',
		     magic_metadata = $1, pub_magic_metadata = $1
		 WHERE collection_id = $2`,
		metadata,
		collectionID,
	); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(
		`UPDATE collection_shares SET magic_metadata = $1
		 WHERE collection_id = $2 AND to_user_id = $3`,
		metadata,
		collectionID,
		shareeID,
	); err != nil {
		t.Fatal(err)
	}

	status, err := collectionRepo.UnShareContext(t.Context(), collectionID, shareeID)
	if err != nil || status != ente.CollectionUnshared {
		t.Fatalf("UnShareContext() = %q, %v", status, err)
	}
	var deletionTime int64
	if err := db.QueryRow(
		`SELECT updation_time FROM collection_shares
		 WHERE collection_id = $1 AND to_user_id = $2`,
		collectionID,
		shareeID,
	).Scan(&deletionTime); err != nil {
		t.Fatal(err)
	}

	if _, err := db.Exec(`UPDATE users SET encrypted_email = NULL, email_decryption_nonce = NULL WHERE user_id = $1`, ownerID); err != nil {
		t.Fatal(err)
	}

	changes, err := collectionRepo.GetCollectionsSharedWithUser(shareeID, deletionTime-1, ente.Photos, nil)
	if err != nil {
		t.Fatal(err)
	}
	if len(changes) != 1 {
		t.Fatalf("changes after unshare = %d, want 1", len(changes))
	}
	tombstone := changes[0]
	if !tombstone.IsDeleted || tombstone.UpdationTime != deletionTime {
		t.Fatalf("tombstone deletion state = %+v, want time %d", tombstone, deletionTime)
	}
	if tombstone.ID != collectionID || tombstone.Owner.ID != ownerID || tombstone.EncryptedKey != "share-key" || tombstone.Type != "album" {
		t.Fatalf("tombstone compatibility fields = %+v", tombstone)
	}
	if tombstone.Owner.Email != "" || tombstone.Name != "" || tombstone.EncryptedName != "" || tombstone.NameDecryptionNonce != "" || tombstone.KeyDecryptionNonce != "" || tombstone.App != "" || tombstone.SharedAt != nil || tombstone.MagicMetadata != nil || tombstone.PublicMagicMetadata != nil || tombstone.SharedMagicMetadata != nil || len(tombstone.Sharees) != 0 || len(tombstone.PublicURLs) != 0 {
		t.Fatalf("tombstone contains live collection data: %+v", tombstone)
	}

	changes, err = collectionRepo.GetCollectionsSharedWithUser(shareeID, deletionTime, ente.Photos, nil)
	if err != nil {
		t.Fatal(err)
	}
	if len(changes) != 0 {
		t.Fatalf("replayed tombstones = %d, want 0", len(changes))
	}

	if _, err := db.Exec(`UPDATE collections SET name = 'post-unshare secret', updation_time = $1 WHERE collection_id = $2`, deletionTime+1, collectionID); err != nil {
		t.Fatal(err)
	}
	changes, err = collectionRepo.GetCollectionsSharedWithUser(shareeID, deletionTime, ente.Photos, nil)
	if err != nil {
		t.Fatal(err)
	}
	if len(changes) != 0 {
		t.Fatalf("post-unshare collection changes = %d, want 0", len(changes))
	}

	controller := newBatchShareTestController(db, collectionRepo)
	_, _, err = controller.GetDiffV2(newBatchShareTestContext(shareeID), collectionID, shareeID, 0, false)
	if !errors.Is(err, sql.ErrNoRows) {
		t.Fatalf("GetDiffV2() error = %v, want sql.ErrNoRows", err)
	}
}

func TestSharingDetailsIncludeShareeMetadata(t *testing.T) {
	db, collectionRepo, ownerID, shareeID := setupCollectionShareTest(t)
	collectionID := createShareTestCollection(t, collectionRepo, ownerID)
	addShareTestShare(t, collectionRepo, collectionID, ownerID, shareeID, ente.VIEWER)

	sharedMetadata := ente.MagicMetadata{
		Version: 2,
		Count:   1,
		Data:    "sharee-metadata",
		Header:  "sharee-header",
	}
	if _, err := db.Exec(
		`UPDATE collection_shares SET magic_metadata = $1, shared_at = 5
		 WHERE collection_id = $2 AND to_user_id = $3`,
		sharedMetadata,
		collectionID,
		shareeID,
	); err != nil {
		t.Fatal(err)
	}
	collection, err := collectionRepo.Get(collectionID)
	if err != nil {
		t.Fatal(err)
	}

	shareeView, err := collectionRepo.WithSharingDetailsForUser(collection, shareeID, false)
	if err != nil {
		t.Fatal(err)
	}
	if shareeView.SharedMagicMetadata == nil || *shareeView.SharedMagicMetadata != sharedMetadata {
		t.Fatalf("sharee metadata = %+v, want %+v", shareeView.SharedMagicMetadata, sharedMetadata)
	}
	if shareeView.SharedAt == nil || *shareeView.SharedAt != 5 {
		t.Fatalf("sharee sharedAt missing or wrong, want 5")
	}

	ownerView, err := collectionRepo.WithSharingDetailsForUser(collection, ownerID, true)
	if err != nil {
		t.Fatal(err)
	}
	if ownerView.SharedMagicMetadata != nil || ownerView.SharedAt != nil {
		t.Fatalf("owner view has sharee fields: metadata = %+v", ownerView.SharedMagicMetadata)
	}
}
