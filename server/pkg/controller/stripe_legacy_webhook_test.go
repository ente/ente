package controller

import (
	"encoding/json"
	"net/http"
	"testing"
	"time"

	"github.com/ente/museum/ente"
	"github.com/spf13/viper"
	"github.com/stretchr/testify/require"
	"github.com/stripe/stripe-go/v87"
	"github.com/stripe/stripe-go/v87/webhook"
)

func TestStripeLegacyWebhookInvoicePaidTopLevelSubscription(t *testing.T) {
	sub := &ente.Subscription{
		ID:                    10,
		UserID:                1001,
		ProductID:             "price_yearly",
		Storage:               50 * 1024 * 1024 * 1024,
		OriginalTransactionID: "sub_legacy_inv",
		ExpiryTime:            1700000000000000,
		PaymentProvider:       ente.Stripe,
		Attributes: ente.SubscriptionAttributes{
			CustomerID:           "cus_1",
			StripeAccountCountry: ente.StripeUS,
		},
	}
	const newPeriodEnd int64 = 1730000000
	stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodGet && r.URL.Path == "/v1/subscriptions/sub_legacy_inv" {
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"id":     "sub_legacy_inv",
				"object": "subscription",
				"status": "active",
				"items": map[string]any{
					"object": "list",
					"data": []map[string]any{
						{
							"id":                 "si_1",
							"current_period_end": newPeriodEnd,
							"price":              map[string]any{"id": "price_yearly"},
						},
					},
				},
			})
			return
		}
		t.Errorf("unexpected Stripe request: %s %s", r.Method, r.URL.String())
		w.WriteHeader(http.StatusInternalServerError)
	})
	billingRepo, dbState := newTestBillingRepo(t, sub)
	ctrl := &StripeController{
		StripeClients: ente.StripeClientPerAccount{ente.StripeUS: stripeClient},
		BillingRepo:   billingRepo,
	}

	rawInvoice, err := json.Marshal(map[string]any{
		"id":           "in_legacy_1",
		"object":       "invoice",
		"subscription": "sub_legacy_inv",
		"customer":     "cus_1",
	})
	require.NoError(t, err)

	err = ctrl.handleWebhookEvent(stripe.Event{
		ID:   "evt_legacy_inv_paid",
		Type: "invoice.paid",
		Data: &stripe.EventData{Raw: rawInvoice},
	}, ente.StripeUS)
	require.NoError(t, err)

	dbState.mu.Lock()
	defer dbState.mu.Unlock()
	require.Equal(t, newPeriodEnd*1000*1000, dbState.subscription.ExpiryTime)
	require.Len(t, dbState.logs, 1)
}

func TestStripeLegacyWebhookSubscriptionUpdatedTopLevelPeriodEnd(t *testing.T) {
	sub := &ente.Subscription{
		ID:                    11,
		UserID:                1002,
		ProductID:             "price_old",
		Storage:               50 * 1024 * 1024 * 1024,
		OriginalTransactionID: "sub_legacy_upd",
		ExpiryTime:            1700000000000000,
		PaymentProvider:       ente.Stripe,
		Attributes: ente.SubscriptionAttributes{
			CustomerID:           "cus_2",
			StripeAccountCountry: ente.StripeUS,
		},
	}
	const newPeriodEnd int64 = 1740000000
	stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodGet && r.URL.Path == "/v1/subscriptions/sub_legacy_upd" {
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"id":                     "sub_legacy_upd",
				"object":                 "subscription",
				"status":                 "active",
				"default_payment_method": map[string]any{"id": "pm_1", "type": "card"},
			})
			return
		}
		t.Errorf("unexpected Stripe request: %s %s", r.Method, r.URL.String())
		w.WriteHeader(http.StatusInternalServerError)
	})
	billingRepo, dbState := newTestBillingRepo(t, sub)
	ctrl := &StripeController{
		StripeClients: ente.StripeClientPerAccount{ente.StripeUS: stripeClient},
		BillingRepo:   billingRepo,
		BillingPlansPerAccount: ente.BillingPlansPerAccount{
			ente.StripeUS: {
				"US": {
					{ID: "200gb_yearly_v4", StripeID: "price_new", Storage: 200 * 1024 * 1024 * 1024},
				},
			},
		},
	}

	rawSub, err := json.Marshal(map[string]any{
		"id":                 "sub_legacy_upd",
		"object":             "subscription",
		"status":             "active",
		"customer":           "cus_2",
		"current_period_end": newPeriodEnd,
		"items": map[string]any{
			"object": "list",
			"data": []map[string]any{
				{
					"id":    "si_1",
					"price": map[string]any{"id": "price_new"},
				},
			},
		},
	})
	require.NoError(t, err)

	err = ctrl.handleWebhookEvent(stripe.Event{
		ID:   "evt_legacy_sub_upd",
		Type: "customer.subscription.updated",
		Data: &stripe.EventData{Raw: rawSub},
	}, ente.StripeUS)
	require.NoError(t, err)

	dbState.mu.Lock()
	defer dbState.mu.Unlock()
	require.Equal(t, "price_new", dbState.subscription.ProductID)
	require.Equal(t, int64(200*1024*1024*1024), dbState.subscription.Storage)
	require.Equal(t, newPeriodEnd*1000*1000, dbState.subscription.ExpiryTime)
	require.Len(t, dbState.logs, 1)
}

func TestStripeLegacyWebhookPaymentIntentFailedTopLevelInvoice(t *testing.T) {
	sub := &ente.Subscription{
		ID:                    12,
		UserID:                1003,
		ProductID:             "price_yearly",
		Storage:               50 * 1024 * 1024 * 1024,
		OriginalTransactionID: "sub_legacy_pi",
		ExpiryTime:            1700000000000000,
		PaymentProvider:       ente.Stripe,
		Attributes: ente.SubscriptionAttributes{
			CustomerID:           "cus_3",
			StripeAccountCountry: ente.StripeUS,
		},
	}
	stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
		switch {
		case r.Method == http.MethodGet && r.URL.Path == "/v1/invoices/in_legacy_pi":
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"id":     "in_legacy_pi",
				"object": "invoice",
				"status": "paid",
				"parent": map[string]any{
					"type": "subscription_details",
					"subscription_details": map[string]any{
						"subscription": "sub_legacy_pi",
					},
				},
			})
		case r.Method == http.MethodGet && r.URL.Path == "/v1/subscriptions/sub_legacy_pi":
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"id":     "sub_legacy_pi",
				"object": "subscription",
				"status": "active",
				"items": map[string]any{
					"object": "list",
					"data": []map[string]any{
						{
							"id":    "si_1",
							"price": map[string]any{"id": "price_yearly"},
						},
					},
				},
			})
		default:
			t.Errorf("unexpected Stripe request: %s %s", r.Method, r.URL.String())
			w.WriteHeader(http.StatusInternalServerError)
		}
	})
	billingRepo, dbState := newTestBillingRepo(t, sub)
	ctrl := &StripeController{
		StripeClients: ente.StripeClientPerAccount{ente.StripeUS: stripeClient},
		BillingRepo:   billingRepo,
	}

	rawPI, err := json.Marshal(map[string]any{
		"id":      "pi_legacy_1",
		"object":  "payment_intent",
		"invoice": "in_legacy_pi",
		"last_payment_error": map[string]any{
			"payment_method": map[string]any{
				"type": "sepa_debit",
			},
		},
	})
	require.NoError(t, err)

	err = ctrl.handleWebhookEvent(stripe.Event{
		ID:   "evt_legacy_pi_fail",
		Type: "payment_intent.payment_failed",
		Data: &stripe.EventData{Raw: rawPI},
	}, ente.StripeUS)
	require.NoError(t, err)

	dbState.mu.Lock()
	defer dbState.mu.Unlock()
	require.False(t, dbState.subscription.Attributes.IsCancelled)
	require.Len(t, dbState.logs, 1)
}

func TestStripeWebhookAcceptsMismatchedAPIVersion(t *testing.T) {
	const (
		usSecret = "whsec_us_test"
		inSecret = "whsec_in_test"
	)
	prevUS := viper.GetString("stripe.us.webhook-secret")
	prevIN := viper.GetString("stripe.in.webhook-secret")
	t.Cleanup(func() {
		viper.Set("stripe.us.webhook-secret", prevUS)
		viper.Set("stripe.in.webhook-secret", prevIN)
	})
	viper.Set("stripe.us.webhook-secret", usSecret)
	viper.Set("stripe.in.webhook-secret", inSecret)

	for _, tc := range []struct {
		name         string
		country      ente.StripeAccountCountry
		secret       string
		userID       int64
		subID        string
		customerID   string
		newPeriodEnd int64
		handle       func(*StripeController, []byte, string) error
	}{
		{
			name:         "US",
			country:      ente.StripeUS,
			secret:       usSecret,
			userID:       1010,
			subID:        "sub_legacy_signed_us",
			customerID:   "cus_legacy_us",
			newPeriodEnd: 1731000000,
			handle:       (*StripeController).HandleUSNotification,
		},
		{
			name:         "IN",
			country:      ente.StripeIN,
			secret:       inSecret,
			userID:       1011,
			subID:        "sub_legacy_signed_in",
			customerID:   "cus_legacy_in",
			newPeriodEnd: 1732000000,
			handle:       (*StripeController).HandleINNotification,
		},
	} {
		t.Run(tc.name, func(t *testing.T) {
			sub := &ente.Subscription{
				ID:                    20,
				UserID:                tc.userID,
				ProductID:             "price_yearly",
				Storage:               50 * 1024 * 1024 * 1024,
				OriginalTransactionID: tc.subID,
				ExpiryTime:            1700000000000000,
				PaymentProvider:       ente.Stripe,
				Attributes: ente.SubscriptionAttributes{
					CustomerID:           tc.customerID,
					StripeAccountCountry: tc.country,
				},
			}
			retrieved := false
			stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
				if r.Method == http.MethodGet && r.URL.Path == "/v1/subscriptions/"+tc.subID {
					retrieved = true
					writeJSONResponse(t, w, http.StatusOK, map[string]any{
						"id":     tc.subID,
						"object": "subscription",
						"status": "active",
						"items": map[string]any{
							"object": "list",
							"data": []map[string]any{
								{
									"id":                 "si_1",
									"current_period_end": tc.newPeriodEnd,
									"price":              map[string]any{"id": "price_yearly"},
								},
							},
						},
					})
					return
				}
				t.Errorf("unexpected Stripe request: %s %s", r.Method, r.URL.String())
				w.WriteHeader(http.StatusInternalServerError)
			})
			billingRepo, dbState := newTestBillingRepo(t, sub)
			ctrl := &StripeController{
				StripeClients: ente.StripeClientPerAccount{tc.country: stripeClient},
				BillingRepo:   billingRepo,
			}

			payload, err := json.Marshal(map[string]any{
				"id":          "evt_old_ver",
				"object":      "event",
				"api_version": "2020-08-27",
				"type":        "invoice.paid",
				"data": map[string]any{
					"object": map[string]any{
						"id":           "in_legacy_signed",
						"object":       "invoice",
						"subscription": tc.subID,
						"customer":     tc.customerID,
					},
				},
			})
			require.NoError(t, err)

			signed := webhook.GenerateTestSignedPayload(&webhook.UnsignedPayload{
				Payload:   payload,
				Secret:    tc.secret,
				Timestamp: time.Now(),
			})
			require.NoError(t, tc.handle(ctrl, signed.Payload, signed.Header))
			require.True(t, retrieved)

			dbState.mu.Lock()
			defer dbState.mu.Unlock()
			require.Equal(t, tc.newPeriodEnd*1000*1000, dbState.subscription.ExpiryTime)
			require.Len(t, dbState.logs, 1)
		})
	}
}
