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

func TestConcurrentOnboardingWorkers(t *testing.T) {
	db := testutil.RequireTestDB(t)
	testutil.ResetTables(t, db)
	t.Cleanup(func() { testutil.ResetTables(t, db) })
	queue := EmailQueueRepository{DB: db}
	var want []int64
	for i := 1; i <= 8; i++ {
		id := testutil.InsertUser(t, db, testutil.UserFixture{Email: fmt.Sprintf("worker%d@example.test", i), CreationTime: 1})
		testutil.InsertSubscription(t, db, testutil.SubscriptionFixture{UserID: id, ProductID: "free", Storage: 1})
		require.NoError(t, queue.Add(id, "check_in_auth", 1))
		want = append(want, id)
	}
	type result struct {
		recipients map[string][]int64
		err        error
	}
	results := make(chan result, 2)
	start := make(chan struct{})
	for range 2 {
		go func() {
			<-start
			recipients, err := queue.TakeDue(1)
			results <- result{recipients, err}
		}()
	}
	close(start)
	var got []int64
	for range 2 {
		r := <-results
		require.NoError(t, r.err)
		got = append(got, r.recipients["check_in_auth"]...)
	}
	require.ElementsMatch(t, want, got)
}
