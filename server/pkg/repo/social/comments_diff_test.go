package social

import (
	"testing"

	"github.com/ente/museum/internal/testutil"
	"github.com/stretchr/testify/require"
)

// TestCommentsGetDiffKeepsTimestampTiesTogether walks the comment diff the way a
// client does: it starts from since=0 and repeatedly advances `since` to the
// updated_at of the last row it received. If a page boundary splits a group of
// comments that share the same updated_at, the rows left behind are skipped by
// the next `updated_at > since` filter and never sync. Every inserted comment
// must be returned exactly once.
func TestCommentsGetDiffKeepsTimestampTiesTogether(t *testing.T) {
	testutil.WithServerRoot(t)

	db := testutil.RequireTestDB(t)
	_, err := db.Exec(`TRUNCATE TABLE reactions, comments, anon_users RESTART IDENTITY CASCADE`)
	require.NoError(t, err)
	t.Cleanup(func() {
		_, _ = db.Exec(`TRUNCATE TABLE reactions, comments, anon_users RESTART IDENTITY CASCADE`)
	})

	const collectionID = int64(7777)

	insert := func(id string, updatedAt int64) {
		t.Helper()
		_, err := db.Exec(
			`INSERT INTO comments(id, collection_id, file_id, parent_comment_id, user_id, anon_user_id, cipher, nonce, is_deleted, created_at, updated_at)
			 VALUES($1, $2, NULL, NULL, 1, NULL, 'cipher', 'nonce', FALSE, $3, $3)`,
			id, collectionID, updatedAt,
		)
		require.NoError(t, err)
	}

	// Three comments tie on updated_at = 200, straddling a limit of 2.
	insert("c1", 100)
	insert("c2", 200)
	insert("c3", 200)
	insert("c4", 200)
	insert("c5", 300)

	// A comment in another collection must never leak into this diff.
	insert2 := func(id string, collection, updatedAt int64) {
		t.Helper()
		_, err := db.Exec(
			`INSERT INTO comments(id, collection_id, file_id, parent_comment_id, user_id, anon_user_id, cipher, nonce, is_deleted, created_at, updated_at)
			 VALUES($1, $2, NULL, NULL, 1, NULL, 'cipher', 'nonce', FALSE, $3, $3)`,
			id, collection, updatedAt,
		)
		require.NoError(t, err)
	}
	insert2("other-collection", 8888, 200)

	repo := &CommentsRepository{DB: db}
	ctx := t.Context()

	const limit = 2
	since := int64(0)
	seen := make([]string, 0, 5)
	for i := 0; i < 20; i++ {
		batch, hasMore, err := repo.GetDiff(ctx, collectionID, since, limit, nil)
		require.NoError(t, err)
		if len(batch) == 0 {
			require.False(t, hasMore, "empty page must not claim hasMore")
			break
		}
		for j, c := range batch {
			require.Equal(t, collectionID, c.CollectionID)
			if j > 0 {
				require.GreaterOrEqual(t, c.UpdatedAt, batch[j-1].UpdatedAt)
			}
			seen = append(seen, c.ID)
		}
		next := batch[len(batch)-1].UpdatedAt
		require.Greater(t, next, since, "diff must make forward progress")
		since = next
		if i == 19 {
			t.Fatal("diff did not terminate")
		}
	}

	require.ElementsMatch(t, []string{"c1", "c2", "c3", "c4", "c5"}, seen,
		"every comment must sync exactly once across page boundaries")
}
