package repo

import (
	"fmt"
	"testing"

	"github.com/ente/museum/internal/testutil"
	"github.com/ente/museum/pkg/utils/time"
	"github.com/stretchr/testify/require"
)

func TestTakeDueOnboardingEmails(t *testing.T) {
	db := testutil.RequireTestDB(t)
	testutil.ResetTables(t, db)
	t.Cleanup(func() { testutil.ResetTables(t, db) })
	queue := EmailQueueRepository{DB: db}
	const day = 24 * time.MicroSecondsInOneHour
	const now = 400*day + 1000
	admin := int64(1)
	const suspendedUserID int64 = 10
	for _, tc := range []struct {
		id             int64
		email, product string
		family         *int64
		due, expiry    int64
	}{
		{1, "check_in_photos", "free", nil, now, now + 1},
		{2, "check_in_auth", "paid", nil, now, now + 1},
		{3, "check_in_auth", "free", &admin, now, now + 1},
		{4, "check_in_locker", "free", nil, now + 1, now + 1},
		{5, "customer_hello", "paid", &admin, now, now + 1},
		{6, "family_nudge", "paid", nil, now, now + 1},
		{7, "family_nudge", "paid", &admin, now, now + 1},
		{8, "customer_hello", "paid", nil, now, now},
		{9, "family_nudge", "free", nil, now, now + 1},
		{suspendedUserID, "check_in_auth", "free", nil, now, now + 1},
		{11, "first_renewal", "paid", &admin, now, now + RenewalLeadTime},
		{12, "first_renewal", "paid", nil, now, now + 2*RenewalLeadTime},
		{13, "first_renewal", "paid", nil, now - RenewalLeadTime, now},
		{14, "paypal_plan_ending", "paid", nil, now, now + RenewalLeadTime},
		{15, "first_renewal", "paid", nil, now - day, now - day + RenewalLeadTime},
		{16, "first_renewal", "paid", nil, now, now + RenewalLeadTime},
	} {
		testutil.InsertUser(t, db, testutil.UserFixture{UserID: tc.id, Email: fmt.Sprintf("user%d@example.test", tc.id), CreationTime: 1, FamilyAdminID: tc.family})
		testutil.InsertSubscription(t, db, testutil.SubscriptionFixture{UserID: tc.id, ProductID: tc.product, Storage: 1, ExpiryTime: tc.expiry})
		require.NoError(t, queue.Add(tc.id, tc.email, tc.due))
	}
	_, err := db.Exec(`UPDATE subscriptions SET upgraded_at = expiry_time - $1 WHERE user_id = 11`, 30*day)
	require.NoError(t, err)
	_, err = db.Exec(`UPDATE subscriptions SET upgraded_at = expiry_time - $1 WHERE user_id = 16`, 365*day)
	require.NoError(t, err)
	_, err = (&UserAuthRepository{DB: db}).SetUserSuspended(t.Context(), suspendedUserID, true)
	require.NoError(t, err)
	require.NoError(t, queue.Add(1, "check_in_photos", now+1))
	require.NoError(t, queue.Add(1, "unknown", now))
	testutil.InsertNotificationHistory(t, db, testutil.NotificationHistoryFixture{UserID: 6, TemplateID: "customer_hello", SentTime: now - 1})
	require.NoError(t, queue.Add(6, "customer_hello", now))
	got, err := queue.TakeDue(now)
	require.NoError(t, err)
	require.Equal(t, map[EmailBatch][]int64{
		{TemplateID: "check_in_photos"}: {1},
		{TemplateID: "customer_hello"}:  {5},
		{TemplateID: "family_nudge"}:    {6},
		{TemplateID: "first_renewal", BillingPeriod: "month", RenewalDay: 403 * day}: {11},
		{TemplateID: "first_renewal", RenewalDay: 402 * day}:                         {15},
		{TemplateID: "first_renewal", BillingPeriod: "year", RenewalDay: 403 * day}:  {16},
	}, got)
	var remaining string
	require.NoError(t, db.QueryRow(`SELECT string_agg(email, ',' ORDER BY email) FROM email_queue`).Scan(&remaining))
	require.Equal(t, "check_in_locker,unknown", remaining)
}

func TestReschedulePendingFirstRenewal(t *testing.T) {
	db := testutil.RequireTestDB(t)
	testutil.ResetTables(t, db)
	t.Cleanup(func() { testutil.ResetTables(t, db) })
	queue := EmailQueueRepository{DB: db}
	billing := BillingRepository{DB: db}
	const day = 24 * time.MicroSecondsInOneHour
	now := time.Microseconds()
	userID := testutil.InsertUser(t, db, testutil.UserFixture{Email: "paid@example.test", CreationTime: 1})
	testutil.InsertSubscription(t, db, testutil.SubscriptionFixture{UserID: userID, ProductID: "monthly", Storage: 1, ExpiryTime: now + 30*day})
	sub, err := billing.GetUserSubscription(userID)
	require.NoError(t, err)
	oldDue := sub.ExpiryTime - RenewalLeadTime
	require.NoError(t, queue.Add(userID, "first_renewal", oldDue))

	sub.ProductID, sub.ExpiryTime = "yearly", now+365*day
	require.NoError(t, billing.ReplaceSubscription(sub.ID, sub))
	got, err := queue.TakeDue(oldDue)
	require.NoError(t, err)
	require.Empty(t, got)

	expiry := sub.ExpiryTime - day
	require.NoError(t, billing.UpdateSubscriptionExpiryTime(sub.ID, expiry))
	got, err = queue.TakeDue(expiry - RenewalLeadTime)
	require.NoError(t, err)
	require.Equal(t, []int64{userID}, got[EmailBatch{TemplateID: "first_renewal", RenewalDay: expiry - expiry%day}])

	require.NoError(t, billing.UpdateSubscriptionExpiryTime(sub.ID, expiry+365*day))
	require.NoError(t, queue.Add(userID, "first_renewal", now-day-RenewalLeadTime))
	require.NoError(t, billing.UpdateSubscriptionExpiryTime(sub.ID, expiry+366*day))
	got, err = queue.TakeDue(expiry + 366*day - RenewalLeadTime)
	require.NoError(t, err)
	require.Empty(t, got)
}
