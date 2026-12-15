package dynamiclists

import (
	"context"
	"database/sql"
	"fmt"
	"math"
	"testing"
	"time"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/ente/storagebonus"
	"github.com/ente/museum/internal/testutil"
	"github.com/ente/museum/pkg/external/listmonk"
	"github.com/ente/museum/pkg/utils/billing"
	"github.com/ente/museum/pkg/utils/crypto"
	"github.com/stretchr/testify/require"
)

func TestCriteriaRegistryIncludesPayingUsers(t *testing.T) {
	registry := criteriaRegistry()
	fn, ok := registry["paying-users"]
	require.True(t, ok)
	require.NotNil(t, fn)

	ctrl, err := NewController(
		nil,
		newFakeLocker(),
		nil,
		"test-host",
		testHashingKey(),
		listmonk.Credentials{},
		nil,
		map[int]string{10: "paying-users"},
	)
	require.NoError(t, err)
	require.Contains(t, ctrl.listCriteria, 10)
}

func TestPayingUsersCriteriaNilDB(t *testing.T) {
	_, err := payingUsersCriteria(context.Background(), nil)
	require.Error(t, err)
	require.Contains(t, err.Error(), "db is nil")
}

func TestPayingUsersCriteria(t *testing.T) {
	db := testutil.RequireTestDB(t)
	testutil.ResetTables(t, db)
	t.Cleanup(func() { testutil.ResetTables(t, db) })

	now := time.Date(2026, 12, 7, 2, 0, 0, 0, time.UTC).UnixMicro()
	future := now + 30*24*time.Hour.Microseconds()
	expired := now - 30*24*time.Hour.Microseconds()

	nextUserID := int64(2)
	insertUser := func(email string, familyAdminID *int64) int64 {
		id := nextUserID
		nextUserID++
		return testutil.InsertUser(t, db, testutil.UserFixture{
			UserID:        id,
			Email:         email,
			CreationTime:  1,
			FamilyAdminID: familyAdminID,
		})
	}
	insertSub := func(userID int64, productID string, provider ente.PaymentProvider, expiry int64, attrs string) {
		testutil.InsertSubscription(t, db, testutil.SubscriptionFixture{
			UserID:          userID,
			Storage:         100 << 30,
			ProductID:       productID,
			PaymentProvider: provider,
			ExpiryTime:      expiry,
			Attributes:      attrs,
		})
	}
	insertBonus := func(bonusID string, userID int64, bonusType storagebonus.BonusType, storage int64, validTill int64, isRevoked bool) {
		_, err := db.Exec(
			`INSERT INTO storage_bonus (bonus_id, user_id, storage, type, valid_till, is_revoked)
			 VALUES ($1, $2, $3, $4, $5, $6)`,
			bonusID, userID, storage, string(bonusType), validTill, isRevoked,
		)
		require.NoError(t, err)
	}

	var expectedEmails []string
	expectIncluded := func(email string) {
		expectedEmails = append(expectedEmails, email)
	}

	freeID := insertUser("free@example.com", nil)
	insertSub(freeID, ente.FreePlanProductID, ente.Stripe, future, "{}")

	for _, provider := range []ente.PaymentProvider{
		ente.Stripe,
		ente.AppStore,
		ente.PlayStore,
		ente.Paypal,
		ente.BitPay,
	} {
		email := fmt.Sprintf("active-%s@example.com", provider)
		uid := insertUser(email, nil)
		insertSub(uid, "200gb_yearly_v4", provider, future, "{}")
		expectIncluded(email)
	}

	cancelledEmail := "cancelled-unexpired@example.com"
	cancelledID := insertUser(cancelledEmail, nil)
	insertSub(cancelledID, "200gb_yearly_v4", ente.Stripe, future, `{"isCancelled": true}`)
	expectIncluded(cancelledEmail)

	for _, tc := range []struct {
		name     string
		provider ente.PaymentProvider
		grace    int64
	}{
		{name: "stripe", provider: ente.Stripe, grace: billing.ProviderToExpiryGracePeriodMap[ente.Stripe]},
		{name: "appstore", provider: ente.AppStore, grace: billing.ProviderToExpiryGracePeriodMap[ente.AppStore]},
		{name: "playstore", provider: ente.PlayStore, grace: billing.ProviderToExpiryGracePeriodMap[ente.PlayStore]},
		{name: "paypal", provider: ente.Paypal, grace: billing.ProviderToExpiryGracePeriodMap[ente.Paypal]},
		{name: "bitpay", provider: ente.BitPay, grace: 0},
	} {
		inEmail := fmt.Sprintf("grace-in-%s@example.com", tc.name)
		inID := insertUser(inEmail, nil)
		insertSub(inID, "50gb_monthly_v4", tc.provider, now-tc.grace, "{}")
		expectIncluded(inEmail)

		outEmail := fmt.Sprintf("grace-out-%s@example.com", tc.name)
		outID := insertUser(outEmail, nil)
		insertSub(outID, "50gb_monthly_v4", tc.provider, now-tc.grace-1, "{}")
	}

	maxExpiryEmail := "max-expiry@example.com"
	maxExpiryID := insertUser(maxExpiryEmail, nil)
	insertSub(maxExpiryID, "2000gb_yearly_v4", ente.Stripe, math.MaxInt64, "{}")
	expectIncluded(maxExpiryEmail)

	for i, bt := range []storagebonus.BonusType{
		storagebonus.AddOnBf2023,
		storagebonus.AddOnBf2024,
		storagebonus.AddOnSupport,
		storagebonus.AddOnNonProfit,
	} {
		activeEmail := fmt.Sprintf("addon-active-%d@example.com", i)
		activeID := insertUser(activeEmail, nil)
		insertSub(activeID, ente.FreePlanProductID, ente.Stripe, future, "{}")
		insertBonus(fmt.Sprintf("addon-active-%d", i), activeID, bt, 50<<30, future, false)
		expectIncluded(activeEmail)

		permEmail := fmt.Sprintf("addon-perm-%d@example.com", i)
		permID := insertUser(permEmail, nil)
		insertSub(permID, "50gb_yearly_v4", ente.Stripe, expired, "{}")
		insertBonus(fmt.Sprintf("addon-perm-%d", i), permID, bt, 50<<30, 0, false)
		expectIncluded(permEmail)
	}

	expiredExactBonusID := insertUser("addon-expired-exact@example.com", nil)
	insertSub(expiredExactBonusID, ente.FreePlanProductID, ente.Stripe, future, "{}")
	insertBonus("addon-expired-exact", expiredExactBonusID, storagebonus.AddOnSupport, 50<<30, now, false)

	expiredPastBonusID := insertUser("addon-expired-past@example.com", nil)
	insertSub(expiredPastBonusID, ente.FreePlanProductID, ente.Stripe, future, "{}")
	insertBonus("addon-expired-past", expiredPastBonusID, storagebonus.AddOnSupport, 50<<30, now-1, false)

	revokedBonusID := insertUser("addon-revoked@example.com", nil)
	insertSub(revokedBonusID, ente.FreePlanProductID, ente.Stripe, future, "{}")
	insertBonus("addon-revoked", revokedBonusID, storagebonus.AddOnSupport, 50<<30, future, true)

	zeroBonusID := insertUser("addon-zero@example.com", nil)
	insertSub(zeroBonusID, ente.FreePlanProductID, ente.Stripe, future, "{}")
	insertBonus("addon-zero", zeroBonusID, storagebonus.AddOnSupport, 0, future, false)

	for _, nonPaidType := range []storagebonus.BonusType{
		storagebonus.Referral,
		storagebonus.SignUp,
		storagebonus.BonusType("ANNIVERSARY"),
	} {
		uid := insertUser(fmt.Sprintf("nonpaid-bonus-%s@example.com", nonPaidType), nil)
		insertSub(uid, ente.FreePlanProductID, ente.Stripe, future, "{}")
		insertBonus(fmt.Sprintf("nonpaid-bonus-%s", nonPaidType), uid, nonPaidType, 10<<30, 0, false)
	}

	paidAdminEmail := "family-paid-admin@example.com"
	paidAdminID := insertUser(paidAdminEmail, nil)
	_, err := db.Exec(`UPDATE users SET family_admin_id = $1 WHERE user_id = $1`, paidAdminID)
	require.NoError(t, err)
	insertSub(paidAdminID, "1000gb_yearly_v4", ente.Stripe, future, "{}")
	expectIncluded(paidAdminEmail)

	paidMemberEmail := "family-paid-member@example.com"
	paidMemberID := insertUser(paidMemberEmail, &paidAdminID)
	insertSub(paidMemberID, ente.FreePlanProductID, ente.Stripe, future, "{}")
	expectIncluded(paidMemberEmail)

	addonAdminEmail := "family-addon-admin@example.com"
	addonAdminID := insertUser(addonAdminEmail, nil)
	_, err = db.Exec(`UPDATE users SET family_admin_id = $1 WHERE user_id = $1`, addonAdminID)
	require.NoError(t, err)
	insertSub(addonAdminID, ente.FreePlanProductID, ente.Stripe, future, "{}")
	insertBonus("family-addon-admin-bonus", addonAdminID, storagebonus.AddOnBf2024, 200<<30, future, false)
	expectIncluded(addonAdminEmail)

	addonMemberEmail := "family-addon-member@example.com"
	addonMemberID := insertUser(addonMemberEmail, &addonAdminID)
	insertSub(addonMemberID, ente.FreePlanProductID, ente.Stripe, future, "{}")
	expectIncluded(addonMemberEmail)

	expiredAdminID := insertUser("family-expired-admin@example.com", nil)
	_, err = db.Exec(`UPDATE users SET family_admin_id = $1 WHERE user_id = $1`, expiredAdminID)
	require.NoError(t, err)
	insertSub(expiredAdminID, "200gb_yearly_v4", ente.Stripe, expired, "{}")

	expiredMemberID := insertUser("family-expired-member@example.com", &expiredAdminID)
	insertSub(expiredMemberID, ente.FreePlanProductID, ente.Stripe, future, "{}")

	suspendedAdminID := insertUser("family-suspended-admin@example.com", nil)
	_, err = db.Exec(`UPDATE users SET family_admin_id = $1, is_suspended = true WHERE user_id = $1`, suspendedAdminID)
	require.NoError(t, err)
	insertSub(suspendedAdminID, "200gb_yearly_v4", ente.Stripe, future, "{}")

	suspendedAdminMemberID := insertUser("family-suspended-admin-member@example.com", &suspendedAdminID)
	insertSub(suspendedAdminMemberID, ente.FreePlanProductID, ente.Stripe, future, "{}")

	deletedAdminID := insertUser("family-deleted-admin@example.com", nil)
	_, err = db.Exec(
		`UPDATE users SET family_admin_id = $1, encrypted_email = NULL, email_decryption_nonce = NULL, email_hash = $2 WHERE user_id = $1`,
		deletedAdminID, fmt.Sprintf("deleted+%d@ente.io", deletedAdminID),
	)
	require.NoError(t, err)
	insertSub(deletedAdminID, "200gb_yearly_v4", ente.Stripe, future, "{}")

	deletedAdminMemberID := insertUser("family-deleted-admin-member@example.com", &deletedAdminID)
	insertSub(deletedAdminMemberID, ente.FreePlanProductID, ente.Stripe, future, "{}")

	deletedID := insertUser("deleted-paid@example.com", nil)
	insertSub(deletedID, "200gb_yearly_v4", ente.Stripe, future, "{}")
	_, err = db.Exec(
		`UPDATE users SET encrypted_email = NULL, email_decryption_nonce = NULL, email_hash = $1 WHERE user_id = $2`,
		fmt.Sprintf("deleted+%d@ente.io", deletedID), deletedID,
	)
	require.NoError(t, err)

	suspendedID := insertUser("suspended-paid@example.com", nil)
	insertSub(suspendedID, "200gb_yearly_v4", ente.Stripe, future, "{}")
	_, err = db.Exec(`UPDATE users SET is_suspended = true WHERE user_id = $1`, suspendedID)
	require.NoError(t, err)

	bothEmail := "sub-and-addon@example.com"
	bothID := insertUser(bothEmail, nil)
	insertSub(bothID, "200gb_yearly_v4", ente.Stripe, future, "{}")
	insertBonus("both-addon", bothID, storagebonus.AddOnSupport, 50<<30, future, false)
	expectIncluded(bothEmail)

	gotHashes, err := payingUsersCriteriaAt(context.Background(), db, now)
	require.NoError(t, err)

	expectedHashes := make([]string, 0, len(expectedEmails))
	hashingKey := testutil.HashingKey()
	for _, email := range expectedEmails {
		h, hashErr := crypto.GetHash(email, hashingKey)
		require.NoError(t, hashErr)
		expectedHashes = append(expectedHashes, h)
	}

	require.Len(t, gotHashes, len(expectedHashes))
	require.ElementsMatch(t, expectedHashes, gotHashes)

	ctrl, err := newController(
		db,
		newFakeLocker(),
		nil,
		"test-host",
		hashingKey,
		listmonk.Credentials{},
		nil,
		map[int]string{10: "fixed-now"},
		map[string]CriteriaFunc{
			"fixed-now": func(ctx context.Context, conn *sql.DB) ([]string, error) {
				return payingUsersCriteriaAt(ctx, conn, now)
			},
		},
	)
	require.NoError(t, err)

	target, err := ctrl.loadEligibleSet(context.Background(), 10)
	require.NoError(t, err)
	require.Equal(t, len(expectedHashes), target.stats.EligibleCount)
}

func TestPayingUsersCriteriaCanceledContext(t *testing.T) {
	db := testutil.RequireTestDB(t)
	ctx, cancel := context.WithCancel(context.Background())
	cancel()

	_, err := payingUsersCriteria(ctx, db)
	require.ErrorIs(t, err, context.Canceled)
}
