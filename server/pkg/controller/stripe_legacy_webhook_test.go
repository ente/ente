package controller

import (
	"encoding/json"
	"net/http"
	"testing"

	"github.com/ente/museum/ente"
	"github.com/stretchr/testify/require"
	"github.com/stripe/stripe-go/v87"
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
