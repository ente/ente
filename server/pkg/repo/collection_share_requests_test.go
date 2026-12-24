package repo

import (
	"database/sql"
	"math"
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
			WHERE acceptance_status='ACCEPTED' AND inviter_user_id IS NULL AND encrypted_key='key'`).Scan(&count))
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

	_, err = tx.Exec("UPDATE collection_shares SET acceptance_status = 'PENDING', role_type = 'ADMIN'")
	require.NoError(t, err)
	_, err = tx.Exec("SAVEPOINT pending")
	require.NoError(t, err)
	_, err = tx.Exec(string(down))
	require.ErrorContains(t, err, "Cannot roll back while pending album invitations exist")
	_, err = tx.Exec("ROLLBACK TO pending")
	require.NoError(t, err)
	_, err = tx.Exec("UPDATE collection_shares SET is_deleted = TRUE")
	require.NoError(t, err)
	_, err = tx.Exec(string(down))
	require.NoError(t, err)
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

func TestGetPendingCollectionShares(t *testing.T) {
	collections, db, owner := setupCollectionMembershipTest(t)
	collections.SecretEncryptionKey = testutil.SecretEncryptionKey()
	recipient := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 2, Email: "recipient@example.com", CreationTime: 1})
	markInternalRecipient(t, db, recipient)
	admin := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 3, Email: "admin@example.com", CreationTime: 1})
	deleted := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 4, Email: "deleted@example.com", CreationTime: 1})
	invite := func(ownerID, inviterID, recipientID int64) int64 {
		t.Helper()
		album := insertObjectTestCollection(t, db, ownerID)
		_, err := db.Exec(`INSERT INTO collection_shares(collection_id, from_user_id, to_user_id, inviter_user_id,
			acceptance_status, encrypted_key, role_type, shared_at, updation_time)
			VALUES ($1, $2, $3, $4, 'PENDING', 'share-key', 'VIEWER', 2, 3)`, album, ownerID, recipientID, inviterID)
		require.NoError(t, err)
		return album
	}

	direct := invite(owner, owner, recipient)
	byAdmin := invite(owner, admin, recipient)
	_, err := db.Exec(`UPDATE collections SET encrypted_name = 'old-name', name_decryption_nonce = 'old-nonce'
		WHERE collection_id = $1`, direct)
	require.NoError(t, err)
	_, err = db.Exec(`UPDATE collections SET name = NULL, encrypted_name = 'encrypted-name',
		name_decryption_nonce = 'nonce', updation_time = 4 WHERE collection_id = $1`, byAdmin)
	require.NoError(t, err)
	_, err = db.Exec(`UPDATE collection_shares SET encrypted_key = NULL, pq_encrypted_key = 'pq-key',
		role_type = 'COLLABORATOR' WHERE collection_id = $1`, byAdmin)
	require.NoError(t, err)

	invite(owner, owner, admin)
	invite(deleted, owner, recipient)
	invite(owner, deleted, recipient)
	require.NoError(t, (&UserRepository{DB: db}).Delete(deleted))
	_, err = db.Exec(`UPDATE collection_shares SET acceptance_status = 'ACCEPTED' WHERE collection_id = $1`, invite(owner, owner, recipient))
	require.NoError(t, err)
	_, err = db.Exec(`UPDATE collections SET is_deleted = TRUE WHERE collection_id = $1`, invite(owner, owner, recipient))
	require.NoError(t, err)
	_, err = db.Exec(`UPDATE collections SET app = 'locker' WHERE collection_id = $1`, invite(owner, owner, recipient))
	require.NoError(t, err)

	shares, err := collections.GetPendingCollectionShares(t.Context(), recipient)
	require.NoError(t, err)
	albumOwner := ente.BasicUser{ID: owner, Email: "collection-membership-owner@ente.com"}
	sharedAt := int64(2)
	require.ElementsMatch(t, []ente.PendingCollectionShare{
		{
			ID: direct, Type: "album", Owner: albumOwner, Name: "Test collection",
			EncryptedKey: "share-key", SharedAt: &sharedAt, UpdationTime: 3,
			InvitedBy: albumOwner, Role: ente.VIEWER,
		},
		{
			ID: byAdmin, Type: "album", Owner: albumOwner, EncryptedName: "encrypted-name",
			NameDecryptionNonce: "nonce", PQEncryptedKey: "pq-key", SharedAt: &sharedAt, UpdationTime: 4,
			InvitedBy: ente.BasicUser{ID: admin, Email: "admin@example.com"}, Role: ente.COLLABORATOR,
		},
	}, shares)

	require.NoError(t, collections.UnShare(direct, recipient))
	collections.QueueRepo = &QueueRepository{DB: db}
	require.NoError(t, collections.ScheduleDelete(byAdmin))
	t.Cleanup(func() {
		_, err := db.Exec(`DELETE FROM queue WHERE queue_name = $1 AND item = $2`, TrashCollectionQueueV3, byAdmin)
		require.NoError(t, err)
	})

	shares, err = collections.GetPendingCollectionShares(t.Context(), recipient)
	require.NoError(t, err)
	require.Equal(t, []ente.PendingCollectionShare{}, shares)

	var withdrawn int
	err = db.QueryRow(`SELECT count(*) FROM collection_shares
		WHERE collection_id IN ($1, $2) AND to_user_id = $3
		AND is_deleted AND acceptance_status = 'PENDING'`, direct, byAdmin, recipient).Scan(&withdrawn)
	require.NoError(t, err)
	require.Equal(t, 2, withdrawn)
}

func TestRespondToCollectionShareRequest(t *testing.T) {
	collections, db, owner := setupCollectionMembershipTest(t)
	recipient := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 2, Email: "recipient@example.com", CreationTime: 1})
	markInternalRecipient(t, db, recipient)
	admin := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 3, Email: "admin@example.com", CreationTime: 1})
	other := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 4, Email: "other@example.com", CreationTime: 1})
	invite := func(inviterID, recipientID int64) int64 {
		t.Helper()
		album := insertObjectTestCollection(t, db, owner)
		_, err := db.Exec(`INSERT INTO collection_shares(collection_id, from_user_id, to_user_id, inviter_user_id,
			acceptance_status, encrypted_key, role_type, shared_at, updation_time)
			VALUES ($1, $2, $3, $4, 'PENDING', 'share-key', 'VIEWER', 2, 3)`, album, owner, recipientID, inviterID)
		require.NoError(t, err)
		return album
	}
	type state struct {
		status                         string
		deleted                        bool
		sharedAt, shareTime, albumTime int64
	}
	read := func(album int64) state {
		t.Helper()
		var s state
		require.NoError(t, db.QueryRow(`SELECT cs.acceptance_status, cs.is_deleted, cs.shared_at, cs.updation_time, c.updation_time
			FROM collection_shares cs JOIN collections c USING (collection_id) WHERE cs.collection_id = $1`, album).
			Scan(&s.status, &s.deleted, &s.sharedAt, &s.shareTime, &s.albumTime))
		return s
	}

	first, second, third := invite(admin, recipient), invite(admin, recipient), invite(admin, recipient)
	otherInviter, otherRecipient := invite(owner, recipient), invite(admin, other)
	withdrawn, deleted, locker := invite(admin, recipient), invite(admin, recipient), invite(admin, recipient)
	require.NoError(t, collections.UnShare(withdrawn, recipient))
	_, err := db.Exec(`UPDATE collections SET is_deleted = TRUE WHERE collection_id = $1`, deleted)
	require.NoError(t, err)
	_, err = db.Exec(`UPDATE collections SET app = 'locker' WHERE collection_id = $1`, locker)
	require.NoError(t, err)
	before := read(withdrawn)
	ids := []int64{second, first, otherInviter, otherRecipient, withdrawn, deleted, locker}
	require.NoError(t, collections.RespondToCollectionShareRequest(t.Context(), recipient, admin, ids, true, true))
	var savedInviter int64
	require.NoError(t, db.QueryRow(`SELECT inviter_user_id FROM collection_share_auto_accept
		WHERE recipient_user_id = $1`, recipient).Scan(&savedInviter))
	require.Equal(t, admin, savedInviter)
	accepted := read(first)
	require.Greater(t, accepted.sharedAt, int64(3))
	require.Equal(t, state{"ACCEPTED", false, accepted.sharedAt, accepted.sharedAt, accepted.sharedAt}, accepted)
	require.Equal(t, accepted, read(second))
	require.Equal(t, before, read(withdrawn))
	for _, id := range []int64{third, otherInviter, otherRecipient, deleted, locker} {
		require.Equal(t, state{"PENDING", false, 2, 3, 1}, read(id))
	}

	require.NoError(t, collections.RespondToCollectionShareRequest(t.Context(), recipient, admin, ids, true, true))
	require.Equal(t, accepted, read(second))
	require.NoError(t, collections.RespondToCollectionShareRequest(t.Context(), recipient, admin, []int64{first, third}, false, false))
	require.Equal(t, accepted, read(first))
	declined := read(third)
	require.Greater(t, declined.shareTime, int64(3))
	require.Equal(t, state{"DECLINED", true, 2, declined.shareTime, declined.shareTime}, declined)
	require.NoError(t, collections.RespondToCollectionShareRequest(t.Context(), recipient, admin, []int64{third}, true, true))
	require.Equal(t, declined, read(third))
	active, err := collections.GetCollectionIDsSharedWithUser(recipient)
	require.NoError(t, err)
	require.ElementsMatch(t, []int64{first, second}, active)
}

func TestAutoAcceptRequiresMatchingActiveShare(t *testing.T) {
	collections, db, owner := setupCollectionMembershipTest(t)
	recipient := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 2, Email: "recipient@example.com", CreationTime: 1})
	markInternalRecipient(t, db, recipient)
	other := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 3, Email: "other@example.com", CreationTime: 1})
	accepted := func(inviter, user int64) int64 {
		t.Helper()
		id := insertObjectTestCollection(t, db, owner)
		insertObjectTestCollectionShare(t, db, id, owner, user)
		_, err := db.Exec(`UPDATE collection_shares SET inviter_user_id = $1 WHERE collection_id = $2`, inviter, id)
		require.NoError(t, err)
		return id
	}
	pending := accepted(owner, recipient)
	_, err := db.Exec(`UPDATE collection_shares SET acceptance_status = 'PENDING' WHERE collection_id = $1`, pending)
	require.NoError(t, err)
	deleted, locker, withdrawn := accepted(owner, recipient), accepted(owner, recipient), accepted(owner, recipient)
	_, err = db.Exec(`UPDATE collections SET is_deleted = TRUE WHERE collection_id = $1`, deleted)
	require.NoError(t, err)
	_, err = db.Exec(`UPDATE collections SET app = 'locker' WHERE collection_id = $1`, locker)
	require.NoError(t, err)
	require.NoError(t, collections.UnShare(withdrawn, recipient))

	ids := []int64{deleted, locker, withdrawn, accepted(other, recipient), accepted(owner, other)}
	require.NoError(t, collections.RespondToCollectionShareRequest(t.Context(), recipient, owner, ids, true, true))
	require.NoError(t, collections.RespondToCollectionShareRequest(t.Context(), recipient, owner, []int64{pending}, false, true))
	require.NoError(t, collections.RespondToCollectionShareRequest(t.Context(), recipient, owner, []int64{pending}, true, true))
	var saved bool
	require.NoError(t, db.QueryRow(`SELECT EXISTS (SELECT 1 FROM collection_share_auto_accept)`).Scan(&saved))
	require.False(t, saved)
}

func TestRespondToCollectionShareRequestRollsBackBatch(t *testing.T) {
	collections, db, owner := setupCollectionMembershipTest(t)
	recipient := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 2, Email: "recipient@example.com", CreationTime: 1})
	markInternalRecipient(t, db, recipient)
	ids := []int64{insertObjectTestCollection(t, db, owner), insertObjectTestCollection(t, db, owner)}
	for _, id := range ids {
		insertObjectTestCollectionShare(t, db, id, owner, recipient)
	}
	_, err := db.Exec(`UPDATE collection_shares SET acceptance_status = 'PENDING', inviter_user_id = $1 WHERE to_user_id = $2`, owner, recipient)
	require.NoError(t, err)
	_, err = db.Exec(`UPDATE collections SET updation_time = $1 WHERE collection_id = $2`, int64(math.MaxInt64), ids[1])
	require.NoError(t, err)

	require.Error(t, collections.RespondToCollectionShareRequest(t.Context(), recipient, owner, ids, true, true))
	var saved bool
	require.NoError(t, db.QueryRow(`SELECT EXISTS (SELECT 1 FROM collection_share_auto_accept)`).Scan(&saved))
	require.False(t, saved)
	var pending int
	require.NoError(t, db.QueryRow(`SELECT COUNT(*) FROM collection_shares
		WHERE to_user_id = $1 AND acceptance_status = 'PENDING' AND updation_time = 1`, recipient).Scan(&pending))
	require.Equal(t, 2, pending)
	assertCollectionMembershipTestUpdationTime(t, db, ids[0], 1)
}

func TestFamilyShareTrustEndsOnDeparture(t *testing.T) {
	collections, db, admin := setupCollectionMembershipTest(t)
	collections.SecretEncryptionKey = testutil.SecretEncryptionKey()
	member := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 2, Email: "member@example.com", CreationTime: 1})
	markInternalRecipient(t, db, admin)
	markInternalRecipient(t, db, member)
	share := func(inviter, recipient int64, wantAccepted bool) int64 {
		t.Helper()
		album := insertObjectTestCollection(t, db, inviter)
		accepted, err := collections.Share(album, inviter, recipient, "share-key", "", ente.VIEWER, 2, inviter, true, false)
		require.NoError(t, err)
		require.Equal(t, wantAccepted, accepted)
		return album
	}

	ctx := t.Context()
	families := &FamilyRepository{DB: db}
	require.NoError(t, families.CreateFamily(ctx, admin))
	earlier := share(member, admin, false)
	token, err := families.AddMemberInvite(ctx, admin, member, "join", nil)
	require.NoError(t, err)
	require.NoError(t, families.AcceptInvite(ctx, admin, member, token))
	var saved bool
	require.NoError(t, db.QueryRow(`SELECT EXISTS (SELECT 1 FROM collection_share_auto_accept)`).Scan(&saved))
	require.False(t, saved)

	pending, err := collections.GetPendingCollectionShares(ctx, admin)
	require.NoError(t, err)
	require.Len(t, pending, 1)
	require.Equal(t, earlier, pending[0].ID)
	during := share(admin, member, true)
	require.NoError(t, collections.RespondToCollectionShareRequest(ctx, admin, member, []int64{earlier}, true, true))

	require.NoError(t, families.RemoveMember(ctx, admin, member, ente.LEFT))
	require.NoError(t, collections.UnShare(during, member))
	require.NoError(t, collections.UnShare(earlier, admin))
	share(admin, member, false)
	share(member, admin, true)
}

func TestDeleteUserWithdrawsPendingInvitationsAndClearsPreferences(t *testing.T) {
	collections, db, owner := setupCollectionMembershipTest(t)
	collections.SecretEncryptionKey = testutil.SecretEncryptionKey()
	admin := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 2, Email: "admin@example.com", CreationTime: 1})
	recipient := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 3, Email: "recipient@example.com", CreationTime: 1})
	markInternalRecipient(t, db, recipient)
	pending := insertObjectTestCollection(t, db, owner)
	accepted := insertObjectTestCollection(t, db, owner)
	direct := insertObjectTestCollection(t, db, owner)
	_, err := db.Exec(`INSERT INTO collection_shares(collection_id, from_user_id, to_user_id, inviter_user_id,
		acceptance_status, encrypted_key, role_type, shared_at, updation_time) VALUES
		($1, $4, $5, $6, 'PENDING', 'key', 'VIEWER', 1, 1),
		($2, $4, $5, $6, 'ACCEPTED', 'key', 'VIEWER', 1, 1),
		($3, $4, $5, $4, 'PENDING', 'key', 'VIEWER', 1, 1)`, pending, accepted, direct, owner, recipient, admin)
	require.NoError(t, err)
	_, err = db.Exec(`INSERT INTO collection_share_auto_accept VALUES ($1, $2), ($2, $1), ($2, $3)`, admin, owner, recipient)
	require.NoError(t, err)

	ctx := t.Context()
	for _, userID := range []int64{owner, recipient} {
		shares, err := collections.GetAllSharedCollections(ctx, userID)
		require.NoError(t, err)
		require.Contains(t, shares, SharedCollection{CollectionID: pending, FromUserID: owner, ToUserID: recipient})
	}

	tx, err := db.BeginTx(ctx, nil)
	require.NoError(t, err)
	defer tx.Rollback()
	_, _, err = (&UserRepository{DB: db}).DeleteTx(ctx, tx, admin)
	require.NoError(t, err)
	require.NoError(t, tx.Commit())

	var deleted bool
	var shareTime, albumTime int64
	require.NoError(t, db.QueryRow(`SELECT cs.is_deleted, cs.updation_time, c.updation_time
		FROM collection_shares cs JOIN collections c USING (collection_id)
		WHERE collection_id = $1 AND cs.acceptance_status = 'PENDING'`, pending).Scan(&deleted, &shareTime, &albumTime))
	require.True(t, deleted)
	require.Greater(t, shareTime, int64(1))
	require.Equal(t, shareTime, albumTime)
	requests, err := collections.GetPendingCollectionShares(ctx, recipient)
	require.NoError(t, err)
	require.Len(t, requests, 1)
	require.Equal(t, direct, requests[0].ID)
	role, err := collections.GetCollectionShareeRole(accepted, recipient)
	require.NoError(t, err)
	require.Equal(t, ente.VIEWER, *role)

	var remaining, unrelated int
	require.NoError(t, db.QueryRow(`SELECT count(*), count(*) FILTER (WHERE recipient_user_id = $1 AND inviter_user_id = $2)
		FROM collection_share_auto_accept`, owner, recipient).Scan(&remaining, &unrelated))
	require.Equal(t, 1, remaining)
	require.Equal(t, 1, unrelated)
}

func TestGetRecipientsRequiringAcceptance(t *testing.T) {
	_, db, inviter := setupCollectionMembershipTest(t)
	family := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 2, Email: "family@example.com", CreationTime: 1, FamilyAdminID: &inviter})
	recipient := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 3, Email: "recipient@example.com", CreationTime: 1})
	external := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 4, Email: "external@example.com", CreationTime: 1})
	ctx := t.Context()
	tx, err := db.BeginTx(ctx, nil)
	require.NoError(t, err)
	defer tx.Rollback()
	pending, err := getRecipientsRequiringAcceptance(ctx, tx, inviter, []int64{recipient})
	require.NoError(t, err)
	require.Empty(t, pending)

	_, err = tx.Exec(`UPDATE users SET family_admin_id = $1 WHERE user_id = $1`, inviter)
	require.NoError(t, err)
	_, err = tx.Exec(`INSERT INTO remote_store(user_id, key_name, key_value) VALUES
		($1, 'internalUser', 'true'), ($2, 'internalUser', 'true'), ($3, 'internalUser', 'false')`, family, recipient, external)
	require.NoError(t, err)
	_, err = tx.Exec(`INSERT INTO collection_share_auto_accept VALUES ($1, $2)`, inviter, recipient)
	require.NoError(t, err)
	pending, err = getRecipientsRequiringAcceptance(ctx, tx, inviter, []int64{family, recipient, external})
	require.NoError(t, err)
	require.Equal(t, []int64{recipient}, pending)

	_, err = tx.Exec(`INSERT INTO collection_share_auto_accept VALUES ($1, $2)`, recipient, inviter)
	require.NoError(t, err)
	pending, err = getRecipientsRequiringAcceptance(ctx, tx, inviter, []int64{recipient})
	require.NoError(t, err)
	require.Empty(t, pending)

	require.NoError(t, tx.Rollback())
	_, err = getRecipientsRequiringAcceptance(ctx, tx, inviter, []int64{recipient})
	require.ErrorIs(t, err, sql.ErrTxDone)
}

func TestPhotoShareTrustRequiresPreMigrationShare(t *testing.T) {
	_, db, owner := setupCollectionMembershipTest(t)
	admin := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 2, Email: "admin@example.com", CreationTime: 1})
	recipient := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 3, Email: "recipient@example.com", CreationTime: 1})
	album := insertObjectTestCollection(t, db, owner)
	insertObjectTestCollectionShare(t, db, album, owner, admin)
	insertObjectTestCollectionShare(t, db, album, owner, recipient)
	tx, err := db.BeginTx(t.Context(), nil)
	require.NoError(t, err)
	defer tx.Rollback()
	_, err = tx.Exec(`INSERT INTO remote_store(user_id, key_name, key_value) VALUES
		($1, 'internalUser', 'true'), ($2, 'internalUser', 'true')`, owner, recipient)
	require.NoError(t, err)
	check := func(from, to int64, needsApproval bool) {
		t.Helper()
		pending, err := getRecipientsRequiringAcceptance(t.Context(), tx, from, []int64{to})
		require.NoError(t, err)
		require.Equal(t, needsApproval, len(pending) > 0)
	}
	check(owner, recipient, false)
	check(recipient, owner, true)
	check(admin, recipient, true)

	_, err = tx.Exec(`UPDATE collection_shares SET inviter_user_id = $1 WHERE to_user_id = $2`, admin, recipient)
	require.NoError(t, err)
	check(admin, recipient, true)
	check(owner, recipient, true)

	_, err = tx.Exec(`UPDATE collection_shares SET inviter_user_id = NULL, acceptance_status = 'PENDING' WHERE to_user_id = $1`, recipient)
	require.NoError(t, err)
	check(owner, recipient, true)
	_, err = tx.Exec(`UPDATE collection_shares SET acceptance_status = 'ACCEPTED', is_deleted = TRUE WHERE to_user_id = $1`, recipient)
	require.NoError(t, err)
	check(owner, recipient, true)
	_, err = tx.Exec(`UPDATE collection_shares SET is_deleted = FALSE WHERE to_user_id = $1`, recipient)
	require.NoError(t, err)
	_, err = tx.Exec(`UPDATE collections SET is_deleted = TRUE WHERE collection_id = $1`, album)
	require.NoError(t, err)
	check(owner, recipient, true)
	_, err = tx.Exec(`UPDATE collections SET is_deleted = FALSE, app = 'locker' WHERE collection_id = $1`, album)
	require.NoError(t, err)
	check(owner, recipient, true)
}

func TestPhotoShareAutoAcceptFuture(t *testing.T) {
	collections, db, owner := setupCollectionMembershipTest(t)
	recipient := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 2, Email: "recipient@example.com", CreationTime: 1})
	markInternalRecipient(t, db, recipient)
	share := func(wantAccepted bool) int64 {
		t.Helper()
		album := insertObjectTestCollection(t, db, owner)
		accepted, err := collections.Share(album, owner, recipient, "share-key", "", ente.VIEWER, 2, owner, true, false)
		require.NoError(t, err)
		require.Equal(t, wantAccepted, accepted)
		return album
	}

	first := share(false)
	require.NoError(t, collections.RespondToCollectionShareRequest(t.Context(), recipient, owner, []int64{first}, true, false))
	active, err := collections.GetCollectionIDsSharedWithUser(recipient)
	require.NoError(t, err)
	require.Equal(t, []int64{first}, active)

	second := share(false)
	require.NoError(t, collections.RespondToCollectionShareRequest(t.Context(), recipient, owner, []int64{second}, true, true))
	share(true)
}

func markInternalRecipient(t *testing.T, db *sql.DB, userID int64) {
	t.Helper()
	_, err := db.Exec(`INSERT INTO remote_store(user_id, key_name, key_value) VALUES ($1, 'internalUser', 'true')`, userID)
	require.NoError(t, err)
}
