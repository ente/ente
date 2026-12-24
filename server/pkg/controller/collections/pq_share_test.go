package collections

import (
	"context"
	"database/sql"
	"encoding/base64"
	"slices"
	"testing"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/internal/testutil"
	"github.com/ente/museum/pkg/repo"
	"github.com/ente/museum/pkg/utils/crypto"
	"github.com/stretchr/testify/require"
)

func TestShareStoresAndServesClassicalAndPQCopies(t *testing.T) {
	db, collectionRepo, ownerID, shareeID := setupCollectionShareTest(t)
	userRepo := &repo.UserRepository{DB: db}
	controller := newBatchShareTestController(db, collectionRepo)
	controller.UserRepo = userRepo
	collectionID := createShareTestCollection(t, collectionRepo, ownerID)
	require.NoError(t, userRepo.SetKeyAttributes(shareeID, ente.KeyAttributes{
		KEKSalt: "salt", EncryptedKey: "key", KeyDecryptionNonce: "nonce", PublicKey: "public-key",
		EncryptedSecretKey: "secret-key", SecretKeyDecryptionNonce: "secret-nonce", MemLimit: 1, OpsLimit: 1,
	}))

	classical := base64.StdEncoding.EncodeToString([]byte("first classical copy"))
	otherClassical := base64.StdEncoding.EncodeToString([]byte("second classical copy"))
	const pq = "first-pq-copy"
	const otherPQ = "second-pq-copy"
	updationTime := int64(1)
	share := func(classical, pq string, role ente.CollectionParticipantRole) {
		t.Helper()
		updationTime++
		_, err := collectionRepo.Share(collectionID, ownerID, shareeID, classical, pq, role, updationTime, ownerID, false, false)
		require.NoError(t, err)
	}
	unshare := func() {
		t.Helper()
		_, err := collectionRepo.UnShareContext(context.Background(), collectionID, shareeID)
		require.NoError(t, err)
	}
	requireStored := func(wantClassical, wantPQ string) {
		t.Helper()
		var gotClassical, gotPQ sql.NullString
		require.NoError(t, db.QueryRow(
			`SELECT encrypted_key, pq_encrypted_key FROM collection_shares WHERE collection_id = $1 AND to_user_id = $2`,
			collectionID, shareeID,
		).Scan(&gotClassical, &gotPQ))
		require.Equal(t, wantClassical, gotClassical.String)
		require.Equal(t, wantPQ, gotPQ.String)
	}
	served := func(acceptsPQ bool) (ente.Collection, error) {
		t.Helper()
		collections, err := controller.GetSharedWith(shareeID, 0, ente.Photos, nil, acceptsPQ, controller.ReaderPQPublicKey(shareeID))
		if err != nil {
			return ente.Collection{}, err
		}
		index := slices.IndexFunc(collections, func(c ente.Collection) bool { return c.ID == collectionID })
		require.NotEqual(t, -1, index)
		return collections[index], nil
	}
	requireServed := func(acceptsPQ bool, wantClassical, wantPQ string) {
		t.Helper()
		collection, err := served(acceptsPQ)
		require.NoError(t, err)
		require.Equal(t, wantClassical, collection.EncryptedKey)
		require.Equal(t, wantPQ, collection.PQEncryptedKey)
		require.Empty(t, collection.PQWrappedEncryptedKey)
	}

	share(classical, pq, ente.VIEWER)
	requireStored(classical, pq)
	requireServed(false, classical, "")
	requireServed(true, "", pq)

	share(otherClassical, otherPQ, ente.COLLABORATOR)
	requireStored(classical, pq)

	unshare()
	requireServed(false, classical, "")
	requireServed(true, "", "")
	share(otherClassical, otherPQ, ente.VIEWER)
	requireStored(classical, pq)

	collectionID = createShareTestCollection(t, collectionRepo, ownerID)
	share(otherClassical, "", ente.VIEWER)
	requireStored(otherClassical, "")
	requireServed(false, otherClassical, "")
	requireServed(true, otherClassical, "")

	key, publicKey := testutil.PQKeyPair(t)
	_, err := userRepo.SetPQKeyAttributesIfAbsent(shareeID, ente.PQKeyAttributes{
		PublicKey: publicKey, EncryptedSecretKey: "pq-secret-key", SecretKeyDecryptionNonce: "pq-secret-nonce",
	})
	require.NoError(t, err)
	requireServed(false, otherClassical, "")
	collection, err := served(true)
	require.NoError(t, err)
	require.Empty(t, collection.EncryptedKey)
	require.Empty(t, collection.PQEncryptedKey)
	opened, err := testutil.OpenPQ(key, collection.PQWrappedEncryptedKey, crypto.PQInfoCollectionKeyWrapped, crypto.PQAAD(collectionID))
	require.NoError(t, err)
	require.Equal(t, "second classical copy", string(opened))

	collectionID = createShareTestCollection(t, collectionRepo, ownerID)
	share("", otherPQ, ente.VIEWER)
	requireStored("", otherPQ)
	requireServed(true, "", otherPQ)
	_, err = served(false)
	require.ErrorIs(t, err, ente.ErrClientUpdateRequired)

	unshare()
	collection, err = served(false)
	require.NoError(t, err)
	require.True(t, collection.IsDeleted)
	require.Empty(t, collection.PQEncryptedKey)
}
