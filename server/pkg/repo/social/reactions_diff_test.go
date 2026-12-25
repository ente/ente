package social

import (
	"testing"

	"github.com/ente/museum/internal/testutil"
	"github.com/stretchr/testify/require"
)

// TestReactionsGetDiffKeepsTimestampTiesTogether is the reaction-diff analogue of
// TestCommentsGetDiffKeepsTimestampTiesTogether: a client that advances `since`
// to the last row's updated_at must still receive every reaction, even when a
// group of reactions shares an updated_at across a page boundary.
func TestReactionsGetDiffKeepsTimestampTiesTogether(t *testing.T) {
	testutil.WithServerRoot(t)

	db := testutil.RequireTestDB(t)
	_, err := db.Exec(`TRUNCATE TABLE reactions, comments, anon_users RESTART IDENTITY CASCADE`)
	require.NoError(t, err)
	t.Cleanup(func() {
		_, _ = db.Exec(`TRUNCATE TABLE reactions, comments, anon_users RESTART IDENTITY CASCADE`)
	})

	const collectionID = int64(7777)

	// Distinct users react at collection level so the (actor_key, unique_key)
	// uniqueness constraint is satisfied while they tie on updated_at.
	insert := func(id string, userID, updatedAt int64) {
		t.Helper()
		_, err := db.Exec(
			`INSERT INTO reactions(id, collection_id, file_id, comment_id, user_id, anon_user_id, cipher, nonce, is_deleted, created_at, updated_at)
			 VALUES($1, $2, NULL, NULL, $3, NULL, 'cipher', 'nonce', FALSE, $4, $4)`,
			id, collectionID, userID, updatedAt,
		)
		require.NoError(t, err)
	}

	insert("r1", 1, 100)
	insert("r2", 2, 200)
	insert("r3", 3, 200)
	insert("r4", 4, 200)
	insert("r5", 5, 300)

	// A reaction in another collection must never leak into this diff.
	_, err = db.Exec(
		`INSERT INTO reactions(id, collection_id, file_id, comment_id, user_id, anon_user_id, cipher, nonce, is_deleted, created_at, updated_at)
		 VALUES('other-collection', 8888, NULL, NULL, 1, NULL, 'cipher', 'nonce', FALSE, 200, 200)`,
	)
	require.NoError(t, err)

	repo := &ReactionsRepository{DB: db}
	ctx := t.Context()

	const limit = 2
	since := int64(0)
	seen := make([]string, 0, 5)
	for i := 0; i < 20; i++ {
		batch, hasMore, err := repo.GetDiff(ctx, collectionID, since, limit, nil, nil)
		require.NoError(t, err)
		if len(batch) == 0 {
			require.False(t, hasMore, "empty page must not claim hasMore")
			break
		}
		for j, r := range batch {
			require.Equal(t, collectionID, r.CollectionID)
			if j > 0 {
				require.GreaterOrEqual(t, r.UpdatedAt, batch[j-1].UpdatedAt)
			}
			seen = append(seen, r.ID)
		}
		next := batch[len(batch)-1].UpdatedAt
		require.Greater(t, next, since, "diff must make forward progress")
		since = next
		if i == 19 {
			t.Fatal("diff did not terminate")
		}
	}

	require.ElementsMatch(t, []string{"r1", "r2", "r3", "r4", "r5"}, seen,
		"every reaction must sync exactly once across page boundaries")
}
