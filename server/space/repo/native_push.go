package repo

import (
	"context"
	"database/sql"

	"github.com/ente/museum/ente"
	"github.com/ente/stacktrace"
	"github.com/lib/pq"
)

func (r *NativePushRepository) DeleteIfUnchanged(
	ctx context.Context,
	fcmToken string,
	updatedAt int64,
	publicKey []byte,
) error {
	_, err := r.DB.ExecContext(ctx, `
		DELETE FROM push_tokens
		WHERE fcm_token = $1
		  AND updated_at = $2
		  AND notification_public_key = $3
	`, fcmToken, updatedAt, publicKey)
	return stacktrace.Propagate(err, "")
}

func (r *NativePushRepository) ListActiveForUsers(
	ctx context.Context,
	userIDs []int64,
) ([]SpaceNativePushSubscriptionRecord, error) {
	if len(userIDs) == 0 {
		return nil, nil
	}
	rows, err := r.DB.QueryContext(ctx, `
		SELECT p.fcm_token, p.user_id, p.platform, p.notification_public_key, p.updated_at
		FROM push_tokens p
		JOIN tokens t
		  ON t.token_hash = p.session_token_hash
		 AND t.user_id = p.user_id
		 AND t.is_deleted = FALSE
		 AND t.app = $2
		JOIN users u
		  ON u.user_id = p.user_id
		 AND u.encrypted_email IS NOT NULL
		WHERE p.user_id = ANY($1)
		  AND p.notification_public_key IS NOT NULL
		ORDER BY p.fcm_token
	`, pq.Array(userIDs), string(ente.Space))
	if err != nil {
		return nil, stacktrace.Propagate(err, "")
	}
	defer rows.Close()
	return scanNativePushSubscriptions(rows)
}

func (r *NativePushRepository) ListActiveFriendSubscriptionsPage(
	ctx context.Context,
	spaceID, afterToken string,
	limit int,
) ([]SpaceNativePushSubscriptionRecord, error) {
	rows, err := r.DB.QueryContext(ctx, `
		SELECT p.fcm_token, p.user_id, p.platform, p.notification_public_key, p.updated_at
		FROM (
		    SELECT DISTINCT friend_space.owner_id AS user_id
		    FROM space_friend_shares friendship
		    JOIN spaces friend_space
		      ON friend_space.space_id = friendship.friend_space_id
		    WHERE friendship.space_id = $1
		) friend_users
		JOIN users u
		  ON u.user_id = friend_users.user_id
		 AND u.encrypted_email IS NOT NULL
		JOIN push_tokens p
		  ON p.user_id = friend_users.user_id
		 AND p.notification_public_key IS NOT NULL
		JOIN tokens t
		  ON t.token_hash = p.session_token_hash
		 AND t.user_id = p.user_id
		 AND t.is_deleted = FALSE
		 AND t.app = $4
		WHERE p.fcm_token > $2
		ORDER BY p.fcm_token
		LIMIT $3
	`, spaceID, afterToken, limit, string(ente.Space))
	if err != nil {
		return nil, stacktrace.Propagate(err, "")
	}
	defer rows.Close()
	return scanNativePushSubscriptions(rows)
}

func scanNativePushSubscriptions(rows *sql.Rows) ([]SpaceNativePushSubscriptionRecord, error) {
	var records []SpaceNativePushSubscriptionRecord
	for rows.Next() {
		var rec SpaceNativePushSubscriptionRecord
		if err := rows.Scan(
			&rec.FCMToken,
			&rec.UserID,
			&rec.Platform,
			&rec.NotificationPublicKey,
			&rec.UpdatedAt,
		); err != nil {
			return nil, stacktrace.Propagate(err, "")
		}
		records = append(records, rec)
	}
	return records, stacktrace.Propagate(rows.Err(), "")
}
