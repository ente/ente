package userentity

import (
	"testing"

	model "github.com/ente/museum/ente/userentity"
	"github.com/ente/museum/internal/testutil"
	"github.com/stretchr/testify/require"
)

func TestGetDiffKeepsTimestampTiesTogether(t *testing.T) {
	testutil.WithServerRoot(t)

	db := testutil.RequireTestDB(t)
	testutil.ResetTables(t, db)
	t.Cleanup(func() { testutil.ResetTables(t, db) })

	userID := testutil.InsertUser(t, db, testutil.UserFixture{
		Email:        "userentity-diff-ties@example.com",
		CreationTime: 1,
	})
	otherUserID := testutil.InsertUser(t, db, testutil.UserFixture{
		Email:        "userentity-diff-other@example.com",
		CreationTime: 1,
	})

	insertKey := func(owner int64, entityType model.EntityType) {
		t.Helper()
		_, err := db.Exec(
			`INSERT INTO entity_key(user_id, type, encrypted_key, header) VALUES($1, $2, $3, $4)`,
			owner, entityType, "key", "header",
		)
		require.NoError(t, err)
	}
	insertKey(userID, model.CGroup)
	insertKey(userID, model.Location)
	insertKey(otherUserID, model.CGroup)

	insert := func(id string, owner int64, entityType model.EntityType, updatedAt int64) {
		t.Helper()
		_, err := db.Exec(
			`INSERT INTO entity_data(id, user_id, type, encrypted_data, header, is_deleted, created_at, updated_at)
			 VALUES($1, $2, $3, $4, $5, FALSE, $6, $6)`,
			id, owner, entityType, "data", "header", updatedAt,
		)
		require.NoError(t, err)
	}

	insert("e1", userID, model.CGroup, 100)
	insert("e2", userID, model.CGroup, 200)
	insert("e3", userID, model.CGroup, 200)
	insert("e4", userID, model.CGroup, 200)
	insert("e5", userID, model.CGroup, 300)
	insert("other-type", userID, model.Location, 200)
	insert("other-user", otherUserID, model.CGroup, 200)

	repo := &Repository{DB: db}
	ctx := t.Context()

	page1, err := repo.GetDiff(ctx, userID, model.CGroup, 0, 2)
	require.NoError(t, err)
	require.Len(t, page1, 4)
	require.Equal(t, "e1", page1[0].ID)
	require.Equal(t, int64(100), page1[0].UpdatedAt)
	require.ElementsMatch(t, []string{"e2", "e3", "e4"}, []string{page1[1].ID, page1[2].ID, page1[3].ID})
	for i := 1; i < len(page1); i++ {
		require.GreaterOrEqual(t, page1[i].UpdatedAt, page1[i-1].UpdatedAt)
		require.Equal(t, int64(200), page1[i].UpdatedAt)
		require.Equal(t, userID, page1[i].UserID)
		require.Equal(t, model.CGroup, page1[i].Type)
	}

	page2, err := repo.GetDiff(ctx, userID, model.CGroup, 200, 2)
	require.NoError(t, err)
	require.Len(t, page2, 1)
	require.Equal(t, "e5", page2[0].ID)
	require.Equal(t, int64(300), page2[0].UpdatedAt)

	tiedPage, err := repo.GetDiff(ctx, userID, model.CGroup, 100, 2)
	require.NoError(t, err)
	require.Len(t, tiedPage, 3)
	require.ElementsMatch(t, []string{"e2", "e3", "e4"}, []string{tiedPage[0].ID, tiedPage[1].ID, tiedPage[2].ID})
	for _, entity := range tiedPage {
		require.Equal(t, int64(200), entity.UpdatedAt)
		require.Equal(t, userID, entity.UserID)
		require.Equal(t, model.CGroup, entity.Type)
	}

	afterTied, err := repo.GetDiff(ctx, userID, model.CGroup, 200, 2)
	require.NoError(t, err)
	require.Len(t, afterTied, 1)
	require.Equal(t, "e5", afterTied[0].ID)
}
