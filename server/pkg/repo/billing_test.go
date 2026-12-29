package repo

import (
	"context"
	"database/sql"
	"testing"
	"time"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/internal/testutil"
	"github.com/stretchr/testify/require"
)

func TestUpdateTransactionIDOnDeletionDoesNotLeakConnections(t *testing.T) {
	db := testutil.RequireTestDB(t)
	testutil.ResetTables(t, db)
	t.Cleanup(func() { testutil.ResetTables(t, db) })

	pool, err := sql.Open("postgres", "sslmode=disable")
	require.NoError(t, err)
	pool.SetMaxOpenConns(1)
	t.Cleanup(func() { _ = pool.Close() })

	userID := testutil.InsertUser(t, db, testutil.UserFixture{
		UserID:       1,
		Email:        "billing-delete@example.com",
		CreationTime: 1,
	})
	testutil.InsertSubscription(t, db, testutil.SubscriptionFixture{
		UserID:                userID,
		Storage:               100,
		OriginalTransactionID: "txn-1",
	})

	billingRepo := &BillingRepository{DB: pool}
	require.NoError(t, billingRepo.UpdateTransactionIDOnDeletion(userID))
	require.Equal(t, 0, pool.Stats().InUse)

	ctx, cancel := context.WithTimeout(t.Context(), 2*time.Second)
	defer cancel()
	var transactionID string
	require.NoError(t, pool.QueryRowContext(
		ctx,
		`SELECT original_transaction_id FROM subscriptions WHERE user_id = $1`,
		userID,
	).Scan(&transactionID))
	require.Equal(t, "1:txn-1", transactionID)
}

func TestUpdateSubscriptionCancellationStatusForTransactionScoping(t *testing.T) {
	db := testutil.RequireTestDB(t)
	testutil.ResetTables(t, db)
	t.Cleanup(func() { testutil.ResetTables(t, db) })

	stripeUserID := testutil.InsertUser(t, db, testutil.UserFixture{
		Email:        "stripe-scoping@example.com",
		CreationTime: 1,
	})
	testutil.InsertSubscription(t, db, testutil.SubscriptionFixture{
		UserID:                stripeUserID,
		Storage:               100,
		OriginalTransactionID: "sub_replacement",
		PaymentProvider:       ente.Stripe,
		Attributes:            `{"customerID":"cus_1","stripeAccountCountry":"US","isCancelled":false}`,
	})

	otherProviderUserID := testutil.InsertUser(t, db, testutil.UserFixture{
		Email:        "appstore-scoping@example.com",
		CreationTime: 1,
	})
	testutil.InsertSubscription(t, db, testutil.SubscriptionFixture{
		UserID:                otherProviderUserID,
		Storage:               100,
		OriginalTransactionID: "sub_shared_txn",
		PaymentProvider:       ente.AppStore,
		Attributes:            `{"isCancelled":false}`,
	})

	billingRepo := &BillingRepository{DB: db}

	require.NoError(t, billingRepo.UpdateSubscriptionCancellationStatusForTransaction("sub_old_canceled", ente.Stripe, true))
	stripeSub, err := billingRepo.GetUserSubscription(stripeUserID)
	require.NoError(t, err)
	require.False(t, stripeSub.Attributes.IsCancelled)
	require.Equal(t, "cus_1", stripeSub.Attributes.CustomerID)

	require.NoError(t, billingRepo.UpdateSubscriptionCancellationStatusForTransaction("sub_shared_txn", ente.Stripe, true))
	otherSub, err := billingRepo.GetUserSubscription(otherProviderUserID)
	require.NoError(t, err)
	require.False(t, otherSub.Attributes.IsCancelled)

	require.NoError(t, billingRepo.UpdateSubscriptionCancellationStatusForTransaction("sub_replacement", ente.Stripe, true))
	stripeSub, err = billingRepo.GetUserSubscription(stripeUserID)
	require.NoError(t, err)
	require.True(t, stripeSub.Attributes.IsCancelled)
	require.Equal(t, "cus_1", stripeSub.Attributes.CustomerID)
	require.Equal(t, ente.StripeUS, stripeSub.Attributes.StripeAccountCountry)

	otherSub, err = billingRepo.GetUserSubscription(otherProviderUserID)
	require.NoError(t, err)
	require.False(t, otherSub.Attributes.IsCancelled)
}

func TestReplaceSubscriptionUpgradeTime(t *testing.T) {
	db := testutil.RequireTestDB(t)
	testutil.ResetTables(t, db)
	t.Cleanup(func() { testutil.ResetTables(t, db) })

	billing := BillingRepository{DB: db}
	userID := testutil.InsertUser(t, db, testutil.UserFixture{Email: "upgrade@example.com", CreationTime: 1})
	testutil.InsertSubscription(t, db, testutil.SubscriptionFixture{
		UserID:                userID,
		Storage:               1,
		ProductID:             "price_50",
		OriginalTransactionID: "sub_1",
		PaymentProvider:       ente.Stripe,
	})
	sub, err := billing.GetUserSubscription(userID)
	require.NoError(t, err)
	upgradedAt := time.Now().UnixMicro()

	for _, tc := range []struct {
		name                     string
		from, to                 ente.PaymentProvider
		productID, transactionID string
		incoming, want           int64
	}{
		{"Stripe verification", ente.Stripe, ente.Stripe, "price_50", "sub_1", 0, upgradedAt},
		{"Stripe plan change", ente.Stripe, ente.Stripe, "price_200", "sub_1", 0, upgradedAt},
		{"App Store verification", ente.AppStore, ente.AppStore, "price_50", "sub_1", 0, upgradedAt},
		{"App Store plan change", ente.AppStore, ente.AppStore, "price_200", "sub_1", 0, upgradedAt},
		{"Play Store verification", ente.PlayStore, ente.PlayStore, "price_50", "sub_1", 0, upgradedAt},
		{"new subscription", ente.AppStore, ente.AppStore, "price_50", "sub_2", 0, 0},
		{"provider change", ente.Stripe, ente.AppStore, "price_50", "sub_1", 0, 0},
		{"switch to free", ente.Stripe, "", ente.FreePlanProductID, ente.FreePlanTransactionID, 0, 0},
		{"switch to free with same provider and transaction ID", ente.Stripe, ente.Stripe, ente.FreePlanProductID, "sub_1", 0, 0},
		{"explicit timestamp", ente.Stripe, ente.Stripe, "price_50", "sub_1", upgradedAt + 1, upgradedAt + 1},
	} {
		t.Run(tc.name, func(t *testing.T) {
			current := sub
			current.PaymentProvider = tc.from
			current.UpgradedAt = upgradedAt
			require.NoError(t, billing.ReplaceSubscription(current.ID, current))
			next := ente.Subscription{
				ProductID:             tc.productID,
				OriginalTransactionID: tc.transactionID,
				PaymentProvider:       tc.to,
				Storage:               200,
				UpgradedAt:            tc.incoming,
			}
			require.NoError(t, billing.ReplaceSubscription(sub.ID, next))

			var got int64
			require.NoError(t, db.QueryRow("SELECT upgraded_at FROM subscriptions WHERE user_id = $1", userID).Scan(&got))
			require.Equal(t, tc.want, got)
		})
	}
}
