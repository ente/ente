package authenticator

import (
	"testing"

	"github.com/ente/museum/internal/testutil"
	"github.com/google/uuid"
	"github.com/stretchr/testify/require"
)

func TestGetDiffKeepsTimestampTiesTogether(t *testing.T) {
	testutil.WithServerRoot(t)

	db := testutil.RequireTestDB(t)
	testutil.ResetTables(t, db)
	t.Cleanup(func() { testutil.ResetTables(t, db) })

	userID := testutil.InsertUser(t, db, testutil.UserFixture{
		Email:        "auth-diff-ties@example.com",
		CreationTime: 1,
	})
	otherUserID := testutil.InsertUser(t, db, testutil.UserFixture{
		Email:        "auth-diff-other@example.com",
		CreationTime: 1,
	})

	for _, id := range []int64{userID, otherUserID} {
		_, err := db.Exec(
			`INSERT INTO authenticator_key(user_id, encrypted_key, header) VALUES($1, $2, $3)`,
			id, "key", "header",
		)
		require.NoError(t, err)
	}

	e1 := uuid.MustParse("00000000-0000-0000-0000-000000000001")
	e2 := uuid.MustParse("00000000-0000-0000-0000-000000000002")
	e3 := uuid.MustParse("00000000-0000-0000-0000-000000000003")
	e4 := uuid.MustParse("00000000-0000-0000-0000-000000000004")
	e5 := uuid.MustParse("00000000-0000-0000-0000-000000000005")
	other := uuid.MustParse("00000000-0000-0000-0000-000000000006")

	insert := func(id uuid.UUID, owner int64, updatedAt int64) {
		t.Helper()
		_, err := db.Exec(
			`INSERT INTO authenticator_entity(id, user_id, encrypted_data, header, is_deleted, created_at, updated_at)
			 VALUES($1, $2, $3, $4, FALSE, $5, $5)`,
			id, owner, "data", "header", updatedAt,
		)
		require.NoError(t, err)
	}

	insert(e1, userID, 100)
	insert(e2, userID, 200)
	insert(e3, userID, 200)
	insert(e4, userID, 200)
	insert(e5, userID, 300)
	insert(other, otherUserID, 200)

	repo := &Repository{DB: db}
	ctx := t.Context()

	page1, err := repo.GetDiff(ctx, userID, 0, 2)
	require.NoError(t, err)
	require.Len(t, page1, 4)
	require.Equal(t, e1, page1[0].ID)
	require.Equal(t, int64(100), page1[0].UpdatedAt)
	require.ElementsMatch(t, []uuid.UUID{e2, e3, e4}, []uuid.UUID{page1[1].ID, page1[2].ID, page1[3].ID})
	for i := 1; i < len(page1); i++ {
		require.GreaterOrEqual(t, page1[i].UpdatedAt, page1[i-1].UpdatedAt)
		require.Equal(t, int64(200), page1[i].UpdatedAt)
		require.Equal(t, userID, page1[i].UserID)
	}

	page2, err := repo.GetDiff(ctx, userID, 200, 2)
	require.NoError(t, err)
	require.Len(t, page2, 1)
	require.Equal(t, e5, page2[0].ID)
	require.Equal(t, int64(300), page2[0].UpdatedAt)

	tiedPage, err := repo.GetDiff(ctx, userID, 100, 2)
	require.NoError(t, err)
	require.Len(t, tiedPage, 3)
	require.ElementsMatch(t, []uuid.UUID{e2, e3, e4}, []uuid.UUID{tiedPage[0].ID, tiedPage[1].ID, tiedPage[2].ID})
	for _, entity := range tiedPage {
		require.Equal(t, int64(200), entity.UpdatedAt)
		require.Equal(t, userID, entity.UserID)
	}

	afterTied, err := repo.GetDiff(ctx, userID, 200, 2)
	require.NoError(t, err)
	require.Len(t, afterTied, 1)
	require.Equal(t, e5, afterTied[0].ID)
}
