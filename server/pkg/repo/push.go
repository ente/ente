package repo

import (
	"context"
	"database/sql"
	"errors"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/pkg/utils/rollout"
	"github.com/ente/museum/pkg/utils/time"
	"github.com/ente/stacktrace"
	"github.com/lib/pq"
)

type PushTokenRepository struct {
	DB *sql.DB
}

const (
	androidPushRolloutPercentage = 100
	androidPushRollout           = "android-album-share-v1"
)

func (repo *PushTokenRepository) AddToken(userID int64, sessionTokenHash []byte, token ente.PushTokenRequest) error {
	var publicKey any
	if token.NotificationKey != nil {
		publicKey = token.NotificationKey
	}
	tx, err := repo.DB.Begin()
	if err != nil {
		return stacktrace.Propagate(err, "")
	}
	defer tx.Rollback()

	var app ente.App
	err = tx.QueryRow(`SELECT app FROM tokens WHERE user_id = $1 AND token_hash = $2 AND is_deleted = false FOR NO KEY UPDATE`,
		userID, sessionTokenHash).Scan(&app)
	if errors.Is(err, sql.ErrNoRows) {
		return ente.ErrAuthenticationRequired
	}
	if err != nil {
		return stacktrace.Propagate(err, "")
	}
	if app == ente.Space {
		if _, err := tx.Exec(`DELETE FROM push_tokens WHERE session_token_hash = $1 AND fcm_token <> $2`,
			sessionTokenHash, token.FCMToken); err != nil {
			return stacktrace.Propagate(err, "")
		}
	}
	if _, err := tx.Exec(`INSERT INTO push_tokens(user_id, fcm_token, apns_token, session_token_hash, platform, notification_public_key)
			VALUES ($1, $2, $3, $4, $5, $6)
			ON CONFLICT (fcm_token) DO UPDATE
			SET user_id = EXCLUDED.user_id, apns_token = EXCLUDED.apns_token, session_token_hash = EXCLUDED.session_token_hash,
				platform = EXCLUDED.platform, notification_public_key = EXCLUDED.notification_public_key`,
		userID, token.FCMToken, token.APNSToken, sessionTokenHash, token.Platform, publicKey); err != nil {
		return stacktrace.Propagate(err, "")
	}
	return stacktrace.Propagate(tx.Commit(), "")
}

func (repo *PushTokenRepository) GetTokensToBeNotified(lastNotificationTime int64, limit int) ([]ente.PushToken, error) {
	rows, err := repo.DB.Query(`SELECT p.user_id, p.fcm_token, p.created_at, p.last_notified_at FROM push_tokens p
		WHERE p.last_notified_at < $1 AND p.platform = 'ios'
		AND (p.session_token_hash IS NULL OR EXISTS (
			SELECT 1 FROM tokens t WHERE t.token_hash = p.session_token_hash
			AND t.user_id = p.user_id AND t.is_deleted = false AND t.app = $3
		)) LIMIT $2`, lastNotificationTime, limit, string(ente.Photos))
	if err != nil {
		return nil, stacktrace.Propagate(err, "")
	}
	defer rows.Close()
	tokens := make([]ente.PushToken, 0)
	for rows.Next() {
		var token ente.PushToken
		err = rows.Scan(&token.UserID, &token.FCMToken, &token.CreatedAt, &token.LastNotifiedAt)
		if err != nil {
			return tokens, stacktrace.Propagate(err, "")
		}
		tokens = append(tokens, token)
	}
	return tokens, nil
}

func (repo *PushTokenRepository) GetTokensForEncryptedPush(ctx context.Context, userIDs []int64) ([]ente.PushToken, error) {
	rows, err := repo.DB.QueryContext(ctx, `SELECT p.user_id, p.fcm_token, p.notification_public_key, r.user_id IS NOT NULL FROM push_tokens p
		JOIN tokens t ON t.token_hash = p.session_token_hash AND t.user_id = p.user_id AND t.is_deleted = false AND t.app = $3
		LEFT JOIN remote_store r ON r.user_id = p.user_id AND r.key_name = $2 AND r.key_value = 'true'
		WHERE p.user_id = ANY($1) AND (p.platform = 'android' OR (p.platform = 'ios' AND r.user_id IS NOT NULL))`,
		pq.Array(userIDs), string(ente.IsInternalUser), string(ente.Photos))
	if err != nil {
		return nil, stacktrace.Propagate(err, "")
	}
	defer rows.Close()
	var tokens []ente.PushToken
	for rows.Next() {
		var token ente.PushToken
		var internalUser bool
		if err := rows.Scan(&token.UserID, &token.FCMToken, &token.NotificationPublicKey, &internalUser); err != nil {
			return nil, stacktrace.Propagate(err, "")
		}
		if internalUser || rollout.IsInPercentageRollout(token.UserID, androidPushRollout, androidPushRolloutPercentage) {
			tokens = append(tokens, token)
		}
	}
	return tokens, stacktrace.Propagate(rows.Err(), "")
}

func (repo *PushTokenRepository) SetLastNotificationTimeToNow(pushTokens []ente.PushToken) error {
	fcmTokens := make([]string, 0)
	for _, pushToken := range pushTokens {
		fcmTokens = append(fcmTokens, pushToken.FCMToken)
	}
	_, err := repo.DB.Exec(`UPDATE push_tokens SET last_notified_at = $1 WHERE fcm_token = ANY($2)`, time.Microseconds(), pq.Array(fcmTokens))
	return stacktrace.Propagate(err, "Could not set last notification time")
}

func (repo *PushTokenRepository) RemoveTokensOlderThan(creationTime int64) error {
	_, err := repo.DB.Exec(`DELETE FROM push_tokens WHERE updated_at <= $1`, creationTime)
	return stacktrace.Propagate(err, "")
}

func (repo *PushTokenRepository) RemoveTokensByFCM(fcmTokens []string) error {
	_, err := repo.DB.Exec(`DELETE FROM push_tokens WHERE fcm_token = ANY($1)`, pq.Array(fcmTokens))
	return stacktrace.Propagate(err, "")
}

func (repo *PushTokenRepository) RemoveTokensForUser(userID int64) error {
	_, err := repo.DB.Exec(`DELETE FROM push_tokens WHERE user_id = $1`, userID)
	return stacktrace.Propagate(err, "")
}

func (repo *PushTokenRepository) RemoveTokenForSession(userID int64, sessionTokenHash []byte) error {
	_, err := repo.DB.Exec(`DELETE FROM push_tokens WHERE user_id = $1 AND session_token_hash = $2`, userID, sessionTokenHash)
	return stacktrace.Propagate(err, "")
}
