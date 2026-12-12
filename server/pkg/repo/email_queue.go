package repo

import (
	"database/sql"

	"github.com/ente/museum/ente"
	"github.com/ente/stacktrace"
)

type EmailQueueRepository struct {
	DB *sql.DB
}

func (r *EmailQueueRepository) Add(userID int64, email string, availableAt int64) error {
	_, err := r.DB.Exec(`INSERT INTO email_queue (user_id, email, available_at) VALUES ($1, $2, $3)
		ON CONFLICT (user_id, email) DO NOTHING`, userID, email, availableAt)
	return stacktrace.Propagate(err, "add onboarding email")
}

func (r *EmailQueueRepository) TakeDue(now int64) (map[string][]int64, error) {
	rows, err := r.DB.Query(`
		WITH batch AS (
			SELECT user_id, email FROM email_queue
			WHERE available_at <= $1 AND email IN ('check_in_photos', 'check_in_auth', 'check_in_locker', 'customer_hello', 'family_nudge')
			ORDER BY available_at, user_id, email
			LIMIT 1000 FOR UPDATE SKIP LOCKED
		), due AS (
			DELETE FROM email_queue q USING batch
			WHERE q.user_id = batch.user_id AND q.email = batch.email
			RETURNING q.user_id, q.email
		)
		SELECT due.user_id, due.email
		FROM due
		JOIN users u USING (user_id)
		JOIN subscriptions s USING (user_id)
		WHERE u.encrypted_email IS NOT NULL AND NOT u.is_suspended
			AND NOT EXISTS (
				SELECT 1 FROM notification_history nh
				WHERE nh.user_id = due.user_id AND nh.template_id = due.email
			)
			AND (due.email = 'customer_hello' OR u.family_admin_id IS NULL)
			AND CASE WHEN due.email IN ('customer_hello', 'family_nudge')
				THEN s.product_id <> $2 AND s.expiry_time > $1
				ELSE s.product_id = $2 END`, now, ente.FreePlanProductID)
	if err != nil {
		return nil, stacktrace.Propagate(err, "take onboarding emails")
	}
	defer rows.Close()
	recipients := make(map[string][]int64)
	for rows.Next() {
		var userID int64
		var email string
		if err := rows.Scan(&userID, &email); err != nil {
			return nil, stacktrace.Propagate(err, "read onboarding email")
		}
		recipients[email] = append(recipients[email], userID)
	}
	if err := rows.Err(); err != nil {
		return nil, stacktrace.Propagate(err, "read onboarding emails")
	}
	return recipients, nil
}
