package dynamiclists

import (
	"context"
	"database/sql"
	"errors"
	"time"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/ente/storagebonus"
	"github.com/ente/museum/pkg/utils/billing"
	"github.com/lib/pq"
)

type CriteriaFunc func(ctx context.Context, db *sql.DB) ([]string, error)

func criteriaRegistry() map[string]CriteriaFunc {
	return map[string]CriteriaFunc{
		"paying-users": payingUsersCriteria,
	}
}

func payingUsersCriteria(ctx context.Context, db *sql.DB) ([]string, error) {
	return payingUsersCriteriaAt(ctx, db, time.Now().UnixMicro())
}

func payingUsersCriteriaAt(ctx context.Context, db *sql.DB, now int64) ([]string, error) {
	if db == nil {
		return nil, errors.New("db is nil")
	}

	appStoreCutoff := now - billing.ProviderToExpiryGracePeriodMap[ente.AppStore]
	paypalCutoff := now - billing.ProviderToExpiryGracePeriodMap[ente.Paypal]
	playStoreCutoff := now - billing.ProviderToExpiryGracePeriodMap[ente.PlayStore]
	stripeCutoff := now - billing.ProviderToExpiryGracePeriodMap[ente.Stripe]

	const query = `
WITH paying_accounts AS (
	SELECT s.user_id
	FROM subscriptions s
	WHERE s.product_id <> $1
	  AND s.expiry_time >= CASE s.payment_provider
		WHEN 'appstore' THEN $2::BIGINT
		WHEN 'paypal' THEN $3::BIGINT
		WHEN 'playstore' THEN $4::BIGINT
		WHEN 'stripe' THEN $5::BIGINT
		ELSE $6::BIGINT
	  END
	UNION
	SELECT sb.user_id
	FROM storage_bonus sb
	WHERE sb.type = ANY($7)
	  AND NOT sb.is_revoked
	  AND (sb.valid_till = 0 OR sb.valid_till > $6)
	GROUP BY sb.user_id
	HAVING SUM(sb.storage) > 0
)
SELECT u.email_hash
FROM users u
JOIN paying_accounts pa ON pa.user_id = COALESCE(u.family_admin_id, u.user_id)
JOIN users owner ON owner.user_id = pa.user_id
WHERE u.encrypted_email IS NOT NULL
  AND NOT u.is_suspended
  AND owner.encrypted_email IS NOT NULL
  AND NOT owner.is_suspended`

	rows, err := db.QueryContext(
		ctx,
		query,
		ente.FreePlanProductID,
		appStoreCutoff,
		paypalCutoff,
		playStoreCutoff,
		stripeCutoff,
		now,
		pq.Array(storagebonus.PaidAddOnTypes),
	)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	var hashes []string
	for rows.Next() {
		var emailHash string
		if err := rows.Scan(&emailHash); err != nil {
			return nil, err
		}
		hashes = append(hashes, emailHash)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	return hashes, nil
}
