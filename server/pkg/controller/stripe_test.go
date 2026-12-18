package controller

import (
	"context"
	"database/sql"
	"database/sql/driver"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/pkg/repo"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"github.com/stripe/stripe-go/v72"
	"github.com/stripe/stripe-go/v72/client"
)

type stubStripeLogEntry struct {
	UserID          int64
	PaymentProvider string
	Notification    []byte
	Verification    []byte
}

type stubBillingDBState struct {
	mu              sync.Mutex
	subscription    *ente.Subscription
	logs            []stubStripeLogEntry
	cancelUpdates   int
	cancelUpdateErr error
	onQuery         func(*stubBillingDBState)
}

type stubBillingConnector struct {
	state *stubBillingDBState
}

func (c *stubBillingConnector) Connect(context.Context) (driver.Conn, error) {
	return &stubBillingConn{state: c.state}, nil
}

func (c *stubBillingConnector) Driver() driver.Driver {
	return nil
}

type stubBillingConn struct {
	state *stubBillingDBState
}

func (c *stubBillingConn) Prepare(string) (driver.Stmt, error) { return nil, nil }
func (c *stubBillingConn) Close() error                        { return nil }
func (c *stubBillingConn) Begin() (driver.Tx, error)           { return nil, nil }

func (c *stubBillingConn) QueryContext(_ context.Context, query string, args []driver.NamedValue) (driver.Rows, error) {
	c.state.mu.Lock()
	defer c.state.mu.Unlock()

	sub := c.state.subscription
	if sub == nil {
		return &stubBillingRows{}, nil
	}

	if strings.Contains(query, "original_transaction_id = $1 AND payment_provider = $2") {
		txnID, _ := args[0].Value.(string)
		provider, _ := args[1].Value.(string)
		if sub.OriginalTransactionID != txnID || string(sub.PaymentProvider) != provider {
			return &stubBillingRows{}, nil
		}
	} else if strings.Contains(query, "WHERE user_id = $1") {
		userID, _ := args[0].Value.(int64)
		if sub.UserID != userID {
			return &stubBillingRows{}, nil
		}
	} else {
		return &stubBillingRows{}, nil
	}

	attrBytes, err := json.Marshal(sub.Attributes)
	if err != nil {
		return nil, err
	}
	rows := &stubBillingRows{
		rows: [][]driver.Value{{
			sub.ID,
			sub.UserID,
			sub.ProductID,
			sub.Storage,
			sub.OriginalTransactionID,
			sub.ExpiryTime,
			string(sub.PaymentProvider),
			attrBytes,
		}},
	}
	if c.state.onQuery != nil {
		c.state.onQuery(c.state)
	}
	return rows, nil
}

func (c *stubBillingConn) ExecContext(_ context.Context, query string, args []driver.NamedValue) (driver.Result, error) {
	if strings.Contains(query, "UPDATE subscriptions SET attributes") {
		c.state.mu.Lock()
		defer c.state.mu.Unlock()

		if c.state.cancelUpdateErr != nil {
			return nil, c.state.cancelUpdateErr
		}
		c.state.cancelUpdates++
		status, _ := args[0].Value.(bool)
		txnID, _ := args[1].Value.(string)
		provider, _ := args[2].Value.(string)
		if c.state.subscription != nil && c.state.subscription.OriginalTransactionID == txnID && string(c.state.subscription.PaymentProvider) == provider {
			c.state.subscription.Attributes.IsCancelled = status
			return driver.RowsAffected(1), nil
		}
		return driver.RowsAffected(0), nil
	}
	if strings.Contains(query, "INSERT INTO subscription_logs") {
		c.state.mu.Lock()
		defer c.state.mu.Unlock()

		userID, _ := args[0].Value.(int64)
		provider, _ := args[1].Value.(string)
		notification, _ := args[2].Value.([]byte)
		verification, _ := args[3].Value.([]byte)
		c.state.logs = append(c.state.logs, stubStripeLogEntry{
			UserID:          userID,
			PaymentProvider: provider,
			Notification:    append([]byte(nil), notification...),
			Verification:    append([]byte(nil), verification...),
		})
	}
	return driver.RowsAffected(1), nil
}

type stubBillingRows struct {
	rows [][]driver.Value
	idx  int
}

func (r *stubBillingRows) Columns() []string {
	return []string{
		"subscription_id",
		"user_id",
		"product_id",
		"storage",
		"original_transaction_id",
		"expiry_time",
		"payment_provider",
		"attributes",
	}
}

func (r *stubBillingRows) Close() error { return nil }

func (r *stubBillingRows) Next(dest []driver.Value) error {
	if r.idx >= len(r.rows) {
		return io.EOF
	}
	copy(dest, r.rows[r.idx])
	r.idx++
	return nil
}

func newTestStripeClient(t *testing.T, handler http.HandlerFunc) *client.API {
	t.Helper()
	server := httptest.NewServer(handler)
	t.Cleanup(server.Close)

	backend := stripe.GetBackendWithConfig(stripe.APIBackend, &stripe.BackendConfig{
		URL:               stripe.String(server.URL),
		HTTPClient:        server.Client(),
		MaxNetworkRetries: stripe.Int64(0),
	})
	api := &client.API{}
	api.Init("sk_test", &stripe.Backends{API: backend})
	return api
}

func newTestBillingRepo(t *testing.T, sub *ente.Subscription) (*repo.BillingRepository, *stubBillingDBState) {
	t.Helper()
	state := &stubBillingDBState{subscription: sub}
	db := sql.OpenDB(&stubBillingConnector{state: state})
	t.Cleanup(func() { _ = db.Close() })
	return &repo.BillingRepository{DB: db}, state
}

func writeJSONResponse(t *testing.T, w http.ResponseWriter, statusCode int, body any) {
	t.Helper()
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(statusCode)
	assert.NoError(t, json.NewEncoder(w).Encode(body))
}

func TestStripeCustomerSubscriptionDeletedVoidsUnpaidInvoices(t *testing.T) {
	sub := &ente.Subscription{
		ID:                    110143,
		UserID:                1580559962495136,
		ProductID:             "price_yearly",
		Storage:               53687091200,
		OriginalTransactionID: "sub_deleted_1",
		ExpiryTime:            1794661427000000,
		PaymentProvider:       ente.Stripe,
		Attributes: ente.SubscriptionAttributes{
			CustomerID:           "cus_1",
			StripeAccountCountry: ente.StripeUS,
		},
	}

	var mu sync.Mutex
	var listStatuses []string
	var voidedIDs []string

	stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
		switch {
		case r.Method == http.MethodGet && r.URL.Path == "/v1/invoices":
			assert.Equal(t, "sub_deleted_1", r.URL.Query().Get("subscription"))
			status := r.URL.Query().Get("status")
			mu.Lock()
			listStatuses = append(listStatuses, status)
			mu.Unlock()
			switch status {
			case "open":
				writeJSONResponse(t, w, http.StatusOK, map[string]any{
					"object":   "list",
					"has_more": false,
					"data": []map[string]any{
						{"id": "in_open_1", "object": "invoice", "status": "open"},
					},
				})
			case "uncollectible":
				writeJSONResponse(t, w, http.StatusOK, map[string]any{
					"object":   "list",
					"has_more": false,
					"data": []map[string]any{
						{"id": "in_uncollectible_1", "object": "invoice", "status": "uncollectible"},
					},
				})
			default:
				t.Errorf("unexpected invoice status query: %s", status)
				w.WriteHeader(http.StatusBadRequest)
				return
			}
		case r.Method == http.MethodPost && strings.HasPrefix(r.URL.Path, "/v1/invoices/") && strings.HasSuffix(r.URL.Path, "/void"):
			invoiceID := strings.TrimSuffix(strings.TrimPrefix(r.URL.Path, "/v1/invoices/"), "/void")
			mu.Lock()
			voidedIDs = append(voidedIDs, invoiceID)
			mu.Unlock()
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"id":     invoiceID,
				"object": "invoice",
				"status": "void",
			})
		default:
			t.Errorf("unexpected Stripe request: %s %s", r.Method, r.URL.String())
			w.WriteHeader(http.StatusInternalServerError)
			return
		}
	})

	billingRepo, dbState := newTestBillingRepo(t, sub)
	ctrl := &StripeController{
		StripeClients: ente.StripeClientPerAccount{ente.StripeUS: stripeClient},
		BillingRepo:   billingRepo,
	}

	rawSub, err := json.Marshal(map[string]any{
		"id":     "sub_deleted_1",
		"object": "subscription",
		"status": "canceled",
	})
	require.NoError(t, err)

	err = ctrl.handleWebhookEvent(stripe.Event{
		ID:   "evt_deleted_1",
		Type: "customer.subscription.deleted",
		Data: &stripe.EventData{Raw: rawSub},
	}, ente.StripeUS)
	require.NoError(t, err)

	require.Equal(t, []string{"open", "uncollectible"}, listStatuses)
	require.Equal(t, []string{"in_open_1", "in_uncollectible_1"}, voidedIDs)

	dbState.mu.Lock()
	defer dbState.mu.Unlock()
	require.Len(t, dbState.logs, 1)
	require.Equal(t, sub.UserID, dbState.logs[0].UserID)
	require.Equal(t, string(ente.Stripe), dbState.logs[0].PaymentProvider)
	require.True(t, dbState.subscription.Attributes.IsCancelled)
	require.Equal(t, 1, dbState.cancelUpdates)
}

func TestStripeCustomerSubscriptionDeletedDoesNotCancelReplacedSubscription(t *testing.T) {
	oldSub := &ente.Subscription{
		ID:                    110143,
		UserID:                1580559962495136,
		ProductID:             "price_yearly",
		Storage:               53687091200,
		OriginalTransactionID: "sub_deleted_race",
		ExpiryTime:            1,
		PaymentProvider:       ente.Stripe,
		Attributes: ente.SubscriptionAttributes{
			CustomerID:           "cus_1",
			StripeAccountCountry: ente.StripeUS,
		},
	}

	stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
		switch {
		case r.Method == http.MethodGet && r.URL.Path == "/v1/invoices":
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"object":   "list",
				"has_more": false,
				"data":     []map[string]any{},
			})
		default:
			t.Errorf("unexpected Stripe request: %s %s", r.Method, r.URL.String())
			w.WriteHeader(http.StatusInternalServerError)
			return
		}
	})

	billingRepo, dbState := newTestBillingRepo(t, oldSub)
	dbState.onQuery = func(state *stubBillingDBState) {
		state.subscription = &ente.Subscription{
			ID:                    110143,
			UserID:                1580559962495136,
			ProductID:             "price_yearly",
			Storage:               53687091200,
			OriginalTransactionID: "sub_replacement",
			ExpiryTime:            2,
			PaymentProvider:       ente.Stripe,
			Attributes: ente.SubscriptionAttributes{
				CustomerID:           "cus_1",
				IsCancelled:          false,
				StripeAccountCountry: ente.StripeUS,
			},
		}
	}

	ctrl := &StripeController{
		StripeClients: ente.StripeClientPerAccount{ente.StripeUS: stripeClient},
		BillingRepo:   billingRepo,
	}

	rawSub, err := json.Marshal(map[string]any{
		"id":     "sub_deleted_race",
		"object": "subscription",
		"status": "canceled",
	})
	require.NoError(t, err)

	err = ctrl.handleWebhookEvent(stripe.Event{
		ID:   "evt_deleted_concurrent",
		Type: "customer.subscription.deleted",
		Data: &stripe.EventData{Raw: rawSub},
	}, ente.StripeUS)
	require.NoError(t, err)

	dbState.mu.Lock()
	defer dbState.mu.Unlock()
	require.Equal(t, 1, dbState.cancelUpdates)
	require.Equal(t, "sub_replacement", dbState.subscription.OriginalTransactionID)
	require.False(t, dbState.subscription.Attributes.IsCancelled)
	require.Len(t, dbState.logs, 1)
}

func TestStripeCustomerSubscriptionDeletedPropagatesCancelStatusUpdateError(t *testing.T) {
	sub := &ente.Subscription{
		ID:                    110143,
		UserID:                1580559962495136,
		ProductID:             "price_yearly",
		Storage:               53687091200,
		OriginalTransactionID: "sub_cancel_db_fail",
		ExpiryTime:            1,
		PaymentProvider:       ente.Stripe,
	}

	stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodGet && r.URL.Path == "/v1/invoices" {
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"object":   "list",
				"has_more": false,
				"data":     []map[string]any{},
			})
			return
		}
		t.Errorf("unexpected Stripe request: %s %s", r.Method, r.URL.String())
		w.WriteHeader(http.StatusInternalServerError)
	})

	billingRepo, dbState := newTestBillingRepo(t, sub)
	dbState.cancelUpdateErr = errors.New("db error")
	ctrl := &StripeController{
		StripeClients: ente.StripeClientPerAccount{ente.StripeUS: stripeClient},
		BillingRepo:   billingRepo,
	}

	rawSub, err := json.Marshal(map[string]any{
		"id":     "sub_cancel_db_fail",
		"object": "subscription",
		"status": "canceled",
	})
	require.NoError(t, err)

	err = ctrl.handleWebhookEvent(stripe.Event{
		ID:   "evt_deleted_db_fail",
		Type: "customer.subscription.deleted",
		Data: &stripe.EventData{Raw: rawSub},
	}, ente.StripeUS)
	require.Error(t, err)

	dbState.mu.Lock()
	defer dbState.mu.Unlock()
	require.Empty(t, dbState.logs)
}

func TestStripeCustomerSubscriptionDeletedUnknownSubscriptionStillVoidsInvoices(t *testing.T) {
	var voidedIDs []string

	stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
		switch {
		case r.Method == http.MethodGet && r.URL.Path == "/v1/invoices":
			status := r.URL.Query().Get("status")
			if status == "open" {
				writeJSONResponse(t, w, http.StatusOK, map[string]any{
					"object":   "list",
					"has_more": false,
					"data": []map[string]any{
						{"id": "in_orphan_open", "object": "invoice", "status": "open"},
					},
				})
				return
			}
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"object":   "list",
				"has_more": false,
				"data":     []map[string]any{},
			})
		case r.Method == http.MethodPost && r.URL.Path == "/v1/invoices/in_orphan_open/void":
			voidedIDs = append(voidedIDs, "in_orphan_open")
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"id":     "in_orphan_open",
				"object": "invoice",
				"status": "void",
			})
		default:
			t.Errorf("unexpected Stripe request: %s %s", r.Method, r.URL.String())
			w.WriteHeader(http.StatusInternalServerError)
			return
		}
	})

	replacementSub := &ente.Subscription{
		ID:                    110143,
		UserID:                1580559962495136,
		ProductID:             "price_yearly",
		OriginalTransactionID: "sub_replacement",
		PaymentProvider:       ente.Stripe,
	}
	billingRepo, dbState := newTestBillingRepo(t, replacementSub)
	ctrl := &StripeController{
		StripeClients: ente.StripeClientPerAccount{ente.StripeUS: stripeClient},
		BillingRepo:   billingRepo,
	}

	rawSub, err := json.Marshal(map[string]any{
		"id":     "sub_old_canceled",
		"object": "subscription",
		"status": "canceled",
	})
	require.NoError(t, err)

	err = ctrl.handleWebhookEvent(stripe.Event{
		ID:   "evt_deleted_orphan",
		Type: "customer.subscription.deleted",
		Data: &stripe.EventData{Raw: rawSub},
	}, ente.StripeUS)
	require.NoError(t, err)
	require.Equal(t, []string{"in_orphan_open"}, voidedIDs)

	dbState.mu.Lock()
	defer dbState.mu.Unlock()
	require.Empty(t, dbState.logs)
	require.False(t, dbState.subscription.Attributes.IsCancelled)
	require.Equal(t, 0, dbState.cancelUpdates)
}

func TestStripeCustomerSubscriptionDeletedHandlesAlreadySettledInvoiceRace(t *testing.T) {
	var refreshed bool

	stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
		switch {
		case r.Method == http.MethodGet && r.URL.Path == "/v1/invoices":
			if r.URL.Query().Get("status") == "open" {
				writeJSONResponse(t, w, http.StatusOK, map[string]any{
					"object":   "list",
					"has_more": false,
					"data": []map[string]any{
						{"id": "in_race_1", "object": "invoice", "status": "open"},
					},
				})
				return
			}
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"object":   "list",
				"has_more": false,
				"data":     []map[string]any{},
			})
		case r.Method == http.MethodPost && r.URL.Path == "/v1/invoices/in_race_1/void":
			writeJSONResponse(t, w, http.StatusBadRequest, map[string]any{
				"error": map[string]any{
					"type":    "invalid_request_error",
					"message": "Invoice is already paid or void",
				},
			})
		case r.Method == http.MethodGet && r.URL.Path == "/v1/invoices/in_race_1":
			refreshed = true
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"id":     "in_race_1",
				"object": "invoice",
				"status": "void",
			})
		default:
			t.Errorf("unexpected Stripe request: %s %s", r.Method, r.URL.String())
			w.WriteHeader(http.StatusInternalServerError)
			return
		}
	})

	sub := &ente.Subscription{
		ID:                    1,
		UserID:                42,
		OriginalTransactionID: "sub_race",
		PaymentProvider:       ente.Stripe,
	}
	billingRepo, dbState := newTestBillingRepo(t, sub)
	ctrl := &StripeController{
		StripeClients: ente.StripeClientPerAccount{ente.StripeUS: stripeClient},
		BillingRepo:   billingRepo,
	}

	rawSub, err := json.Marshal(map[string]any{
		"id":     "sub_race",
		"object": "subscription",
		"status": "canceled",
	})
	require.NoError(t, err)

	err = ctrl.handleWebhookEvent(stripe.Event{
		ID:   "evt_deleted_race",
		Type: "customer.subscription.deleted",
		Data: &stripe.EventData{Raw: rawSub},
	}, ente.StripeUS)
	require.NoError(t, err)
	require.True(t, refreshed)

	dbState.mu.Lock()
	defer dbState.mu.Unlock()
	require.Len(t, dbState.logs, 1)
}

func TestStripeCustomerSubscriptionDeletedPropagatesStripeError(t *testing.T) {
	stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
		switch {
		case r.Method == http.MethodGet && r.URL.Path == "/v1/invoices":
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"object":   "list",
				"has_more": false,
				"data": []map[string]any{
					{"id": "in_fail_1", "object": "invoice", "status": "open"},
				},
			})
		case r.Method == http.MethodPost && r.URL.Path == "/v1/invoices/in_fail_1/void":
			writeJSONResponse(t, w, http.StatusInternalServerError, map[string]any{
				"error": map[string]any{
					"type":    "api_error",
					"message": "Stripe temporary failure",
				},
			})
		default:
			t.Errorf("unexpected Stripe request: %s %s", r.Method, r.URL.String())
			w.WriteHeader(http.StatusInternalServerError)
			return
		}
	})

	sub := &ente.Subscription{
		ID:                    1,
		UserID:                42,
		OriginalTransactionID: "sub_fail",
		PaymentProvider:       ente.Stripe,
	}
	billingRepo, dbState := newTestBillingRepo(t, sub)
	ctrl := &StripeController{
		StripeClients: ente.StripeClientPerAccount{ente.StripeUS: stripeClient},
		BillingRepo:   billingRepo,
	}

	rawSub, err := json.Marshal(map[string]any{
		"id":     "sub_fail",
		"object": "subscription",
		"status": "canceled",
	})
	require.NoError(t, err)

	err = ctrl.handleWebhookEvent(stripe.Event{
		ID:   "evt_deleted_fail",
		Type: "customer.subscription.deleted",
		Data: &stripe.EventData{Raw: rawSub},
	}, ente.StripeUS)
	require.Error(t, err)

	dbState.mu.Lock()
	defer dbState.mu.Unlock()
	require.Empty(t, dbState.logs)
}

func TestStripeCustomerSubscriptionDeletedPropagatesInvoiceListResourceMissingError(t *testing.T) {
	stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodGet && r.URL.Path == "/v1/invoices" {
			writeJSONResponse(t, w, http.StatusNotFound, map[string]any{
				"error": map[string]any{
					"type":    "invalid_request_error",
					"code":    "resource_missing",
					"message": "No such subscription: 'sub_missing'",
				},
			})
			return
		}
		t.Errorf("unexpected Stripe request: %s %s", r.Method, r.URL.String())
		w.WriteHeader(http.StatusInternalServerError)
	})

	sub := &ente.Subscription{
		ID:                    1,
		UserID:                42,
		OriginalTransactionID: "sub_missing",
		PaymentProvider:       ente.Stripe,
	}
	billingRepo, dbState := newTestBillingRepo(t, sub)
	ctrl := &StripeController{
		StripeClients: ente.StripeClientPerAccount{ente.StripeUS: stripeClient},
		BillingRepo:   billingRepo,
	}

	rawSub, err := json.Marshal(map[string]any{
		"id":     "sub_missing",
		"object": "subscription",
		"status": "canceled",
	})
	require.NoError(t, err)

	err = ctrl.handleWebhookEvent(stripe.Event{
		ID:   "evt_deleted_missing",
		Type: "customer.subscription.deleted",
		Data: &stripe.EventData{Raw: rawSub},
	}, ente.StripeUS)
	require.Error(t, err)

	dbState.mu.Lock()
	defer dbState.mu.Unlock()
	require.Empty(t, dbState.logs)
	require.False(t, dbState.subscription.Attributes.IsCancelled)
	require.Equal(t, 0, dbState.cancelUpdates)
}

func TestStripeCustomerSubscriptionDeletedIgnoresNonCanceledStatus(t *testing.T) {
	var stripeCalled bool

	stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
		stripeCalled = true
		w.WriteHeader(http.StatusInternalServerError)
	})

	sub := &ente.Subscription{
		ID:                    1,
		UserID:                42,
		OriginalTransactionID: "sub_active",
		PaymentProvider:       ente.Stripe,
	}
	billingRepo, dbState := newTestBillingRepo(t, sub)
	ctrl := &StripeController{
		StripeClients: ente.StripeClientPerAccount{ente.StripeUS: stripeClient},
		BillingRepo:   billingRepo,
	}

	rawSub, err := json.Marshal(map[string]any{
		"id":     "sub_active",
		"object": "subscription",
		"status": "active",
	})
	require.NoError(t, err)

	err = ctrl.handleWebhookEvent(stripe.Event{
		ID:   "evt_deleted_non_canceled",
		Type: "customer.subscription.deleted",
		Data: &stripe.EventData{Raw: rawSub},
	}, ente.StripeUS)
	require.NoError(t, err)
	require.False(t, stripeCalled)

	dbState.mu.Lock()
	defer dbState.mu.Unlock()
	require.Empty(t, dbState.logs)
}

func TestStripeGetCheckoutSessionVoidsOpenLatestInvoiceOnCanceledSubscription(t *testing.T) {
	sub := &ente.Subscription{
		ID:                    110143,
		UserID:                1580559962495136,
		ProductID:             "price_yearly",
		Storage:               53687091200,
		OriginalTransactionID: "sub_canceled_open",
		ExpiryTime:            1,
		PaymentProvider:       ente.Stripe,
		Attributes: ente.SubscriptionAttributes{
			CustomerID:           "cus_1",
			StripeAccountCountry: ente.StripeUS,
		},
	}

	var calls []string
	var voidedIDs []string

	stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
		calls = append(calls, r.Method+" "+r.URL.Path)
		switch {
		case r.Method == http.MethodGet && r.URL.Path == "/v1/subscriptions/sub_canceled_open":
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"id":     "sub_canceled_open",
				"object": "subscription",
				"status": "canceled",
				"latest_invoice": map[string]any{
					"id":     "in_open_stale",
					"object": "invoice",
					"status": "open",
				},
			})
		case r.Method == http.MethodGet && r.URL.Path == "/v1/invoices":
			assert.Equal(t, "sub_canceled_open", r.URL.Query().Get("subscription"))
			if r.URL.Query().Get("status") == "open" {
				writeJSONResponse(t, w, http.StatusOK, map[string]any{
					"object":   "list",
					"has_more": false,
					"data": []map[string]any{
						{"id": "in_open_stale", "object": "invoice", "status": "open"},
					},
				})
				return
			}
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"object":   "list",
				"has_more": false,
				"data": []map[string]any{
					{"id": "in_uncollectible_stale", "object": "invoice", "status": "uncollectible"},
				},
			})
		case r.Method == http.MethodPost && strings.HasPrefix(r.URL.Path, "/v1/invoices/") && strings.HasSuffix(r.URL.Path, "/void"):
			invoiceID := strings.TrimSuffix(strings.TrimPrefix(r.URL.Path, "/v1/invoices/"), "/void")
			voidedIDs = append(voidedIDs, invoiceID)
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"id":     invoiceID,
				"object": "invoice",
				"status": "void",
			})
		case r.Method == http.MethodPost && r.URL.Path == "/v1/checkout/sessions":
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"id":     "cs_test_new",
				"object": "checkout.session",
			})
		default:
			t.Errorf("unexpected Stripe request: %s %s", r.Method, r.URL.String())
			w.WriteHeader(http.StatusInternalServerError)
			return
		}
	})

	billingRepo, _ := newTestBillingRepo(t, sub)
	ctrl := &StripeController{
		StripeClients: ente.StripeClientPerAccount{ente.StripeUS: stripeClient},
		BillingRepo:   billingRepo,
	}

	sessionID, err := ctrl.GetCheckoutSession("price_monthly", sub.UserID, "https://payments.ente.com")
	require.NoError(t, err)
	require.Equal(t, "cs_test_new", sessionID)
	require.Equal(t, []string{"in_open_stale", "in_uncollectible_stale"}, voidedIDs)
	require.Equal(t, []string{
		"GET /v1/subscriptions/sub_canceled_open",
		"GET /v1/invoices",
		"POST /v1/invoices/in_open_stale/void",
		"GET /v1/invoices",
		"POST /v1/invoices/in_uncollectible_stale/void",
		"POST /v1/checkout/sessions",
	}, calls)
}

func TestStripeGetCheckoutSessionVoidsUncollectibleLatestInvoiceOnCanceledSubscription(t *testing.T) {
	sub := &ente.Subscription{
		ID:                    110143,
		UserID:                1580559962495136,
		ProductID:             "price_yearly",
		Storage:               53687091200,
		OriginalTransactionID: "sub_canceled_uncollectible",
		ExpiryTime:            1,
		PaymentProvider:       ente.Stripe,
		Attributes: ente.SubscriptionAttributes{
			CustomerID:           "cus_1",
			StripeAccountCountry: ente.StripeUS,
		},
	}

	var voidedIDs []string

	stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
		switch {
		case r.Method == http.MethodGet && r.URL.Path == "/v1/subscriptions/sub_canceled_uncollectible":
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"id":     "sub_canceled_uncollectible",
				"object": "subscription",
				"status": "canceled",
				"latest_invoice": map[string]any{
					"id":     "in_uncollectible_only",
					"object": "invoice",
					"status": "uncollectible",
				},
			})
		case r.Method == http.MethodGet && r.URL.Path == "/v1/invoices":
			if r.URL.Query().Get("status") == "uncollectible" {
				writeJSONResponse(t, w, http.StatusOK, map[string]any{
					"object":   "list",
					"has_more": false,
					"data": []map[string]any{
						{"id": "in_uncollectible_only", "object": "invoice", "status": "uncollectible"},
					},
				})
				return
			}
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"object":   "list",
				"has_more": false,
				"data":     []map[string]any{},
			})
		case r.Method == http.MethodPost && r.URL.Path == "/v1/invoices/in_uncollectible_only/void":
			voidedIDs = append(voidedIDs, "in_uncollectible_only")
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"id":     "in_uncollectible_only",
				"object": "invoice",
				"status": "void",
			})
		case r.Method == http.MethodPost && r.URL.Path == "/v1/checkout/sessions":
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"id":     "cs_test_uncollectible",
				"object": "checkout.session",
			})
		default:
			t.Errorf("unexpected Stripe request: %s %s", r.Method, r.URL.String())
			w.WriteHeader(http.StatusInternalServerError)
			return
		}
	})

	billingRepo, _ := newTestBillingRepo(t, sub)
	ctrl := &StripeController{
		StripeClients: ente.StripeClientPerAccount{ente.StripeUS: stripeClient},
		BillingRepo:   billingRepo,
	}

	sessionID, err := ctrl.GetCheckoutSession("price_monthly", sub.UserID, "https://payments.ente.com")
	require.NoError(t, err)
	require.Equal(t, "cs_test_uncollectible", sessionID)
	require.Equal(t, []string{"in_uncollectible_only"}, voidedIDs)
}

func TestStripeGetCheckoutSessionSkipsInvoiceVoidWhenLatestInvoiceAlreadySettled(t *testing.T) {
	for _, invoiceStatus := range []string{"paid", "void"} {
		t.Run(invoiceStatus, func(t *testing.T) {
			sub := &ente.Subscription{
				ID:                    110143,
				UserID:                1580559962495136,
				ProductID:             "price_yearly",
				OriginalTransactionID: "sub_clean_" + invoiceStatus,
				ExpiryTime:            1,
				PaymentProvider:       ente.Stripe,
				Attributes: ente.SubscriptionAttributes{
					CustomerID:           "cus_1",
					StripeAccountCountry: ente.StripeUS,
				},
			}

			var calls []string

			stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
				calls = append(calls, r.Method+" "+r.URL.Path)
				switch {
				case r.Method == http.MethodGet && r.URL.Path == "/v1/subscriptions/"+sub.OriginalTransactionID:
					writeJSONResponse(t, w, http.StatusOK, map[string]any{
						"id":     sub.OriginalTransactionID,
						"object": "subscription",
						"status": "canceled",
						"latest_invoice": map[string]any{
							"id":     "in_" + invoiceStatus,
							"object": "invoice",
							"status": invoiceStatus,
						},
					})
				case r.Method == http.MethodGet && r.URL.Path == "/v1/invoices":
					writeJSONResponse(t, w, http.StatusOK, map[string]any{
						"object":   "list",
						"has_more": false,
						"data":     []map[string]any{},
					})
				case r.Method == http.MethodPost && r.URL.Path == "/v1/checkout/sessions":
					writeJSONResponse(t, w, http.StatusOK, map[string]any{
						"id":     "cs_clean_" + invoiceStatus,
						"object": "checkout.session",
					})
				default:
					t.Errorf("unexpected Stripe request: %s %s", r.Method, r.URL.String())
					w.WriteHeader(http.StatusInternalServerError)
					return
				}
			})

			billingRepo, _ := newTestBillingRepo(t, sub)
			ctrl := &StripeController{
				StripeClients: ente.StripeClientPerAccount{ente.StripeUS: stripeClient},
				BillingRepo:   billingRepo,
			}

			sessionID, err := ctrl.GetCheckoutSession("price_monthly", sub.UserID, "https://payments.ente.com")
			require.NoError(t, err)
			require.Equal(t, "cs_clean_"+invoiceStatus, sessionID)
			require.Equal(t, []string{
				"GET /v1/subscriptions/" + sub.OriginalTransactionID,
				"GET /v1/invoices",
				"GET /v1/invoices",
				"POST /v1/checkout/sessions",
			}, calls)
		})
	}
}

func TestStripeGetCheckoutSessionRejectsUncanceledStripeSubscription(t *testing.T) {
	for _, subStatus := range []string{"past_due", "active"} {
		t.Run(subStatus, func(t *testing.T) {
			sub := &ente.Subscription{
				ID:                    110143,
				UserID:                1580559962495136,
				ProductID:             "price_yearly",
				OriginalTransactionID: "sub_" + subStatus,
				ExpiryTime:            1,
				PaymentProvider:       ente.Stripe,
				Attributes: ente.SubscriptionAttributes{
					CustomerID:           "cus_1",
					StripeAccountCountry: ente.StripeUS,
				},
			}

			var calls []string

			stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
				calls = append(calls, r.Method+" "+r.URL.Path)
				if r.Method == http.MethodGet && r.URL.Path == "/v1/subscriptions/"+sub.OriginalTransactionID {
					writeJSONResponse(t, w, http.StatusOK, map[string]any{
						"id":     sub.OriginalTransactionID,
						"object": "subscription",
						"status": subStatus,
						"latest_invoice": map[string]any{
							"id":     "in_open",
							"object": "invoice",
							"status": "open",
						},
					})
					return
				}
				t.Errorf("unexpected Stripe request: %s %s", r.Method, r.URL.String())
				w.WriteHeader(http.StatusInternalServerError)
			})

			billingRepo, _ := newTestBillingRepo(t, sub)
			ctrl := &StripeController{
				StripeClients: ente.StripeClientPerAccount{ente.StripeUS: stripeClient},
				BillingRepo:   billingRepo,
			}

			_, err := ctrl.GetCheckoutSession("price_monthly", sub.UserID, "https://payments.ente.com")
			require.ErrorIs(t, err, ente.ErrBadRequest)
			require.Equal(t, []string{"GET /v1/subscriptions/" + sub.OriginalTransactionID}, calls)
		})
	}
}

func TestStripeGetCheckoutSessionAbortsWhenInvoiceVoidFails(t *testing.T) {
	sub := &ente.Subscription{
		ID:                    110143,
		UserID:                1580559962495136,
		ProductID:             "price_yearly",
		OriginalTransactionID: "sub_void_fail",
		ExpiryTime:            1,
		PaymentProvider:       ente.Stripe,
		Attributes: ente.SubscriptionAttributes{
			CustomerID:           "cus_1",
			StripeAccountCountry: ente.StripeUS,
		},
	}

	var checkoutCreated bool

	stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
		switch {
		case r.Method == http.MethodGet && r.URL.Path == "/v1/subscriptions/sub_void_fail":
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"id":     "sub_void_fail",
				"object": "subscription",
				"status": "canceled",
				"latest_invoice": map[string]any{
					"id":     "in_void_fail",
					"object": "invoice",
					"status": "open",
				},
			})
		case r.Method == http.MethodGet && r.URL.Path == "/v1/invoices":
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"object":   "list",
				"has_more": false,
				"data": []map[string]any{
					{"id": "in_void_fail", "object": "invoice", "status": "open"},
				},
			})
		case r.Method == http.MethodPost && r.URL.Path == "/v1/invoices/in_void_fail/void":
			writeJSONResponse(t, w, http.StatusInternalServerError, map[string]any{
				"error": map[string]any{
					"type":    "api_error",
					"message": "Stripe temporary failure",
				},
			})
		case r.Method == http.MethodPost && r.URL.Path == "/v1/checkout/sessions":
			checkoutCreated = true
			w.WriteHeader(http.StatusOK)
		default:
			t.Errorf("unexpected Stripe request: %s %s", r.Method, r.URL.String())
			w.WriteHeader(http.StatusInternalServerError)
			return
		}
	})

	billingRepo, _ := newTestBillingRepo(t, sub)
	ctrl := &StripeController{
		StripeClients: ente.StripeClientPerAccount{ente.StripeUS: stripeClient},
		BillingRepo:   billingRepo,
	}

	_, err := ctrl.GetCheckoutSession("price_monthly", sub.UserID, "https://payments.ente.com")
	require.Error(t, err)
	require.False(t, checkoutCreated)
}

func TestStripeGetCheckoutSessionVoidsOlderOpenInvoiceWhenLatestIsPaid(t *testing.T) {
	sub := &ente.Subscription{
		ID:                    110143,
		UserID:                1580559962495136,
		ProductID:             "price_yearly",
		OriginalTransactionID: "sub_older_open",
		ExpiryTime:            1,
		PaymentProvider:       ente.Stripe,
		Attributes: ente.SubscriptionAttributes{
			CustomerID:           "cus_1",
			StripeAccountCountry: ente.StripeUS,
		},
	}

	var voidedIDs []string

	stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
		switch {
		case r.Method == http.MethodGet && r.URL.Path == "/v1/subscriptions/sub_older_open":
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"id":     "sub_older_open",
				"object": "subscription",
				"status": "canceled",
				"latest_invoice": map[string]any{
					"id":     "in_latest_paid",
					"object": "invoice",
					"status": "paid",
				},
			})
		case r.Method == http.MethodGet && r.URL.Path == "/v1/invoices":
			if r.URL.Query().Get("status") == "open" {
				writeJSONResponse(t, w, http.StatusOK, map[string]any{
					"object":   "list",
					"has_more": false,
					"data": []map[string]any{
						{"id": "in_older_open", "object": "invoice", "status": "open"},
					},
				})
				return
			}
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"object":   "list",
				"has_more": false,
				"data":     []map[string]any{},
			})
		case r.Method == http.MethodPost && r.URL.Path == "/v1/invoices/in_older_open/void":
			voidedIDs = append(voidedIDs, "in_older_open")
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"id":     "in_older_open",
				"object": "invoice",
				"status": "void",
			})
		case r.Method == http.MethodPost && r.URL.Path == "/v1/checkout/sessions":
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"id":     "cs_older_open",
				"object": "checkout.session",
			})
		default:
			t.Errorf("unexpected Stripe request: %s %s", r.Method, r.URL.String())
			w.WriteHeader(http.StatusInternalServerError)
			return
		}
	})

	billingRepo, _ := newTestBillingRepo(t, sub)
	ctrl := &StripeController{
		StripeClients: ente.StripeClientPerAccount{ente.StripeUS: stripeClient},
		BillingRepo:   billingRepo,
	}

	sessionID, err := ctrl.GetCheckoutSession("price_monthly", sub.UserID, "https://payments.ente.com")
	require.NoError(t, err)
	require.Equal(t, "cs_older_open", sessionID)
	require.Equal(t, []string{"in_older_open"}, voidedIDs)
}

func TestStripeGetCheckoutSessionRetriesRemainingOpenInvoiceAfterPartialFailure(t *testing.T) {
	sub := &ente.Subscription{
		ID:                    110143,
		UserID:                1580559962495136,
		ProductID:             "price_yearly",
		OriginalTransactionID: "sub_partial_retry",
		ExpiryTime:            1,
		PaymentProvider:       ente.Stripe,
		Attributes: ente.SubscriptionAttributes{
			CustomerID:           "cus_1",
			StripeAccountCountry: ente.StripeUS,
		},
	}

	var mu sync.Mutex
	invoiceStatuses := map[string]string{
		"in_latest": "open",
		"in_older":  "open",
	}
	failOlderOnce := true
	var checkoutCalls int

	stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		defer mu.Unlock()

		switch {
		case r.Method == http.MethodGet && r.URL.Path == "/v1/subscriptions/sub_partial_retry":
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"id":     "sub_partial_retry",
				"object": "subscription",
				"status": "canceled",
				"latest_invoice": map[string]any{
					"id":     "in_latest",
					"object": "invoice",
					"status": invoiceStatuses["in_latest"],
				},
			})
		case r.Method == http.MethodGet && r.URL.Path == "/v1/invoices":
			status := r.URL.Query().Get("status")
			var data []map[string]any
			for _, id := range []string{"in_latest", "in_older"} {
				if invoiceStatuses[id] == status {
					data = append(data, map[string]any{
						"id":     id,
						"object": "invoice",
						"status": status,
					})
				}
			}
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"object":   "list",
				"has_more": false,
				"data":     data,
			})
		case r.Method == http.MethodPost && r.URL.Path == "/v1/invoices/in_latest/void":
			invoiceStatuses["in_latest"] = "void"
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"id":     "in_latest",
				"object": "invoice",
				"status": "void",
			})
		case r.Method == http.MethodPost && r.URL.Path == "/v1/invoices/in_older/void":
			if failOlderOnce {
				failOlderOnce = false
				writeJSONResponse(t, w, http.StatusInternalServerError, map[string]any{
					"error": map[string]any{
						"type":    "api_error",
						"message": "Stripe temporary failure",
					},
				})
				return
			}
			invoiceStatuses["in_older"] = "void"
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"id":     "in_older",
				"object": "invoice",
				"status": "void",
			})
		case r.Method == http.MethodPost && r.URL.Path == "/v1/checkout/sessions":
			checkoutCalls++
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"id":     "cs_retry_ok",
				"object": "checkout.session",
			})
		default:
			t.Errorf("unexpected Stripe request: %s %s", r.Method, r.URL.String())
			w.WriteHeader(http.StatusInternalServerError)
			return
		}
	})

	billingRepo, _ := newTestBillingRepo(t, sub)
	ctrl := &StripeController{
		StripeClients: ente.StripeClientPerAccount{ente.StripeUS: stripeClient},
		BillingRepo:   billingRepo,
	}

	_, err := ctrl.GetCheckoutSession("price_monthly", sub.UserID, "https://payments.ente.com")
	require.Error(t, err)
	require.Equal(t, 0, checkoutCalls)
	require.Equal(t, "void", invoiceStatuses["in_latest"])
	require.Equal(t, "open", invoiceStatuses["in_older"])

	sessionID, err := ctrl.GetCheckoutSession("price_monthly", sub.UserID, "https://payments.ente.com")
	require.NoError(t, err)
	require.Equal(t, "cs_retry_ok", sessionID)
	require.Equal(t, 1, checkoutCalls)
	require.Equal(t, "void", invoiceStatuses["in_older"])
}

func TestStripeGetStripeCustomerPortalVoidsStaleInvoicesOnCanceledSubscription(t *testing.T) {
	sub := &ente.Subscription{
		ID:                    110143,
		UserID:                1580559962495136,
		ProductID:             "price_yearly",
		OriginalTransactionID: "sub_portal_canceled",
		ExpiryTime:            1,
		PaymentProvider:       ente.Stripe,
		Attributes: ente.SubscriptionAttributes{
			CustomerID:           "cus_1",
			StripeAccountCountry: ente.StripeUS,
		},
	}

	var calls []string
	var voidedIDs []string

	stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
		calls = append(calls, r.Method+" "+r.URL.Path)
		switch {
		case r.Method == http.MethodGet && r.URL.Path == "/v1/subscriptions/sub_portal_canceled":
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"id":     "sub_portal_canceled",
				"object": "subscription",
				"status": "canceled",
			})
		case r.Method == http.MethodGet && r.URL.Path == "/v1/invoices":
			assert.Equal(t, "sub_portal_canceled", r.URL.Query().Get("subscription"))
			if r.URL.Query().Get("status") == "open" {
				writeJSONResponse(t, w, http.StatusOK, map[string]any{
					"object":   "list",
					"has_more": false,
					"data": []map[string]any{
						{"id": "in_portal_open", "object": "invoice", "status": "open"},
					},
				})
				return
			}
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"object":   "list",
				"has_more": false,
				"data": []map[string]any{
					{"id": "in_portal_uncollectible", "object": "invoice", "status": "uncollectible"},
				},
			})
		case r.Method == http.MethodPost && strings.HasPrefix(r.URL.Path, "/v1/invoices/") && strings.HasSuffix(r.URL.Path, "/void"):
			invoiceID := strings.TrimSuffix(strings.TrimPrefix(r.URL.Path, "/v1/invoices/"), "/void")
			voidedIDs = append(voidedIDs, invoiceID)
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"id":     invoiceID,
				"object": "invoice",
				"status": "void",
			})
		case r.Method == http.MethodPost && r.URL.Path == "/v1/billing_portal/sessions":
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"id":     "bps_1",
				"object": "billing_portal.session",
				"url":    "https://billing.stripe.com/session/test",
			})
		default:
			t.Errorf("unexpected Stripe request: %s %s", r.Method, r.URL.String())
			w.WriteHeader(http.StatusInternalServerError)
			return
		}
	})

	billingRepo, dbState := newTestBillingRepo(t, sub)
	ctrl := &StripeController{
		StripeClients: ente.StripeClientPerAccount{ente.StripeUS: stripeClient},
		BillingRepo:   billingRepo,
	}

	portalURL, err := ctrl.GetStripeCustomerPortal(sub.UserID, "https://payments.ente.com")
	require.NoError(t, err)
	require.Equal(t, "https://billing.stripe.com/session/test", portalURL)
	require.Equal(t, []string{"in_portal_open", "in_portal_uncollectible"}, voidedIDs)
	require.Equal(t, []string{
		"GET /v1/subscriptions/sub_portal_canceled",
		"GET /v1/invoices",
		"POST /v1/invoices/in_portal_open/void",
		"GET /v1/invoices",
		"POST /v1/invoices/in_portal_uncollectible/void",
		"POST /v1/billing_portal/sessions",
	}, calls)

	dbState.mu.Lock()
	defer dbState.mu.Unlock()
	require.True(t, dbState.subscription.Attributes.IsCancelled)
	require.Equal(t, 1, dbState.cancelUpdates)
}

func TestStripeGetStripeCustomerPortalPreservesPastDueInvoices(t *testing.T) {
	sub := &ente.Subscription{
		ID:                    110143,
		UserID:                1580559962495136,
		ProductID:             "price_yearly",
		OriginalTransactionID: "sub_portal_past_due",
		ExpiryTime:            1,
		PaymentProvider:       ente.Stripe,
		Attributes: ente.SubscriptionAttributes{
			CustomerID:           "cus_1",
			StripeAccountCountry: ente.StripeUS,
		},
	}

	var calls []string

	stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
		calls = append(calls, r.Method+" "+r.URL.Path)
		switch {
		case r.Method == http.MethodGet && r.URL.Path == "/v1/subscriptions/sub_portal_past_due":
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"id":     "sub_portal_past_due",
				"object": "subscription",
				"status": "past_due",
			})
		case r.Method == http.MethodPost && r.URL.Path == "/v1/billing_portal/sessions":
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"id":     "bps_past_due",
				"object": "billing_portal.session",
				"url":    "https://billing.stripe.com/session/past-due",
			})
		default:
			t.Errorf("unexpected Stripe request: %s %s", r.Method, r.URL.String())
			w.WriteHeader(http.StatusInternalServerError)
			return
		}
	})

	billingRepo, dbState := newTestBillingRepo(t, sub)
	ctrl := &StripeController{
		StripeClients: ente.StripeClientPerAccount{ente.StripeUS: stripeClient},
		BillingRepo:   billingRepo,
	}

	portalURL, err := ctrl.GetStripeCustomerPortal(sub.UserID, "https://payments.ente.com")
	require.NoError(t, err)
	require.Equal(t, "https://billing.stripe.com/session/past-due", portalURL)
	require.Equal(t, []string{
		"GET /v1/subscriptions/sub_portal_past_due",
		"POST /v1/billing_portal/sessions",
	}, calls)

	dbState.mu.Lock()
	defer dbState.mu.Unlock()
	require.False(t, dbState.subscription.Attributes.IsCancelled)
	require.Equal(t, 0, dbState.cancelUpdates)
}

func TestStripeGetStripeCustomerPortalSkipsCheckForActiveSubscription(t *testing.T) {
	sub := &ente.Subscription{
		ID:                    110143,
		UserID:                1580559962495136,
		ProductID:             "price_yearly",
		OriginalTransactionID: "sub_portal_active",
		ExpiryTime:            time.Now().Add(24 * time.Hour).UnixMicro(),
		PaymentProvider:       ente.Stripe,
		Attributes: ente.SubscriptionAttributes{
			CustomerID:           "cus_1",
			StripeAccountCountry: ente.StripeUS,
		},
	}

	var calls []string

	stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
		calls = append(calls, r.Method+" "+r.URL.Path)
		if r.Method == http.MethodPost && r.URL.Path == "/v1/billing_portal/sessions" {
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"id":     "bps_active",
				"object": "billing_portal.session",
				"url":    "https://billing.stripe.com/session/active",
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

	portalURL, err := ctrl.GetStripeCustomerPortal(sub.UserID, "https://payments.ente.com")
	require.NoError(t, err)
	require.Equal(t, "https://billing.stripe.com/session/active", portalURL)
	require.Equal(t, []string{"POST /v1/billing_portal/sessions"}, calls)

	dbState.mu.Lock()
	defer dbState.mu.Unlock()
	require.Equal(t, 0, dbState.cancelUpdates)
}

func TestStripeGetStripeCustomerPortalAbortsWhenInvoiceVoidFails(t *testing.T) {
	sub := &ente.Subscription{
		ID:                    110143,
		UserID:                1580559962495136,
		ProductID:             "price_yearly",
		OriginalTransactionID: "sub_portal_void_fail",
		ExpiryTime:            1,
		PaymentProvider:       ente.Stripe,
		Attributes: ente.SubscriptionAttributes{
			CustomerID:           "cus_1",
			StripeAccountCountry: ente.StripeUS,
		},
	}

	var portalCreated bool

	stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
		switch {
		case r.Method == http.MethodGet && r.URL.Path == "/v1/subscriptions/sub_portal_void_fail":
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"id":     "sub_portal_void_fail",
				"object": "subscription",
				"status": "canceled",
			})
		case r.Method == http.MethodGet && r.URL.Path == "/v1/invoices":
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"object":   "list",
				"has_more": false,
				"data": []map[string]any{
					{"id": "in_portal_fail", "object": "invoice", "status": "open"},
				},
			})
		case r.Method == http.MethodPost && r.URL.Path == "/v1/invoices/in_portal_fail/void":
			writeJSONResponse(t, w, http.StatusInternalServerError, map[string]any{
				"error": map[string]any{
					"type":    "api_error",
					"message": "Stripe temporary failure",
				},
			})
		case r.Method == http.MethodPost && r.URL.Path == "/v1/billing_portal/sessions":
			portalCreated = true
			w.WriteHeader(http.StatusOK)
		default:
			t.Errorf("unexpected Stripe request: %s %s", r.Method, r.URL.String())
			w.WriteHeader(http.StatusInternalServerError)
			return
		}
	})

	billingRepo, dbState := newTestBillingRepo(t, sub)
	ctrl := &StripeController{
		StripeClients: ente.StripeClientPerAccount{ente.StripeUS: stripeClient},
		BillingRepo:   billingRepo,
	}

	_, err := ctrl.GetStripeCustomerPortal(sub.UserID, "https://payments.ente.com")
	require.Error(t, err)
	require.False(t, portalCreated)

	dbState.mu.Lock()
	defer dbState.mu.Unlock()
	require.False(t, dbState.subscription.Attributes.IsCancelled)
	require.Equal(t, 0, dbState.cancelUpdates)
}

func TestStripeGetStripeCustomerPortalDoesNotCancelReplacedSubscription(t *testing.T) {
	oldSub := &ente.Subscription{
		ID:                    110143,
		UserID:                1580559962495136,
		ProductID:             "price_yearly",
		OriginalTransactionID: "sub_portal_race",
		ExpiryTime:            1,
		PaymentProvider:       ente.Stripe,
		Attributes: ente.SubscriptionAttributes{
			CustomerID:           "cus_1",
			StripeAccountCountry: ente.StripeUS,
		},
	}

	stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
		switch {
		case r.Method == http.MethodGet && r.URL.Path == "/v1/subscriptions/sub_portal_race":
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"id":     "sub_portal_race",
				"object": "subscription",
				"status": "canceled",
			})
		case r.Method == http.MethodGet && r.URL.Path == "/v1/invoices":
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"object":   "list",
				"has_more": false,
				"data":     []map[string]any{},
			})
		case r.Method == http.MethodPost && r.URL.Path == "/v1/billing_portal/sessions":
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"id":     "bps_race",
				"object": "billing_portal.session",
				"url":    "https://billing.stripe.com/session/race",
			})
		default:
			t.Errorf("unexpected Stripe request: %s %s", r.Method, r.URL.String())
			w.WriteHeader(http.StatusInternalServerError)
			return
		}
	})

	billingRepo, dbState := newTestBillingRepo(t, oldSub)
	dbState.onQuery = func(state *stubBillingDBState) {
		state.subscription = &ente.Subscription{
			ID:                    110143,
			UserID:                1580559962495136,
			ProductID:             "price_yearly",
			OriginalTransactionID: "sub_replacement",
			ExpiryTime:            time.Now().Add(24 * time.Hour).UnixMicro(),
			PaymentProvider:       ente.Stripe,
			Attributes: ente.SubscriptionAttributes{
				CustomerID:           "cus_1",
				IsCancelled:          false,
				StripeAccountCountry: ente.StripeUS,
			},
		}
	}

	ctrl := &StripeController{
		StripeClients: ente.StripeClientPerAccount{ente.StripeUS: stripeClient},
		BillingRepo:   billingRepo,
	}

	portalURL, err := ctrl.GetStripeCustomerPortal(oldSub.UserID, "https://payments.ente.com")
	require.NoError(t, err)
	require.Equal(t, "https://billing.stripe.com/session/race", portalURL)

	dbState.mu.Lock()
	defer dbState.mu.Unlock()
	require.Equal(t, 1, dbState.cancelUpdates)
	require.Equal(t, "sub_replacement", dbState.subscription.OriginalTransactionID)
	require.False(t, dbState.subscription.Attributes.IsCancelled)
}
