package public

import (
	"testing"

	"github.com/ente/museum/internal/testutil"
	"github.com/ente/museum/pkg/repo"
	socialrepo "github.com/ente/museum/pkg/repo/social"
	"github.com/stretchr/testify/require"
)

func TestParticipants(t *testing.T) {
	testutil.WithServerRoot(t)
	db := testutil.RequireTestDB(t)
	testutil.ResetTables(t, db)
	t.Cleanup(func() { testutil.ResetTables(t, db) })

	alice := testutil.InsertUser(t, db, testutil.UserFixture{Email: "alice@ente.io", CreationTime: 1})
	bob := testutil.InsertUser(t, db, testutil.UserFixture{Email: "bob@ente.io", CreationTime: 1})
	_, err := db.Exec(`INSERT INTO comments (id, collection_id, user_id, cipher, nonce)
		VALUES ('participant-alice', 1, $1, 'cipher', 'nonce'), ('participant-bob', 1, $2, 'cipher', 'nonce')`, alice, bob)
	require.NoError(t, err)
	t.Cleanup(func() {
		_, err := db.Exec(`DELETE FROM comments WHERE id IN ('participant-alice', 'participant-bob')`)
		require.NoError(t, err)
	})

	c := CommentsController{
		CommentsRepo:  &socialrepo.CommentsRepository{DB: db},
		ReactionsRepo: &socialrepo.ReactionsRepository{DB: db},
		UserRepo:      &repo.UserRepository{DB: db, SecretEncryptionKey: testutil.SecretEncryptionKey()},
	}
	want := []participant{{UserID: alice, EmailMasked: "al***@e*****o"}, {UserID: bob, EmailMasked: "bo*@e*****o"}}
	got, err := c.Participants(t.Context(), 1)
	require.NoError(t, err)
	require.Equal(t, want, got)

	_, err = db.Exec(`UPDATE users SET encrypted_email = 'invalid' WHERE user_id = $1`, bob)
	require.NoError(t, err)
	got, err = c.Participants(t.Context(), 1)
	require.NoError(t, err)
	require.Equal(t, want[:1], got)
}
