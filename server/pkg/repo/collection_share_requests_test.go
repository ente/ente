package repo

import (
	"database/sql"
	"os"
	"testing"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/internal/testutil"
	"github.com/stretchr/testify/require"
)

func TestCollectionShareAcceptanceMigration(t *testing.T) {
	testutil.WithServerRoot(t)
	db := testutil.RequireTestDB(t)
	testutil.ResetTables(t, db)
	t.Cleanup(func() { testutil.ResetTables(t, db) })
	testutil.InsertUser(t, db, testutil.UserFixture{UserID: 1, Email: "owner@example.com", CreationTime: 1})
	testutil.InsertUser(t, db, testutil.UserFixture{UserID: 2, Email: "viewer@example.com", CreationTime: 1})
	tx, err := db.Begin()
	require.NoError(t, err)
	defer tx.Rollback()
	up, err := os.ReadFile("migrations/180_collection_share_acceptance.up.sql")
	require.NoError(t, err)
	down, err := os.ReadFile("migrations/180_collection_share_acceptance.down.sql")
	require.NoError(t, err)
	_, err = tx.Exec(string(down))
	require.NoError(t, err)
	const insert = `WITH album AS (
		INSERT INTO collections(owner_id, encrypted_key, key_decryption_nonce, name, type, attributes, updation_time, app)
		VALUES (1,'key','nonce','Album','album','{}',1,'photos') RETURNING collection_id
	) INSERT INTO collection_shares(collection_id, from_user_id, to_user_id, encrypted_key, updation_time)
		SELECT collection_id, 1, 2, 'key', 1 FROM album`
	_, err = tx.Exec(insert)
	require.NoError(t, err)
	_, err = tx.Exec(string(up))
	require.NoError(t, err)
	checkAcceptedShares := func(want int) {
		t.Helper()
		var count int
		require.NoError(t, tx.QueryRow(`SELECT count(*) FROM collection_shares
			WHERE acceptance_status='ACCEPTED' AND invited_by_user_id IS NULL AND encrypted_key='key'`).Scan(&count))
		require.Equal(t, want, count)
	}
	checkAcceptedShares(1)
	var status string
	require.NoError(t, tx.QueryRow(insert+" RETURNING acceptance_status").Scan(&status))
	require.Equal(t, "ACCEPTED", status)

	_, err = tx.Exec("INSERT INTO collection_share_auto_accept VALUES(2,1)")
	require.NoError(t, err)
	for _, inviter := range []int64{1, 2} {
		_, err = tx.Exec("SAVEPOINT preference")
		require.NoError(t, err)
		_, err = tx.Exec("INSERT INTO collection_share_auto_accept VALUES(2,$1)", inviter)
		require.Error(t, err)
		_, err = tx.Exec("ROLLBACK TO preference")
		require.NoError(t, err)
	}
	_, err = tx.Exec(string(down))
	require.NoError(t, err)
	_, err = tx.Exec(string(up))
	require.NoError(t, err)
	checkAcceptedShares(2)
}

func TestCollectionShareMembership(t *testing.T) {
	collections, db, owner := setupCollectionMembershipTest(t)
	recipient := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 2, Email: "member@example.com", CreationTime: 1})
	accepted := insertObjectTestCollection(t, db, owner)
	viewer := insertObjectTestCollection(t, db, owner)
	admin := insertObjectTestCollection(t, db, owner)
	removed := insertObjectTestCollection(t, db, owner)
	for _, album := range []int64{accepted, viewer, admin, removed} {
		insertObjectTestCollectionShare(t, db, album, owner, recipient)
	}
	_, err := db.Exec(`UPDATE collection_shares SET acceptance_status = 'PENDING',
		role_type = CASE WHEN collection_id = $1 THEN 'ADMIN' ELSE role_type END
		WHERE collection_id IN ($1, $2)`, admin, viewer)
	require.NoError(t, err)
	_, err = db.Exec(`UPDATE collection_shares SET is_deleted = TRUE WHERE collection_id = $1`, removed)
	require.NoError(t, err)

	role, err := collections.GetCollectionShareeRole(accepted, recipient)
	require.NoError(t, err)
	require.Equal(t, ente.VIEWER, *role)
	for _, album := range []int64{viewer, admin, removed} {
		_, err := collections.GetCollectionShareeRole(album, recipient)
		require.ErrorIs(t, err, sql.ErrNoRows)
	}
	ids, err := collections.GetCollectionIDsSharedWithUser(recipient)
	require.NoError(t, err)
	require.Equal(t, []int64{accepted}, ids)
	ids, err = collections.GetCollectionsSharedWithOrByUser(recipient)
	require.NoError(t, err)
	require.Equal(t, []int64{accepted}, ids)
	ids, err = collections.GetCollectionsSharedWithOrByUser(owner)
	require.NoError(t, err)
	require.ElementsMatch(t, []int64{accepted, viewer, admin}, ids)
}

func TestPhotoActivityRecipientsRequireAcceptedShares(t *testing.T) {
	collections, db, owner := setupCollectionMembershipTest(t)
	album := insertObjectTestCollection(t, db, owner)
	member := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 2, Email: "member@example.com", CreationTime: 1})
	pending := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 3, Email: "pending@example.com", CreationTime: 1})
	insertObjectTestCollectionShare(t, db, album, owner, member)
	insertObjectTestCollectionShare(t, db, album, owner, pending)
	_, err := db.Exec(`UPDATE collection_shares SET acceptance_status = 'PENDING', role_type = 'ADMIN'
		WHERE collection_id = $1 AND to_user_id = $2`, album, pending)
	require.NoError(t, err)

	recipients, err := collections.GetPhotoActivityRecipients(t.Context(), album, owner)
	require.NoError(t, err)
	require.Equal(t, []int64{member}, recipients)
	recipients, err = collections.GetPhotoActivityRecipients(t.Context(), album, member)
	require.NoError(t, err)
	require.Equal(t, []int64{owner}, recipients)
}
