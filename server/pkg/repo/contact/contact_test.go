package contact

import (
	"testing"

	"github.com/ente/museum/internal/testutil"
	"github.com/stretchr/testify/require"
)

func TestGetDiffKeepsTimestampTiesTogether(t *testing.T) {
	testutil.WithServerRoot(t)

	db := testutil.RequireTestDB(t)
	testutil.ResetTables(t, db)
	t.Cleanup(func() { testutil.ResetTables(t, db) })

	userID := testutil.InsertUser(t, db, testutil.UserFixture{
		Email:        "contact-diff-ties@example.com",
		CreationTime: 1,
	})
	otherUserID := testutil.InsertUser(t, db, testutil.UserFixture{
		Email:        "contact-diff-other@example.com",
		CreationTime: 1,
	})
	c1 := testutil.InsertUser(t, db, testutil.UserFixture{Email: "c1@example.com", CreationTime: 1})
	c2 := testutil.InsertUser(t, db, testutil.UserFixture{Email: "c2@example.com", CreationTime: 1})
	c3 := testutil.InsertUser(t, db, testutil.UserFixture{Email: "c3@example.com", CreationTime: 1})
	c4 := testutil.InsertUser(t, db, testutil.UserFixture{Email: "c4@example.com", CreationTime: 1})
	c5 := testutil.InsertUser(t, db, testutil.UserFixture{Email: "c5@example.com", CreationTime: 1})

	insert := func(id string, owner int64, contactUserID int64, updatedAt int64) {
		t.Helper()
		_, err := db.ExecContext(t.Context(), `
			INSERT INTO contact_entity(id, user_id, contact_user_id, encrypted_key, encrypted_data, is_deleted, created_at, updated_at)
			VALUES($1, $2, $3, $4, $5, FALSE, $6, $6)`,
			id, owner, contactUserID, []byte("k"), []byte("d"), updatedAt,
		)
		require.NoError(t, err)
	}

	insert("ct_1", userID, c1, 100)
	insert("ct_2", userID, c2, 200)
	insert("ct_3", userID, c3, 200)
	insert("ct_4", userID, c4, 200)
	insert("ct_5", userID, c5, 300)
	insert("ct_other", otherUserID, c1, 200)

	repo := &Repository{DB: db, SecretEncryptionKey: testutil.SecretEncryptionKey()}
	ctx := t.Context()

	page1, err := repo.GetDiff(ctx, userID, 0, 2)
	require.NoError(t, err)
	require.Len(t, page1, 4)
	require.Equal(t, "ct_1", page1[0].ID)
	require.Equal(t, int64(100), page1[0].UpdatedAt)
	require.ElementsMatch(t, []string{"ct_2", "ct_3", "ct_4"}, []string{page1[1].ID, page1[2].ID, page1[3].ID})
	for i := 1; i < len(page1); i++ {
		require.GreaterOrEqual(t, page1[i].UpdatedAt, page1[i-1].UpdatedAt)
		require.Equal(t, int64(200), page1[i].UpdatedAt)
		require.Equal(t, userID, page1[i].UserID)
	}

	page2, err := repo.GetDiff(ctx, userID, 200, 2)
	require.NoError(t, err)
	require.Len(t, page2, 1)
	require.Equal(t, "ct_5", page2[0].ID)
	require.Equal(t, int64(300), page2[0].UpdatedAt)

	tiedPage, err := repo.GetDiff(ctx, userID, 100, 2)
	require.NoError(t, err)
	require.Len(t, tiedPage, 3)
	require.ElementsMatch(t, []string{"ct_2", "ct_3", "ct_4"}, []string{tiedPage[0].ID, tiedPage[1].ID, tiedPage[2].ID})
	for _, entity := range tiedPage {
		require.Equal(t, int64(200), entity.UpdatedAt)
		require.Equal(t, userID, entity.UserID)
	}

	afterTied, err := repo.GetDiff(ctx, userID, 200, 2)
	require.NoError(t, err)
	require.Len(t, afterTied, 1)
	require.Equal(t, "ct_5", afterTied[0].ID)
}
