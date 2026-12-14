package email

import (
	"encoding/json"
	"io"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/internal/testutil"
	"github.com/ente/museum/pkg/external/postmark"
	"github.com/ente/museum/pkg/repo"
	emailutil "github.com/ente/museum/pkg/utils/email"
	"github.com/spf13/viper"
	"github.com/stretchr/testify/require"
)

type onboardingTransport struct {
	messages []postmark.Message
}

func (tr *onboardingTransport) RoundTrip(req *http.Request) (*http.Response, error) {
	var batch []postmark.Message
	if err := json.NewDecoder(req.Body).Decode(&batch); err != nil {
		return nil, err
	}
	tr.messages = append(tr.messages, batch...)
	return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(strings.NewReader(`[{"ErrorCode":0}]`))}, nil
}

func TestSendOnboardingMails(t *testing.T) {
	testutil.WithServerRoot(t)
	db := testutil.RequireTestDB(t)
	testutil.ResetTables(t, db)
	t.Cleanup(func() { testutil.ResetTables(t, db) })
	oldTransport := http.DefaultTransport
	transport := &onboardingTransport{}
	http.DefaultTransport = transport
	t.Cleanup(func() { http.DefaultTransport = oldTransport })
	oldSilent := viper.GetBool("internal.silent")
	t.Cleanup(func() { viper.Set("internal.silent", oldSilent) })

	links, err := emailutil.NewUnsubscribeLinks("https://museum.example.test", []string{strings.Repeat("a", 32)})
	require.NoError(t, err)

	history := &repo.NotificationHistoryRepository{DB: db}
	sender := &SubscriptionSender{
		Subscriptions:       &repo.EmailSubscriptionRepository{DB: db},
		Users:               &repo.UserRepository{DB: db, SecretEncryptionKey: testutil.SecretEncryptionKey()},
		NotificationHistory: history,
		Links:               links,
		Postmark:            postmark.Client{ServerToken: "test-token"},
		From:                "team@example.test",
		Streams:             map[ente.EmailType]string{ente.ProductMailsEmailType: "product-mails"},
	}
	job := &EmailNotificationController{
		EmailQueue:         &repo.EmailQueueRepository{DB: db},
		SubscriptionSender: sender,
	}
	viper.Set("internal.silent", false)
	const now int64 = 20 * onboardingDay
	id := testutil.InsertUser(t, db, testutil.UserFixture{Email: "free@example.test", CreationTime: 1})
	testutil.InsertSubscription(t, db, testutil.SubscriptionFixture{UserID: id, ProductID: "free", Storage: 1})
	_, err = db.Exec(`INSERT INTO email_subscriptions(user_id,email_type,subscribed) VALUES ($1,$2,true)`, id, ente.ProductMailsEmailType)
	require.NoError(t, err)
	job.EnqueueSignupMails(id, "io.ente.auth.web", now)
	require.Len(t, transport.messages, 1)
	require.Equal(t, "Welcome to Ente Auth", transport.messages[0].Subject)

	paidID := testutil.InsertUser(t, db, testutil.UserFixture{Email: "paid@example.test", CreationTime: 1})
	expiry := now + 30*onboardingDay
	testutil.InsertSubscription(t, db, testutil.SubscriptionFixture{
		UserID: paidID, ProductID: "paid", Storage: 1, ExpiryTime: expiry, Attributes: `{"isCancelled":true}`,
	})
	_, err = db.Exec(`INSERT INTO email_subscriptions(user_id,email_type,subscribed) VALUES ($1,$2,true)`, paidID, ente.ProductMailsEmailType)
	require.NoError(t, err)
	job.EnqueueFirstPaymentMails(ente.Subscription{UserID: paidID, PaymentProvider: ente.Stripe, ExpiryTime: expiry}, now)

	due := now + 4*onboardingDay
	job.SendOnboardingMails(due - 1)
	require.Len(t, transport.messages, 1)

	_, err = db.Exec(`
		WITH ineligible AS (
			INSERT INTO users (creation_time) SELECT 1 FROM generate_series(1, 1000) RETURNING user_id
		)
		INSERT INTO email_queue (user_id, email, available_at)
		SELECT user_id, 'check_in_auth', $1 FROM ineligible`, due-1)
	require.NoError(t, err)
	job.SendOnboardingMails(due)
	require.Len(t, transport.messages, 1)
	var remaining int
	require.NoError(t, db.QueryRow(`SELECT count(*) FROM email_queue WHERE available_at <= $1`, due).Scan(&remaining))
	require.Equal(t, 1, remaining)

	job.SendOnboardingMails(due)
	require.Len(t, transport.messages, 2)
	require.NoError(t, job.EmailQueue.Add(id, "check_in_auth", due))
	job.SendOnboardingMails(due)
	require.Len(t, transport.messages, 2)
	require.Equal(t, "free@example.test", transport.messages[1].To)
	require.Equal(t, checkInSubject, transport.messages[1].Subject)
	require.Contains(t, transport.messages[1].HTMLBody, "Ente Auth")
	attempt, err := history.GetLastNotificationTime(id, "check_in_auth")
	require.NoError(t, err)
	require.Positive(t, attempt)

	for _, tc := range []struct {
		day int64
		id  string
	}{
		{7, CustomerHelloTemplateID},
		{15, FamilyNudgeTemplateID},
	} {
		at := now + tc.day*onboardingDay
		early, err := job.EmailQueue.TakeDue(at - 1)
		require.NoError(t, err)
		require.Empty(t, early)
		due, err := job.EmailQueue.TakeDue(at)
		require.NoError(t, err)
		require.Equal(t, map[string][]int64{tc.id: {paidID}}, due)
	}

	renewalDue := expiry - 3*onboardingDay
	job.SendOnboardingMails(renewalDue - 1)
	require.Len(t, transport.messages, 2)
	job.SendOnboardingMails(renewalDue)
	require.Len(t, transport.messages, 3)
	require.Equal(t, "paid@example.test", transport.messages[2].To)
	require.Equal(t, firstRenewalSubject, transport.messages[2].Subject)
	require.NoError(t, job.EmailQueue.Add(paidID, "first_renewal", renewalDue))
	job.SendOnboardingMails(renewalDue)
	require.Len(t, transport.messages, 3)

	payPalExpiry := time.Now().UnixMicro() + 2*onboardingDay
	_, err = db.Exec(`UPDATE subscriptions SET payment_provider = 'paypal', expiry_time = $2 WHERE user_id = $1`, paidID, payPalExpiry)
	require.NoError(t, err)
	job.EnqueuePayPalPlanEndingMail(paidID)
	job.SendOnboardingMails(payPalExpiry - 3*onboardingDay)
	require.Len(t, transport.messages, 4)
	require.Equal(t, payPalPlanEndingSubject, transport.messages[3].Subject)
	require.Contains(t, transport.messages[3].HTMLBody, "PayPal")
	job.EnqueuePayPalPlanEndingMail(paidID)
	job.SendOnboardingMails(payPalExpiry - 2*onboardingDay)
	require.Len(t, transport.messages, 4)

	nextExpiry := payPalExpiry + 365*onboardingDay
	job.EnqueuePayPalPlanEndingMail(paidID)
	_, err = db.Exec(`UPDATE subscriptions SET expiry_time = $2 WHERE user_id = $1`, paidID, nextExpiry)
	require.NoError(t, err)
	job.EnqueuePayPalPlanEndingMail(paidID)
	job.SendOnboardingMails(nextExpiry - 3*onboardingDay - 1)
	require.Len(t, transport.messages, 4)
	job.SendOnboardingMails(nextExpiry - 3*onboardingDay)
	require.Len(t, transport.messages, 5)
}
