package repo

import (
	"context"

	"github.com/ente/museum/ente"
)

func (r *CollectionRepository) PhotobookShareTime(ctx context.Context, collectionID, userID int64) (int64, error) {
	var sharedAt int64
	err := r.DB.QueryRowContext(ctx, `SELECT COALESCE(s.shared_at, 0)
		FROM collections c
		LEFT JOIN collection_shares s ON s.collection_id = c.collection_id
			AND s.to_user_id = $2 AND NOT s.is_deleted AND s.acceptance_status = 'ACCEPTED'
		WHERE c.collection_id = $1 AND c.app = $3 AND NOT c.is_deleted
			AND (c.owner_id = $2 OR s.to_user_id IS NOT NULL)`,
		collectionID, userID, ente.Photos).Scan(&sharedAt)
	return sharedAt, err
}
