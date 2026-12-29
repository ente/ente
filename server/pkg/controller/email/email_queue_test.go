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
	"github.com/ente/museum/pkg/controller/lock"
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
		UserRepo:                sender.Users,
		LockController:          &lock.LockController{TaskLockingRepo: &repo.TaskLockRepository{DB: db}, HostName: "test"},
		NotificationHistoryRepo: history,
		EmailQueue:              &repo.EmailQueueRepository{DB: db},
		SubscriptionSender:      sender,
	}
	const now int64 = 20 * onboardingDay
	id := testutil.InsertUser(t, db, testutil.UserFixture{Email: "free@example.test", CreationTime: 1})
	testutil.InsertSubscription(t, db, testutil.SubscriptionFixture{UserID: id, ProductID: "free", Storage: 1})
	_, err = db.Exec(`INSERT INTO email_subscriptions(user_id,email_type,subscribed) VALUES ($1,$2,true)`, id, ente.ProductMailsEmailType)
	require.NoError(t, err)
	viper.Set("internal.silent", true)
	job.EnqueueSignupMails(id, "io.ente.auth.web", now)
	require.Empty(t, transport.messages)
	viper.Set("internal.silent", false)
	job.EnqueueSignupMails(id, "io.ente.auth.web", now)
	require.Len(t, transport.messages, 1)
	require.Equal(t, "Welcome to Ente Auth", transport.messages[0].Subject)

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
	require.Equal(t, "Need a hand with Ente Auth?", transport.messages[1].Subject)
	require.Contains(t, transport.messages[1].HTMLBody, "Ente Auth")
	attempt, err := history.GetLastNotificationTime(id, "check_in_auth")
	require.NoError(t, err)
	require.Positive(t, attempt)

	paidID := testutil.InsertUser(t, db, testutil.UserFixture{Email: "paid@example.test", CreationTime: 1})
	expiry := now + 30*onboardingDay
	testutil.InsertSubscription(t, db, testutil.SubscriptionFixture{
		UserID: paidID, ProductID: "paid", Storage: 1, ExpiryTime: expiry, Attributes: `{"isCancelled":true}`,
	})
	_, err = db.Exec(`INSERT INTO email_subscriptions(user_id,email_type,subscribed) VALUES ($1,$2,true)`, paidID, ente.ProductMailsEmailType)
	require.NoError(t, err)
	payment := ente.Subscription{UserID: paidID, ProductID: "paid", PaymentProvider: ente.Stripe, ExpiryTime: expiry}
	job.EnqueueFirstPaymentMails(payment, now)
	job.EnqueueFirstPaymentMails(payment, now)
	require.Len(t, transport.messages, 3)
	require.Equal(t, SubscriptionUpgradedSubject, transport.messages[2].Subject)

	oldHost := viper.GetString("smtp.host")
	t.Cleanup(func() { viper.Set("smtp.host", oldHost) })
	viper.Set("smtp.host", "")
	_, err = db.Exec(`UPDATE subscriptions SET upgraded_at = $1 WHERE user_id = $2`, time.Now().UnixMicro()-7*onboardingDay-1, paidID)
	require.NoError(t, err)

	for _, tc := range []struct {
		day           int64
		subject, from string
	}{
		{7, CustomerHelloSubject, "vishnu@ente.com"},
		{15, FamilyNudgeSubject, sender.From},
		{27, firstRenewalSubject, sender.From},
	} {
		at := now + tc.day*onboardingDay
		before := len(transport.messages)
		job.SendOnboardingMails(at - 1)
		require.Len(t, transport.messages, before)
		job.SendOnboardingMails(at)
		require.Len(t, transport.messages, before+1)
		msg := transport.messages[before]
		require.Equal(t, "paid@example.test", msg.To)
		require.Equal(t, tc.subject, msg.Subject)
		require.Equal(t, tc.from, msg.From)
		require.Contains(t, msg.HTMLBody, "Unsubscribe")
		if tc.day == 27 {
			require.Equal(t, 2, strings.Count(msg.HTMLBody, "February 20, 1970"))
			require.Contains(t, msg.HTMLBody, "Thank you for being with us.")
		}
	}
	job.EnqueueFirstPaymentMails(payment, now)
	job.SendOnboardingMails(expiry - 1)
	require.Len(t, transport.messages, 6)

	payPalExpiry := time.Now().UnixMicro() + 2*onboardingDay
	_, err = db.Exec(`UPDATE subscriptions SET payment_provider = 'paypal', expiry_time = $2 WHERE user_id = $1`, paidID, payPalExpiry)
	require.NoError(t, err)
	job.EnqueuePayPalPlanEndingMail(paidID, payPalExpiry)
	job.SendOnboardingMails(payPalExpiry - 3*onboardingDay)
	require.Len(t, transport.messages, 7)
	require.Equal(t, payPalPlanEndingSubject, transport.messages[6].Subject)
	require.Contains(t, transport.messages[6].HTMLBody, formatDate(payPalExpiry))
	require.Contains(t, transport.messages[6].HTMLBody, `href="mailto:support@ente.com"`)
	job.EnqueuePayPalPlanEndingMail(paidID, payPalExpiry)
	job.SendOnboardingMails(payPalExpiry - 2*onboardingDay)
	require.Len(t, transport.messages, 7)

	nextExpiry := payPalExpiry + 365*onboardingDay
	job.EnqueuePayPalPlanEndingMail(paidID, payPalExpiry)
	_, err = db.Exec(`UPDATE subscriptions SET expiry_time = $2 WHERE user_id = $1`, paidID, nextExpiry)
	require.NoError(t, err)
	job.EnqueuePayPalPlanEndingMail(paidID, nextExpiry)
	job.SendOnboardingMails(nextExpiry - 3*onboardingDay - 1)
	require.Len(t, transport.messages, 7)
	job.SendOnboardingMails(nextExpiry - 3*onboardingDay)
	require.Len(t, transport.messages, 8)
	require.Contains(t, transport.messages[7].HTMLBody, formatDate(nextExpiry))

	for _, tc := range []struct {
		period string
		days   int64
	}{
		{"month", 30},
		{"year", 365},
	} {
		t.Run(tc.period, func(t *testing.T) {
			userID := testutil.InsertUser(t, db, testutil.UserFixture{Email: tc.period + "@example.test", CreationTime: 1})
			expiry := now + tc.days*onboardingDay
			testutil.InsertSubscription(t, db, testutil.SubscriptionFixture{UserID: userID, ProductID: "paid", Storage: 1, ExpiryTime: expiry})
			_, err := db.Exec(`UPDATE subscriptions SET upgraded_at = $1 WHERE user_id = $2`, now, userID)
			require.NoError(t, err)
			_, err = db.Exec(`INSERT INTO email_subscriptions(user_id,email_type,subscribed) VALUES ($1,$2,true)`, userID, ente.ProductMailsEmailType)
			require.NoError(t, err)
			due := expiry - repo.RenewalLeadTime
			require.NoError(t, job.EmailQueue.Add(userID, firstRenewalTemplateID, due))

			before := len(transport.messages)
			job.SendOnboardingMails(due)
			require.Len(t, transport.messages, before+1)
			require.Contains(t, transport.messages[before].HTMLBody, "Thank you for being with us this past "+tc.period+".")
		})
	}
}
