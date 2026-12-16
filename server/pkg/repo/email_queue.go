package repo

import (
	"database/sql"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/pkg/utils/time"
	"github.com/ente/stacktrace"
)

const RenewalLeadTime = 3 * 24 * time.MicroSecondsInOneHour

type EmailQueueRepository struct {
	DB *sql.DB
}

func (r *EmailQueueRepository) Add(userID int64, email string, availableAt int64) error {
	_, err := r.DB.Exec(`INSERT INTO email_queue (user_id, email, available_at) VALUES ($1, $2, $3)
		ON CONFLICT (user_id, email) DO UPDATE SET available_at = EXCLUDED.available_at
		WHERE email_queue.email = 'paypal_plan_ending'`, userID, email, availableAt)
	return stacktrace.Propagate(err, "add onboarding email")
}

func (r *EmailQueueRepository) QueueCustomerHellos(now int64) error {
	const day = 24 * time.MicroSecondsInOneHour
	_, err := r.DB.Exec(`INSERT INTO email_queue (user_id, email, available_at)
		SELECT user_id, 'customer_hello', upgraded_at + $1
		FROM subscriptions
		WHERE upgraded_at > 0 AND upgraded_at >= $2 AND upgraded_at < $3
		ON CONFLICT (user_id, email) DO NOTHING`, 7*day, now-8*day, now-7*day)
	return stacktrace.Propagate(err, "queue customer hellos")
}

type EmailBatch struct {
	TemplateID    string
	BillingPeriod string
	RenewalDay    int64
}

func (r *EmailQueueRepository) TakeDue(now int64) (map[EmailBatch][]int64, error) {
	rows, err := r.DB.Query(`
		WITH batch AS (
			SELECT user_id, email FROM email_queue
			WHERE available_at <= $1 AND email IN ('check_in_photos', 'check_in_auth', 'check_in_locker', 'customer_hello', 'family_nudge', 'first_renewal', 'paypal_plan_ending')
			ORDER BY available_at, user_id, email
			LIMIT 1000 FOR UPDATE SKIP LOCKED
		), due AS (
			DELETE FROM email_queue q USING batch
			WHERE q.user_id = batch.user_id AND q.email = batch.email
			RETURNING q.user_id, q.email, q.available_at
		)
		SELECT due.user_id, due.email, COALESCE(s.upgraded_at, 0), s.expiry_time
		FROM due
		JOIN users u USING (user_id)
		JOIN subscriptions s USING (user_id)
		WHERE u.encrypted_email IS NOT NULL AND NOT u.is_suspended
			AND NOT EXISTS (
				SELECT 1 FROM notification_history nh
				WHERE nh.user_id = due.user_id AND nh.template_id = due.email
					AND (due.email <> 'paypal_plan_ending' OR nh.sent_time >= due.available_at)
			)
			AND CASE WHEN due.email IN ('check_in_photos', 'check_in_auth', 'check_in_locker')
				THEN s.product_id = $2 AND u.family_admin_id IS NULL
				ELSE s.product_id <> $2 AND s.expiry_time > $1 END
			AND CASE due.email
				WHEN 'family_nudge' THEN u.family_admin_id IS NULL
				WHEN 'first_renewal' THEN s.payment_provider IN ('stripe', 'appstore', 'playstore')
					AND s.expiry_time = due.available_at + $3
				WHEN 'paypal_plan_ending' THEN s.payment_provider = 'paypal'
					AND s.expiry_time = due.available_at + $3
				ELSE TRUE END`, now, ente.FreePlanProductID, RenewalLeadTime)
	if err != nil {
		return nil, stacktrace.Propagate(err, "take onboarding emails")
	}
	defer rows.Close()
	recipients := make(map[EmailBatch][]int64)
	for rows.Next() {
		var userID, upgradedAt, expiry int64
		var email string
		if err := rows.Scan(&userID, &email, &upgradedAt, &expiry); err != nil {
			return nil, stacktrace.Propagate(err, "read onboarding email")
		}
		batch := EmailBatch{TemplateID: email}
		const day = 24 * time.MicroSecondsInOneHour
		if email == "first_renewal" || email == "paypal_plan_ending" {
			batch.RenewalDay = expiry - expiry%day
		}
		if email == "first_renewal" && upgradedAt > 0 {
			duration := expiry - upgradedAt
			switch {
			case duration >= 27*day && duration <= 32*day:
				batch.BillingPeriod = ente.PeriodMonth
			case duration >= 364*day && duration <= 367*day:
				batch.BillingPeriod = ente.PeriodYear
			}
		}
		recipients[batch] = append(recipients[batch], userID)
	}
	if err := rows.Err(); err != nil {
		return nil, stacktrace.Propagate(err, "read onboarding emails")
	}
	return recipients, nil
}
