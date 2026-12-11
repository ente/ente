package repo

import (
	"fmt"
	"testing"

	"github.com/ente/museum/internal/testutil"
	"github.com/stretchr/testify/require"
)

func TestTakeDueOnboardingEmails(t *testing.T) {
	db := testutil.RequireTestDB(t)
	testutil.ResetTables(t, db)
	t.Cleanup(func() { testutil.ResetTables(t, db) })
	queue := EmailQueueRepository{DB: db}
	const now int64 = 1000
	admin := int64(1)
	for _, tc := range []struct {
		id             int64
		email, product string
		family         *int64
		due            int64
	}{
		{1, "check_in_photos", "free", nil, now},
		{2, "check_in_auth", "paid", nil, now},
		{3, "check_in_auth", "free", &admin, now},
		{4, "check_in_locker", "free", nil, now + 1},
		{5, "customer_hello", "paid", nil, now},
		{6, "family_nudge", "paid", nil, now},
	} {
		testutil.InsertUser(t, db, testutil.UserFixture{UserID: tc.id, Email: fmt.Sprintf("user%d@example.test", tc.id), CreationTime: 1, FamilyAdminID: tc.family})
		testutil.InsertSubscription(t, db, testutil.SubscriptionFixture{UserID: tc.id, ProductID: tc.product, Storage: 1, ExpiryTime: now + 1})
		require.NoError(t, queue.Add(tc.id, tc.email, tc.due))
	}
	require.NoError(t, queue.Add(1, "check_in_photos", now+1))
	got, err := queue.TakeDue(now)
	require.NoError(t, err)
	require.Equal(t, map[string][]int64{"check_in_photos": {1}}, got)
	var remaining string
	require.NoError(t, db.QueryRow(`SELECT string_agg(email, ',' ORDER BY email) FROM email_queue`).Scan(&remaining))
	require.Equal(t, "check_in_locker,customer_hello,family_nudge", remaining)
}
