package repo

import (
	"context"
	"database/sql"
	"encoding/json"
	"fmt"

	"github.com/ente/stacktrace"

	"github.com/awa/go-iap/appstore"
	"github.com/awa/go-iap/playstore"
	"github.com/ente/museum/ente"
	"github.com/ente/museum/ente/storagebonus"
	"github.com/ente/museum/pkg/utils/billing"
	"github.com/lib/pq"
	log "github.com/sirupsen/logrus"
	"google.golang.org/api/androidpublisher/v3"
)

type BillingRepository struct {
	DB *sql.DB
}

func (repo *BillingRepository) AddSubscriptionTx(ctx context.Context, tx *sql.Tx, s ente.Subscription) (int64, error) {
	var subscriptionID int64
	err := tx.QueryRowContext(ctx, `INSERT INTO subscriptions(user_id, storage, original_transaction_id, expiry_time, product_id, payment_provider, attributes)
			VALUES($1, $2, $3, $4, $5, $6, $7)
			RETURNING subscription_id`, s.UserID, s.Storage,
		s.OriginalTransactionID, s.ExpiryTime, s.ProductID, s.PaymentProvider,
		s.Attributes).Scan(&subscriptionID)
	return subscriptionID, stacktrace.Propagate(err, "")
}

func (repo *BillingRepository) UpdateSubscriptionExpiryTime(subscriptionID int64, expiryTime int64) error {
	_, err := repo.DB.Exec(`UPDATE subscriptions SET expiry_time = $1 WHERE subscription_id = $2`, expiryTime, subscriptionID)
	if err == nil {
		repo.rescheduleFirstRenewal(subscriptionID)
	}
	return stacktrace.Propagate(err, "")
}

func (repo *BillingRepository) UpdateSubscriptionCancellationStatus(userID int64, status bool) error {
	_, err := repo.DB.Exec(`UPDATE subscriptions SET attributes = jsonb_set(attributes, '{isCancelled}', $1::jsonb) WHERE user_id = $2`, status, userID)
	return stacktrace.Propagate(err, "")
}

func (repo *BillingRepository) UpdateSubscriptionCancellationStatusForTransaction(transactionID string, paymentProvider ente.PaymentProvider, status bool) error {
	_, err := repo.DB.Exec(
		`UPDATE subscriptions SET attributes = jsonb_set(COALESCE(attributes, '{}'::jsonb), '{isCancelled}', $1::jsonb) WHERE original_transaction_id = $2 AND payment_provider = $3`,
		status,
		transactionID,
		paymentProvider,
	)
	return stacktrace.Propagate(err, "")
}

func (repo *BillingRepository) GetUserSubscription(userID int64) (ente.Subscription, error) {
	var s ente.Subscription
	row := repo.DB.QueryRow(`SELECT subscription_id, user_id, product_id, storage, original_transaction_id, expiry_time, payment_provider, attributes FROM subscriptions WHERE user_id = $1`, userID)
	err := row.Scan(&s.ID, &s.UserID, &s.ProductID, &s.Storage, &s.OriginalTransactionID, &s.ExpiryTime, &s.PaymentProvider, &s.Attributes)
	return s, stacktrace.Propagate(err, "")
}

func (repo *BillingRepository) GetSubscriptionForTransaction(transactionID string, paymentProvider ente.PaymentProvider) (ente.Subscription, error) {
	var s ente.Subscription
	row := repo.DB.QueryRow(`SELECT subscription_id, user_id, product_id, storage, original_transaction_id, expiry_time, payment_provider, attributes FROM subscriptions WHERE original_transaction_id = $1 AND payment_provider = $2`, transactionID, paymentProvider)
	err := row.Scan(&s.ID, &s.UserID, &s.ProductID, &s.Storage, &s.OriginalTransactionID, &s.ExpiryTime, &s.PaymentProvider, &s.Attributes)
	return s, stacktrace.Propagate(err, "")
}

// Prefix the transaction ID so provider updates cannot reach the deleted
// account. The original ID can then be linked to another account.
func (repo *BillingRepository) UpdateTransactionIDOnDeletion(userID int64) error {
	_, err := repo.DB.Exec(`update subscriptions SET original_transaction_id = user_id || ':'  || original_transaction_id where original_transaction_id is not NULL and user_id= $1`, userID)
	return stacktrace.Propagate(err, "")
}

func (repo *BillingRepository) ReplaceSubscription(subscriptionID int64, s ente.Subscription) error {
	_, err := repo.DB.Exec(`UPDATE subscriptions
		SET storage = $2, original_transaction_id = $3, expiry_time = $4, product_id = $5, payment_provider = $6, attributes = $7,
			upgraded_at = CASE
				WHEN $8::bigint = 0 AND payment_provider IN ('stripe', 'appstore', 'playstore')
					AND $5 <> 'free'
					AND payment_provider = $6 AND original_transaction_id = $3
					AND original_transaction_id NOT IN ('', 'none')
				THEN upgraded_at
				ELSE $8
			END
		WHERE subscription_id = $1`,
		subscriptionID, s.Storage, s.OriginalTransactionID, s.ExpiryTime, s.ProductID, s.PaymentProvider, s.Attributes, s.UpgradedAt)
	if err == nil {
		repo.rescheduleFirstRenewal(subscriptionID)
	}
	return stacktrace.Propagate(err, "")
}

func (repo *BillingRepository) UpdateSubscription(
	subscriptionID int64,
	storage int64,
	paymentProvider ente.PaymentProvider,
	transactionID string,
	productID string,
	expiryTime int64,
) error {
	_, err := repo.DB.Exec(`UPDATE subscriptions
		SET storage = $2, original_transaction_id = $3, expiry_time = $4, product_id = $5, payment_provider = $6
		WHERE subscription_id = $1`,
		subscriptionID, storage, transactionID, expiryTime, productID, paymentProvider)
	return stacktrace.Propagate(err, "")
}

func (repo *BillingRepository) rescheduleFirstRenewal(subscriptionID int64) {
	_, err := repo.DB.Exec(`
		UPDATE email_queue q SET available_at = s.expiry_time - $2
		FROM subscriptions s
		WHERE s.subscription_id = $1 AND s.user_id = q.user_id
			AND s.payment_provider IN ('stripe', 'appstore', 'playstore') AND s.product_id <> $3
			AND q.email = 'first_renewal' AND q.available_at <> s.expiry_time - $2
			AND q.available_at + $2 > now_utc_micro_seconds()`, subscriptionID, RenewalLeadTime, ente.FreePlanProductID)
	if err != nil {
		log.WithError(err).WithField("subscription_id", subscriptionID).Error("Could not reschedule first renewal email")
	}
}

func (repo *BillingRepository) LogPlayStorePush(userID int64, notification playstore.DeveloperNotification, verificationResponse androidpublisher.SubscriptionPurchase) error {
	notificationJSON, _ := json.Marshal(notification)
	responseJSON, _ := json.Marshal(verificationResponse)
	_, err := repo.DB.Exec(`INSERT INTO subscription_logs(user_id, payment_provider, notification, verification_response) VALUES($1, $2, $3, $4)`,
		userID, ente.PlayStore, notificationJSON, responseJSON)
	return stacktrace.Propagate(err, "")
}

func (repo *BillingRepository) LogAppStorePush(userID int64, notification appstore.SubscriptionNotification, verificationResponse appstore.IAPResponse) error {
	notificationJSON, _ := json.Marshal(notification)
	responseJSON, _ := json.Marshal(verificationResponse)
	_, err := repo.DB.Exec(`INSERT INTO subscription_logs(user_id, payment_provider, notification, verification_response) VALUES($1, $2, $3, $4)`,
		userID, ente.AppStore, notificationJSON, responseJSON)
	return stacktrace.Propagate(err, "")
}

func (repo *BillingRepository) IsUserOnPaidPlan(userID int64) (bool, error) {
	query := `
		SELECT CASE
            WHEN NOT EXISTS (
                SELECT 1
                FROM users u
                WHERE u.user_id = 1
            ) THEN true
            ELSE EXISTS (
                SELECT 1
                FROM users u
                WHERE u.user_id = $1
                AND (
                    EXISTS (
                        SELECT 1
                        FROM subscriptions s
                        WHERE s.user_id = COALESCE(u.family_admin_id, u.user_id)
                        AND s.product_id <> 'free'
                    )
                    OR EXISTS (
                        SELECT 1
                        FROM storage_bonus sb
                        WHERE sb.user_id = COALESCE(u.family_admin_id, u.user_id)
                        AND sb.type NOT IN ('SIGN_UP', 'REFERRAL')
                    )
                )
            )
        END
	`
	var isPaidPlan bool
	err := repo.DB.QueryRow(query, userID).Scan(&isPaidPlan)
	if err != nil {
		return false, fmt.Errorf("error checking paid plan status: %v", err)
	}
	return isPaidPlan, nil
}

func (repo *BillingRepository) IsUserOnActivePaidPlan(userID int64) (bool, error) {
	var isPaid bool
	err := repo.DB.QueryRow(`SELECT NOT EXISTS (SELECT 1 FROM users WHERE user_id = 1)
		OR EXISTS (
			SELECT 1 FROM users u
			LEFT JOIN subscriptions s ON s.user_id = COALESCE(u.family_admin_id, u.user_id)
			WHERE u.user_id = $1 AND (
				(s.product_id <> 'free' AND s.expiry_time + CASE s.payment_provider
					WHEN 'appstore' THEN $2::BIGINT
					WHEN 'paypal' THEN $3::BIGINT
					WHEN 'playstore' THEN $4::BIGINT
					WHEN 'stripe' THEN $5::BIGINT
					ELSE 0 END >= now_utc_micro_seconds())
				OR (SELECT COALESCE(SUM(sb.storage), 0) FROM storage_bonus sb
					WHERE sb.user_id = COALESCE(u.family_admin_id, u.user_id)
					AND sb.type = ANY($6) AND NOT sb.is_revoked
					AND (sb.valid_till = 0 OR sb.valid_till > now_utc_micro_seconds())) > 0
			)
		)`, userID,
		billing.ProviderToExpiryGracePeriodMap[ente.AppStore], billing.ProviderToExpiryGracePeriodMap[ente.Paypal],
		billing.ProviderToExpiryGracePeriodMap[ente.PlayStore], billing.ProviderToExpiryGracePeriodMap[ente.Stripe],
		pq.Array(storagebonus.PaidAddOnTypes)).Scan(&isPaid)
	return isPaid, stacktrace.Propagate(err, "")
}

func (repo *BillingRepository) LogStripePush(eventLog ente.StripeEventLog) error {
	notificationJSON, _ := json.Marshal(eventLog.Event)
	responseJSON, _ := json.Marshal(eventLog.StripeSubscription)
	_, err := repo.DB.Exec(`INSERT INTO subscription_logs(user_id, payment_provider, notification, verification_response) VALUES($1, $2, $3, $4)`,
		eventLog.UserID, ente.Stripe, notificationJSON, responseJSON)
	return stacktrace.Propagate(err, "")
}

func (repo *BillingRepository) LogAdminTriggeredSubscriptionUpdate(r ente.UpdateSubscriptionRequest) error {
	requestJSON, _ := json.Marshal(r)
	_, err := repo.DB.Exec(`INSERT INTO subscription_logs(user_id, payment_provider, notification, verification_response) VALUES($1, $2, $3, '{}'::json)`,
		r.UserID, r.PaymentProvider, requestJSON)
	return stacktrace.Propagate(err, "")
}
