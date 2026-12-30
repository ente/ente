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
	"github.com/ente/museum/pkg/controller/commonbilling"
	"github.com/ente/museum/pkg/controller/discord"
	"github.com/ente/museum/pkg/controller/offer"
	"github.com/ente/museum/pkg/repo"
	log "github.com/sirupsen/logrus"
	"github.com/spf13/viper"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"github.com/stripe/stripe-go/v87"
	"github.com/stripe/stripe-go/v87/webhook"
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
	if strings.Contains(query, "UPDATE subscriptions SET expiry_time = $1") {
		c.state.mu.Lock()
		defer c.state.mu.Unlock()
		expiryTime, _ := args[0].Value.(int64)
		if c.state.subscription != nil {
			c.state.subscription.ExpiryTime = expiryTime
		}
		return driver.RowsAffected(1), nil
	}
	if strings.Contains(query, "UPDATE subscriptions SET attributes = jsonb_set(attributes, '{isCancelled}', $1::jsonb) WHERE user_id = $2") {
		c.state.mu.Lock()
		defer c.state.mu.Unlock()
		status, _ := args[0].Value.(bool)
		if c.state.subscription != nil {
			c.state.subscription.Attributes.IsCancelled = status
		}
		c.state.cancelUpdates++
		return driver.RowsAffected(1), nil
	}
	if strings.Contains(query, "UPDATE subscriptions\n\t\tSET storage = $2") || strings.Contains(query, "SET storage = $2, original_transaction_id = $3") {
		c.state.mu.Lock()
		defer c.state.mu.Unlock()
		if c.state.subscription != nil {
			storage, _ := args[1].Value.(int64)
			txnID, _ := args[2].Value.(string)
			expiry, _ := args[3].Value.(int64)
			productID, _ := args[4].Value.(string)
			provider, _ := args[5].Value.(string)
			c.state.subscription.Storage = storage
			c.state.subscription.OriginalTransactionID = txnID
			c.state.subscription.ExpiryTime = expiry
			c.state.subscription.ProductID = productID
			c.state.subscription.PaymentProvider = ente.PaymentProvider(provider)
		}
		return driver.RowsAffected(1), nil
	}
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

func newTestStripeClient(t *testing.T, handler http.HandlerFunc) *stripe.Client {
	t.Helper()
	server := httptest.NewServer(handler)
	t.Cleanup(server.Close)

	backend := stripe.GetBackendWithConfig(stripe.APIBackend, &stripe.BackendConfig{
		URL:               new(server.URL),
		HTTPClient:        server.Client(),
		MaxNetworkRetries: stripe.Int64(0),
	})
	return stripe.NewClient("sk_test", stripe.WithBackends(&stripe.Backends{API: backend}))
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
			assert.NoError(t, r.ParseForm())
			assert.Equal(t, "classic", r.Form.Get("subscription_data[billing_mode][type]"))
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"id":     "cs_test_new",
				"object": "checkout.session",
				"url":    "https://checkout.stripe.com/c/pay/cs_test_new",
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

	session, err := ctrl.GetCheckoutSession("price_monthly", sub.UserID, "https://payments.ente.com")
	require.NoError(t, err)
	require.Equal(t, ente.CheckoutSession{ID: "cs_test_new", URL: "https://checkout.stripe.com/c/pay/cs_test_new"}, session)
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
				"url":    "https://checkout.stripe.com/c/pay/cs_test_uncollectible",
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

	session, err := ctrl.GetCheckoutSession("price_monthly", sub.UserID, "https://payments.ente.com")
	require.NoError(t, err)
	require.Equal(t, ente.CheckoutSession{ID: "cs_test_uncollectible", URL: "https://checkout.stripe.com/c/pay/cs_test_uncollectible"}, session)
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
						"url":    "https://checkout.stripe.com/c/pay/cs_clean_" + invoiceStatus,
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

			session, err := ctrl.GetCheckoutSession("price_monthly", sub.UserID, "https://payments.ente.com")
			require.NoError(t, err)
			require.Equal(t, ente.CheckoutSession{
				ID:  "cs_clean_" + invoiceStatus,
				URL: "https://checkout.stripe.com/c/pay/cs_clean_" + invoiceStatus,
			}, session)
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
				"url":    "https://checkout.stripe.com/c/pay/cs_older_open",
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

	session, err := ctrl.GetCheckoutSession("price_monthly", sub.UserID, "https://payments.ente.com")
	require.NoError(t, err)
	require.Equal(t, ente.CheckoutSession{ID: "cs_older_open", URL: "https://checkout.stripe.com/c/pay/cs_older_open"}, session)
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
				"url":    "https://checkout.stripe.com/c/pay/cs_retry_ok",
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

	session, err := ctrl.GetCheckoutSession("price_monthly", sub.UserID, "https://payments.ente.com")
	require.NoError(t, err)
	require.Equal(t, ente.CheckoutSession{ID: "cs_retry_ok", URL: "https://checkout.stripe.com/c/pay/cs_retry_ok"}, session)
	require.Equal(t, 1, checkoutCalls)
	require.Equal(t, "void", invoiceStatuses["in_older"])
}

func TestStripeGetCheckoutSessionRejectsMissingURL(t *testing.T) {
	sub := &ente.Subscription{
		ID:                    110143,
		UserID:                1580559962495136,
		ProductID:             "price_yearly",
		OriginalTransactionID: "sub_canceled_no_url",
		ExpiryTime:            1,
		PaymentProvider:       ente.Stripe,
		Attributes: ente.SubscriptionAttributes{
			CustomerID:           "cus_1",
			StripeAccountCountry: ente.StripeUS,
		},
	}

	stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
		switch {
		case r.Method == http.MethodGet && r.URL.Path == "/v1/subscriptions/sub_canceled_no_url":
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"id":     "sub_canceled_no_url",
				"object": "subscription",
				"status": "canceled",
			})
		case r.Method == http.MethodGet && r.URL.Path == "/v1/invoices":
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"object":   "list",
				"has_more": false,
				"data":     []map[string]any{},
			})
		case r.Method == http.MethodPost && r.URL.Path == "/v1/checkout/sessions":
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"id":     "cs_missing_url",
				"object": "checkout.session",
			})
		default:
			t.Errorf("unexpected Stripe request: %s %s", r.Method, r.URL.String())
			w.WriteHeader(http.StatusInternalServerError)
		}
	})

	billingRepo, _ := newTestBillingRepo(t, sub)
	ctrl := &StripeController{
		StripeClients: ente.StripeClientPerAccount{ente.StripeUS: stripeClient},
		BillingRepo:   billingRepo,
	}

	_, err := ctrl.GetCheckoutSession("price_monthly", sub.UserID, "https://payments.ente.com")
	require.Error(t, err)
	require.Contains(t, err.Error(), "missing url")
}

func TestCheckoutSessionJSON(t *testing.T) {
	data, err := json.Marshal(ente.CheckoutSession{
		ID:  "cs_test_123",
		URL: "https://checkout.stripe.com/c/pay/cs_test_123",
	})
	require.NoError(t, err)
	require.JSONEq(t, `{"sessionID":"cs_test_123","url":"https://checkout.stripe.com/c/pay/cs_test_123"}`, string(data))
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

func testUSBillingPlans(plans ...ente.BillingPlan) ente.BillingPlansPerAccount {
	return ente.BillingPlansPerAccount{
		ente.StripeUS: {
			"US": plans,
		},
	}
}

func newTestStripeSub(id, userID int64, subID, productID, customerID string, storage int64) *ente.Subscription {
	return &ente.Subscription{
		ID:                    id,
		UserID:                userID,
		ProductID:             productID,
		Storage:               storage,
		OriginalTransactionID: subID,
		ExpiryTime:            time.Now().Add(24 * time.Hour).UnixMicro(),
		PaymentProvider:       ente.Stripe,
		Attributes: ente.SubscriptionAttributes{
			CustomerID:           customerID,
			StripeAccountCountry: ente.StripeUS,
		},
	}
}

func writeTestSubscriptionWithPM(t *testing.T, w http.ResponseWriter, subID, priceID, pmType string) {
	t.Helper()
	writeJSONResponse(t, w, http.StatusOK, map[string]any{
		"id":                     subID,
		"object":                 "subscription",
		"status":                 "active",
		"default_payment_method": map[string]any{"id": "pm_" + pmType, "type": pmType},
		"items": map[string]any{
			"object": "list",
			"data":   []map[string]any{{"id": "si_1", "price": map[string]any{"id": priceID}}},
		},
	})
}

func TestStripeUpdateSubscriptionPendingIfIncompleteFlows(t *testing.T) {
	const (
		userID = int64(2001)
		subID  = "sub_card_upd"
	)
	plans := testUSBillingPlans(
		ente.BillingPlan{ID: "50gb_monthly_v4", StripeID: "price_50", Storage: 50 * 1024 * 1024 * 1024},
		ente.BillingPlan{ID: "200gb_monthly_v4", StripeID: "price_200", Storage: 200 * 1024 * 1024 * 1024},
	)

	makeSub := func() *ente.Subscription {
		return newTestStripeSub(1, userID, subID, "price_50", "cus_card", 50*1024*1024*1024)
	}

	t.Run("paid invoice makes zero extra calls", func(t *testing.T) {
		var calls []string
		stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
			calls = append(calls, r.Method+" "+r.URL.Path)
			switch {
			case r.Method == http.MethodGet && r.URL.Path == "/v1/subscriptions/"+subID:
				writeTestSubscriptionWithPM(t, w, subID, "price_50", "card")
			case r.Method == http.MethodPost && r.URL.Path == "/v1/subscriptions/"+subID:
				assert.NoError(t, r.ParseForm())
				assert.Equal(t, "pending_if_incomplete", r.Form.Get("payment_behavior"))
				var expands []string
				for k, vals := range r.Form {
					if strings.HasPrefix(k, "expand[") {
						expands = append(expands, vals...)
					}
				}
				assert.ElementsMatch(t, []string{"latest_invoice.payments"}, expands)
				writeJSONResponse(t, w, http.StatusOK, map[string]any{
					"id":     subID,
					"object": "subscription",
					"status": "active",
					"latest_invoice": map[string]any{
						"id":     "in_paid",
						"object": "invoice",
						"status": "paid",
					},
				})
			default:
				t.Errorf("unexpected Stripe request: %s %s", r.Method, r.URL.String())
				w.WriteHeader(http.StatusInternalServerError)
			}
		})
		billingRepo, _ := newTestBillingRepo(t, makeSub())
		ctrl := &StripeController{
			StripeClients:          ente.StripeClientPerAccount{ente.StripeUS: stripeClient},
			BillingRepo:            billingRepo,
			BillingPlansPerAccount: plans,
		}
		resp, err := ctrl.UpdateSubscription("price_200", userID)
		require.NoError(t, err)
		require.Equal(t, ente.SubscriptionUpdateResponse{Status: "success"}, resp)
		require.Equal(t, []string{"GET /v1/subscriptions/" + subID, "POST /v1/subscriptions/" + subID}, calls)
	})

	t.Run("requires_action returns client secret", func(t *testing.T) {
		stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
			switch {
			case r.Method == http.MethodGet && r.URL.Path == "/v1/subscriptions/"+subID:
				writeTestSubscriptionWithPM(t, w, subID, "price_50", "card")
			case r.Method == http.MethodPost && r.URL.Path == "/v1/subscriptions/"+subID:
				writeJSONResponse(t, w, http.StatusOK, map[string]any{
					"id":             subID,
					"object":         "subscription",
					"status":         "active",
					"pending_update": map[string]any{"expires_at": 1800000000},
					"latest_invoice": map[string]any{
						"id":     "in_3ds",
						"object": "invoice",
						"status": "open",
						"payments": map[string]any{
							"object": "list",
							"data": []map[string]any{
								{
									"id":         "inpay_1",
									"object":     "invoice_payment",
									"is_default": true,
									"status":     "open",
									"payment":    map[string]any{"type": "payment_intent", "payment_intent": "pi_3ds"},
								},
							},
						},
					},
				})
			case r.Method == http.MethodGet && r.URL.Path == "/v1/payment_intents/pi_3ds":
				writeJSONResponse(t, w, http.StatusOK, map[string]any{
					"id":            "pi_3ds",
					"object":        "payment_intent",
					"status":        "requires_action",
					"client_secret": "pi_3ds_secret_xyz",
				})
			default:
				t.Errorf("unexpected Stripe request: %s %s", r.Method, r.URL.String())
				w.WriteHeader(http.StatusInternalServerError)
			}
		})
		billingRepo, _ := newTestBillingRepo(t, makeSub())
		ctrl := &StripeController{
			StripeClients:          ente.StripeClientPerAccount{ente.StripeUS: stripeClient},
			BillingRepo:            billingRepo,
			BillingPlansPerAccount: plans,
		}
		resp, err := ctrl.UpdateSubscription("price_200", userID)
		require.NoError(t, err)
		require.Equal(t, ente.SubscriptionUpdateResponse{Status: "requires_action", ClientSecret: "pi_3ds_secret_xyz"}, resp)
	})

	t.Run("requires_payment_method voids invoice", func(t *testing.T) {
		var voided bool
		stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
			switch {
			case r.Method == http.MethodGet && r.URL.Path == "/v1/subscriptions/"+subID:
				writeTestSubscriptionWithPM(t, w, subID, "price_50", "card")
			case r.Method == http.MethodPost && r.URL.Path == "/v1/subscriptions/"+subID:
				writeJSONResponse(t, w, http.StatusOK, map[string]any{
					"id":             subID,
					"object":         "subscription",
					"status":         "active",
					"pending_update": map[string]any{"expires_at": 1800000000},
					"latest_invoice": map[string]any{
						"id":     "in_declined",
						"object": "invoice",
						"status": "open",
					},
				})
			case r.Method == http.MethodGet && r.URL.Path == "/v1/invoice_payments":
				assert.Equal(t, "in_declined", r.URL.Query().Get("invoice"))
				writeJSONResponse(t, w, http.StatusOK, map[string]any{
					"object":   "list",
					"has_more": false,
					"data": []map[string]any{
						{
							"id":         "inpay_declined",
							"object":     "invoice_payment",
							"is_default": true,
							"status":     "open",
							"payment":    map[string]any{"type": "payment_intent", "payment_intent": "pi_declined"},
						},
					},
				})
			case r.Method == http.MethodGet && r.URL.Path == "/v1/payment_intents/pi_declined":
				writeJSONResponse(t, w, http.StatusOK, map[string]any{
					"id":     "pi_declined",
					"object": "payment_intent",
					"status": "requires_payment_method",
				})
			case r.Method == http.MethodPost && r.URL.Path == "/v1/invoices/in_declined/void":
				voided = true
				writeJSONResponse(t, w, http.StatusOK, map[string]any{
					"id":     "in_declined",
					"object": "invoice",
					"status": "void",
				})
			default:
				t.Errorf("unexpected Stripe request: %s %s", r.Method, r.URL.String())
				w.WriteHeader(http.StatusInternalServerError)
			}
		})
		billingRepo, _ := newTestBillingRepo(t, makeSub())
		ctrl := &StripeController{
			StripeClients:          ente.StripeClientPerAccount{ente.StripeUS: stripeClient},
			BillingRepo:            billingRepo,
			BillingPlansPerAccount: plans,
		}
		resp, err := ctrl.UpdateSubscription("price_200", userID)
		require.NoError(t, err)
		require.Equal(t, ente.SubscriptionUpdateResponse{Status: "requires_payment_method"}, resp)
		require.True(t, voided)
	})

	t.Run("card error returns requires_payment_method", func(t *testing.T) {
		stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
			switch {
			case r.Method == http.MethodGet && r.URL.Path == "/v1/subscriptions/"+subID:
				writeTestSubscriptionWithPM(t, w, subID, "price_50", "card")
			case r.Method == http.MethodPost && r.URL.Path == "/v1/subscriptions/"+subID:
				writeJSONResponse(t, w, http.StatusPaymentRequired, map[string]any{
					"error": map[string]any{
						"type":    "card_error",
						"code":    "card_declined",
						"message": "Your card was declined.",
					},
				})
			default:
				t.Errorf("unexpected Stripe request: %s %s", r.Method, r.URL.String())
				w.WriteHeader(http.StatusInternalServerError)
			}
		})
		billingRepo, _ := newTestBillingRepo(t, makeSub())
		ctrl := &StripeController{
			StripeClients:          ente.StripeClientPerAccount{ente.StripeUS: stripeClient},
			BillingRepo:            billingRepo,
			BillingPlansPerAccount: plans,
		}
		resp, err := ctrl.UpdateSubscription("price_200", userID)
		require.NoError(t, err)
		require.Equal(t, ente.SubscriptionUpdateResponse{Status: "requires_payment_method"}, resp)
	})

	t.Run("truncated payments list paginates to find active default payment intent", func(t *testing.T) {
		var listedPayments bool
		stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
			switch {
			case r.Method == http.MethodGet && r.URL.Path == "/v1/subscriptions/"+subID:
				writeTestSubscriptionWithPM(t, w, subID, "price_50", "card")
			case r.Method == http.MethodPost && r.URL.Path == "/v1/subscriptions/"+subID:
				writeJSONResponse(t, w, http.StatusOK, map[string]any{
					"id":             subID,
					"object":         "subscription",
					"status":         "active",
					"pending_update": map[string]any{"expires_at": 1800000000},
					"latest_invoice": map[string]any{
						"id":     "in_truncated",
						"object": "invoice",
						"status": "open",
						"payments": map[string]any{
							"object":   "list",
							"has_more": true,
							"data": []map[string]any{
								{
									"id":         "inpay_canceled",
									"object":     "invoice_payment",
									"is_default": false,
									"status":     "canceled",
									"payment":    map[string]any{"type": "payment_intent", "payment_intent": "pi_canceled"},
								},
							},
						},
					},
				})
			case r.Method == http.MethodGet && r.URL.Path == "/v1/invoice_payments":
				listedPayments = true
				assert.Equal(t, "in_truncated", r.URL.Query().Get("invoice"))
				writeJSONResponse(t, w, http.StatusOK, map[string]any{
					"object":   "list",
					"has_more": false,
					"data": []map[string]any{
						{
							"id":         "inpay_canceled",
							"object":     "invoice_payment",
							"is_default": false,
							"status":     "canceled",
							"payment":    map[string]any{"type": "payment_intent", "payment_intent": "pi_canceled"},
						},
						{
							"id":         "inpay_active",
							"object":     "invoice_payment",
							"is_default": true,
							"status":     "open",
							"payment":    map[string]any{"type": "payment_intent", "payment_intent": "pi_active_default"},
						},
					},
				})
			case r.Method == http.MethodGet && r.URL.Path == "/v1/payment_intents/pi_active_default":
				writeJSONResponse(t, w, http.StatusOK, map[string]any{
					"id":            "pi_active_default",
					"object":        "payment_intent",
					"status":        "requires_action",
					"client_secret": "pi_active_default_secret_ok",
				})
			default:
				t.Errorf("unexpected Stripe request: %s %s", r.Method, r.URL.String())
				w.WriteHeader(http.StatusInternalServerError)
			}
		})
		billingRepo, _ := newTestBillingRepo(t, makeSub())
		ctrl := &StripeController{
			StripeClients:          ente.StripeClientPerAccount{ente.StripeUS: stripeClient},
			BillingRepo:            billingRepo,
			BillingPlansPerAccount: plans,
		}
		resp, err := ctrl.UpdateSubscription("price_200", userID)
		require.NoError(t, err)
		require.True(t, listedPayments)
		require.Equal(t, ente.SubscriptionUpdateResponse{Status: "requires_action", ClientSecret: "pi_active_default_secret_ok"}, resp)
	})

	t.Run("prefers open payment over earlier paid payment on unpaid invoice", func(t *testing.T) {
		var retrievedPIs []string
		stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
			switch {
			case r.Method == http.MethodGet && r.URL.Path == "/v1/subscriptions/"+subID:
				writeTestSubscriptionWithPM(t, w, subID, "price_50", "card")
			case r.Method == http.MethodPost && r.URL.Path == "/v1/subscriptions/"+subID:
				writeJSONResponse(t, w, http.StatusOK, map[string]any{
					"id":             subID,
					"object":         "subscription",
					"status":         "active",
					"pending_update": map[string]any{"expires_at": 1800000000},
					"latest_invoice": map[string]any{
						"id":     "in_partial_paid",
						"object": "invoice",
						"status": "open",
						"payments": map[string]any{
							"object":   "list",
							"has_more": false,
							"data": []map[string]any{
								{
									"id":         "inpay_paid",
									"object":     "invoice_payment",
									"is_default": false,
									"status":     "paid",
									"payment":    map[string]any{"type": "payment_intent", "payment_intent": "pi_paid_partial"},
								},
								{
									"id":         "inpay_open",
									"object":     "invoice_payment",
									"is_default": false,
									"status":     "open",
									"payment":    map[string]any{"type": "payment_intent", "payment_intent": "pi_open_3ds"},
								},
							},
						},
					},
				})
			case r.Method == http.MethodGet && r.URL.Path == "/v1/payment_intents/pi_open_3ds":
				retrievedPIs = append(retrievedPIs, "pi_open_3ds")
				writeJSONResponse(t, w, http.StatusOK, map[string]any{
					"id":            "pi_open_3ds",
					"object":        "payment_intent",
					"status":        "requires_action",
					"client_secret": "pi_open_3ds_secret_ok",
				})
			default:
				t.Errorf("unexpected Stripe request: %s %s", r.Method, r.URL.String())
				w.WriteHeader(http.StatusInternalServerError)
			}
		})
		billingRepo, _ := newTestBillingRepo(t, makeSub())
		ctrl := &StripeController{
			StripeClients:          ente.StripeClientPerAccount{ente.StripeUS: stripeClient},
			BillingRepo:            billingRepo,
			BillingPlansPerAccount: plans,
		}
		resp, err := ctrl.UpdateSubscription("price_200", userID)
		require.NoError(t, err)
		require.Equal(t, []string{"pi_open_3ds"}, retrievedPIs)
		require.Equal(t, ente.SubscriptionUpdateResponse{Status: "requires_action", ClientSecret: "pi_open_3ds_secret_ok"}, resp)
	})

	t.Run("reuses single detached context with deadline across multi-call update", func(t *testing.T) {
		var voided bool
		var deadlines []time.Time
		server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			switch {
			case r.Method == http.MethodGet && r.URL.Path == "/v1/subscriptions/"+subID:
				writeTestSubscriptionWithPM(t, w, subID, "price_50", "card")
			case r.Method == http.MethodPost && r.URL.Path == "/v1/subscriptions/"+subID:
				writeJSONResponse(t, w, http.StatusOK, map[string]any{
					"id":             subID,
					"object":         "subscription",
					"status":         "active",
					"pending_update": map[string]any{"expires_at": 1800000000},
					"latest_invoice": map[string]any{
						"id":     "in_declined_ctx",
						"object": "invoice",
						"status": "open",
						"payments": map[string]any{
							"object":   "list",
							"has_more": false,
							"data": []map[string]any{
								{
									"id":         "inpay_declined_ctx",
									"object":     "invoice_payment",
									"is_default": true,
									"status":     "open",
									"payment":    map[string]any{"type": "payment_intent", "payment_intent": "pi_declined_ctx"},
								},
							},
						},
					},
				})
			case r.Method == http.MethodGet && r.URL.Path == "/v1/payment_intents/pi_declined_ctx":
				writeJSONResponse(t, w, http.StatusOK, map[string]any{
					"id":     "pi_declined_ctx",
					"object": "payment_intent",
					"status": "requires_payment_method",
				})
			case r.Method == http.MethodPost && r.URL.Path == "/v1/invoices/in_declined_ctx/void":
				voided = true
				writeJSONResponse(t, w, http.StatusOK, map[string]any{
					"id":     "in_declined_ctx",
					"object": "invoice",
					"status": "void",
				})
			default:
				t.Errorf("unexpected Stripe request: %s %s", r.Method, r.URL.String())
				w.WriteHeader(http.StatusInternalServerError)
			}
		}))
		t.Cleanup(server.Close)
		httpClient := &http.Client{
			Transport: roundTripFunc(func(req *http.Request) (*http.Response, error) {
				deadline, ok := req.Context().Deadline()
				assert.True(t, ok)
				deadlines = append(deadlines, deadline)
				return server.Client().Transport.RoundTrip(req)
			}),
		}
		backend := stripe.GetBackendWithConfig(stripe.APIBackend, &stripe.BackendConfig{
			URL:               new(server.URL),
			HTTPClient:        httpClient,
			MaxNetworkRetries: stripe.Int64(0),
		})
		stripeClient := stripe.NewClient("sk_test", stripe.WithBackends(&stripe.Backends{API: backend}))
		billingRepo, _ := newTestBillingRepo(t, makeSub())
		ctrl := &StripeController{
			StripeClients:          ente.StripeClientPerAccount{ente.StripeUS: stripeClient},
			BillingRepo:            billingRepo,
			BillingPlansPerAccount: plans,
		}
		before := time.Now()
		resp, err := ctrl.UpdateSubscription("price_200", userID)
		require.NoError(t, err)
		require.Equal(t, ente.SubscriptionUpdateResponse{Status: "requires_payment_method"}, resp)
		require.True(t, voided)
		require.Len(t, deadlines, 4)
		for _, deadline := range deadlines {
			require.True(t, deadline.After(before))
			require.False(t, deadline.After(before.Add(stripeRequestTimeout+time.Second)))
			require.Equal(t, deadlines[0], deadline)
		}
	})
}

func TestStripeUpdateSubscriptionAllowIncompleteFlows(t *testing.T) {
	const userID = int64(2002)
	plans := testUSBillingPlans(
		ente.BillingPlan{ID: "50gb_monthly_v4", StripeID: "price_50_m", Storage: 50 * 1024 * 1024 * 1024},
		ente.BillingPlan{ID: "50gb_yearly_v4", StripeID: "price_50_y", Storage: 50 * 1024 * 1024 * 1024},
	)

	cases := []struct {
		name              string
		paymentMethodType string
		invoiceStatus     string
		piStatus          string
		piClientSecret    string
		noPaymentIntent   bool
		want              ente.SubscriptionUpdateResponse
	}{
		{name: "sepa paid", paymentMethodType: "sepa_debit", invoiceStatus: "paid", want: ente.SubscriptionUpdateResponse{Status: "success"}},
		{name: "sepa processing", paymentMethodType: "sepa_debit", invoiceStatus: "open", piStatus: "processing", want: ente.SubscriptionUpdateResponse{Status: "success"}},
		{name: "upi processing", paymentMethodType: "upi", invoiceStatus: "open", piStatus: "processing", want: ente.SubscriptionUpdateResponse{Status: "success"}},
		{name: "upi requires_action", paymentMethodType: "upi", invoiceStatus: "open", piStatus: "requires_action", piClientSecret: "pi_upi_secret_123", want: ente.SubscriptionUpdateResponse{Status: "requires_action", ClientSecret: "pi_upi_secret_123"}},
		{name: "upi requires_payment_method", paymentMethodType: "upi", invoiceStatus: "open", piStatus: "requires_payment_method", want: ente.SubscriptionUpdateResponse{Status: "requires_payment_method"}},
		{name: "upi credit downgrade without payment intent", paymentMethodType: "upi", invoiceStatus: "open", noPaymentIntent: true, want: ente.SubscriptionUpdateResponse{Status: "success"}},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			subID := "sub_async_" + tc.paymentMethodType
			sub := newTestStripeSub(2, userID, subID, "price_50_m", "cus_async", 50*1024*1024*1024)
			stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
				switch {
				case r.Method == http.MethodGet && r.URL.Path == "/v1/subscriptions/"+subID:
					writeTestSubscriptionWithPM(t, w, subID, "price_50_m", tc.paymentMethodType)
				case r.Method == http.MethodPost && r.URL.Path == "/v1/subscriptions/"+subID:
					assert.NoError(t, r.ParseForm())
					assert.Equal(t, "allow_incomplete", r.Form.Get("payment_behavior"))
					inv := map[string]any{
						"id":     "in_async",
						"object": "invoice",
						"status": tc.invoiceStatus,
					}
					if tc.invoiceStatus != "paid" && !tc.noPaymentIntent {
						inv["payments"] = map[string]any{
							"object": "list",
							"data": []map[string]any{
								{
									"id":         "inpay_1",
									"object":     "invoice_payment",
									"is_default": true,
									"status":     "open",
									"payment":    map[string]any{"type": "payment_intent", "payment_intent": "pi_async"},
								},
							},
						}
					}
					writeJSONResponse(t, w, http.StatusOK, map[string]any{
						"id":             subID,
						"object":         "subscription",
						"status":         "active",
						"latest_invoice": inv,
					})
				case r.Method == http.MethodGet && r.URL.Path == "/v1/invoice_payments":
					writeJSONResponse(t, w, http.StatusOK, map[string]any{"object": "list", "has_more": false, "data": []map[string]any{}})
				case r.Method == http.MethodGet && r.URL.Path == "/v1/payment_intents/pi_async":
					writeJSONResponse(t, w, http.StatusOK, map[string]any{
						"id":            "pi_async",
						"object":        "payment_intent",
						"status":        tc.piStatus,
						"client_secret": tc.piClientSecret,
					})
				default:
					t.Errorf("unexpected Stripe request: %s %s", r.Method, r.URL.String())
					w.WriteHeader(http.StatusInternalServerError)
				}
			})
			billingRepo, _ := newTestBillingRepo(t, sub)
			ctrl := &StripeController{
				StripeClients:          ente.StripeClientPerAccount{ente.StripeUS: stripeClient},
				BillingRepo:            billingRepo,
				BillingPlansPerAccount: plans,
			}
			resp, err := ctrl.UpdateSubscription("price_50_y", userID)
			require.NoError(t, err)
			require.Equal(t, tc.want, resp)
		})
	}
}

func TestStripeGetVerifiedSubscriptionAndOfferLineItems(t *testing.T) {
	const (
		userID    = int64(2003)
		periodEnd = int64(1790000000)
	)
	sub := &ente.Subscription{
		ID:                    3,
		UserID:                userID,
		ProductID:             ente.FreePlanProductID,
		OriginalTransactionID: ente.FreePlanTransactionID,
		PaymentProvider:       ente.Stripe,
		Attributes: ente.SubscriptionAttributes{
			CustomerID:           "cus_verify",
			StripeAccountCountry: ente.StripeUS,
		},
	}

	t.Run("reads item current_period_end", func(t *testing.T) {
		stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
			if r.Method == http.MethodGet && r.URL.Path == "/v1/checkout/sessions/cs_verify_1" {
				writeJSONResponse(t, w, http.StatusOK, map[string]any{
					"id":                  "cs_verify_1",
					"object":              "checkout.session",
					"client_reference_id": "2003",
					"subscription": map[string]any{
						"id":       "sub_verify_1",
						"object":   "subscription",
						"status":   "active",
						"customer": "cus_verify",
						"items": map[string]any{
							"object": "list",
							"data": []map[string]any{
								{
									"id":                 "si_1",
									"current_period_end": periodEnd,
									"price":              map[string]any{"id": "price_200_y"},
								},
							},
						},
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
			BillingPlansPerAccount: ente.BillingPlansPerAccount{
				ente.StripeUS: {
					"US": {{ID: "200gb_yearly_v4", StripeID: "price_200_y", Storage: 200 * 1024 * 1024 * 1024}},
				},
			},
		}
		verified, err := ctrl.GetVerifiedSubscription(userID, "cs_verify_1")
		require.NoError(t, err)
		require.Equal(t, "sub_verify_1", verified.OriginalTransactionID)
		require.Equal(t, "price_200_y", verified.ProductID)
		require.Equal(t, periodEnd*1000*1000, verified.ExpiryTime)
	})

	t.Run("guards nil subscription on checkout session", func(t *testing.T) {
		stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
			if r.Method == http.MethodGet && r.URL.Path == "/v1/checkout/sessions/cs_nil_sub" {
				writeJSONResponse(t, w, http.StatusOK, map[string]any{
					"id":                  "cs_nil_sub",
					"object":              "checkout.session",
					"client_reference_id": "2003",
					"subscription":        nil,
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
		_, err := ctrl.GetVerifiedSubscription(userID, "cs_nil_sub")
		require.Error(t, err)
	})

	t.Run("offer checkout resolves price via list line items", func(t *testing.T) {
		stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
			if r.Method == http.MethodGet && r.URL.Path == "/v1/checkout/sessions/cs_offer/line_items" {
				writeJSONResponse(t, w, http.StatusOK, map[string]any{
					"object":   "list",
					"has_more": false,
					"data": []map[string]any{
						{
							"id":     "li_1",
							"object": "item",
							"price":  map[string]any{"id": "price_offer_123"},
						},
					},
				})
				return
			}
			t.Errorf("unexpected Stripe request: %s %s", r.Method, r.URL.String())
			w.WriteHeader(http.StatusInternalServerError)
		})
		ctrl := &StripeController{
			StripeClients:   ente.StripeClientPerAccount{ente.StripeUS: stripeClient},
			OfferController: &offer.OfferController{},
		}
		rawSession, err := json.Marshal(map[string]any{
			"id":               "cs_offer",
			"object":           "checkout.session",
			"customer_details": map[string]any{"email": "buyer@example.com"},
		})
		require.NoError(t, err)

		err = ctrl.handleWebhookEvent(stripe.Event{
			ID:   "evt_offer",
			Type: "checkout.session.completed",
			Data: &stripe.EventData{Raw: rawSession},
		}, ente.StripeUS)
		require.ErrorIs(t, err, ente.ErrNotFound)
		require.Contains(t, err.Error(), "price_offer_123")
	})
}

func TestStripeInvoicePaidAndPaymentIntentFailed(t *testing.T) {
	t.Run("invoice.paid reads parent subscription_details", func(t *testing.T) {
		sub := &ente.Subscription{
			ID:                    4,
			UserID:                2004,
			ProductID:             "price_yearly",
			OriginalTransactionID: "sub_inv_paid",
			ExpiryTime:            1700000000000000,
			PaymentProvider:       ente.Stripe,
			Attributes:            ente.SubscriptionAttributes{CustomerID: "cus_1", StripeAccountCountry: ente.StripeUS},
		}
		const newPeriodEnd = int64(1750000000)
		stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
			if r.Method == http.MethodGet && r.URL.Path == "/v1/subscriptions/sub_inv_paid" {
				writeJSONResponse(t, w, http.StatusOK, map[string]any{
					"id":     "sub_inv_paid",
					"object": "subscription",
					"status": "active",
					"items": map[string]any{
						"object": "list",
						"data":   []map[string]any{{"id": "si_1", "current_period_end": newPeriodEnd, "price": map[string]any{"id": "price_yearly"}}},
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
		rawInv, err := json.Marshal(map[string]any{
			"id":     "in_inv_paid_1",
			"object": "invoice",
			"status": "paid",
			"parent": map[string]any{
				"type": "subscription_details",
				"subscription_details": map[string]any{
					"subscription": "sub_inv_paid",
				},
			},
		})
		require.NoError(t, err)
		err = ctrl.handleWebhookEvent(stripe.Event{
			ID:   "evt_inv_paid",
			Type: "invoice.paid",
			Data: &stripe.EventData{Raw: rawInv},
		}, ente.StripeUS)
		require.NoError(t, err)
		dbState.mu.Lock()
		defer dbState.mu.Unlock()
		require.Equal(t, newPeriodEnd*1000*1000, dbState.subscription.ExpiryTime)
		require.Len(t, dbState.logs, 1)
	})

	t.Run("invoice.paid ignores non-subscription invoice", func(t *testing.T) {
		ctrl := &StripeController{}
		rawInv, err := json.Marshal(map[string]any{"id": "in_oneoff", "object": "invoice", "status": "paid"})
		require.NoError(t, err)
		err = ctrl.handleWebhookEvent(stripe.Event{
			ID:   "evt_oneoff",
			Type: "invoice.paid",
			Data: &stripe.EventData{Raw: rawInv},
		}, ente.StripeUS)
		require.NoError(t, err)
	})

	t.Run("payment_intent.payment_failed resolves invoice via invoice_payments", func(t *testing.T) {
		sub := &ente.Subscription{
			ID:                    5,
			UserID:                2005,
			ProductID:             "price_yearly",
			OriginalTransactionID: "sub_pi_failed",
			ExpiryTime:            1700000000000000,
			PaymentProvider:       ente.Stripe,
			Attributes:            ente.SubscriptionAttributes{CustomerID: "cus_1", StripeAccountCountry: ente.StripeUS},
		}
		stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
			switch {
			case r.Method == http.MethodGet && r.URL.Path == "/v1/invoice_payments":
				assert.Equal(t, "pi_failed_1", r.URL.Query().Get("payment[payment_intent]"))
				assert.Equal(t, "payment_intent", r.URL.Query().Get("payment[type]"))
				writeJSONResponse(t, w, http.StatusOK, map[string]any{
					"object":   "list",
					"has_more": false,
					"data": []map[string]any{
						{"id": "inpay_1", "object": "invoice_payment", "invoice": "in_pi_failed"},
					},
				})
			case r.Method == http.MethodGet && r.URL.Path == "/v1/invoices/in_pi_failed":
				writeJSONResponse(t, w, http.StatusOK, map[string]any{
					"id":     "in_pi_failed",
					"object": "invoice",
					"status": "paid",
					"parent": map[string]any{
						"type":                 "subscription_details",
						"subscription_details": map[string]any{"subscription": "sub_pi_failed"},
					},
				})
			case r.Method == http.MethodGet && r.URL.Path == "/v1/subscriptions/sub_pi_failed":
				writeJSONResponse(t, w, http.StatusOK, map[string]any{
					"id":     "sub_pi_failed",
					"object": "subscription",
					"status": "active",
					"items": map[string]any{
						"object": "list",
						"data":   []map[string]any{{"id": "si_1", "price": map[string]any{"id": "price_yearly"}}},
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
			"id":     "pi_failed_1",
			"object": "payment_intent",
			"last_payment_error": map[string]any{
				"payment_method": map[string]any{"type": "upi"},
			},
		})
		require.NoError(t, err)
		err = ctrl.handleWebhookEvent(stripe.Event{
			ID:   "evt_pi_failed",
			Type: "payment_intent.payment_failed",
			Data: &stripe.EventData{Raw: rawPI},
		}, ente.StripeUS)
		require.NoError(t, err)
		dbState.mu.Lock()
		defer dbState.mu.Unlock()
		require.False(t, dbState.subscription.Attributes.IsCancelled)
		require.Len(t, dbState.logs, 1)
	})

	t.Run("payment_intent.payment_failed ignores non-invoice payment intent", func(t *testing.T) {
		stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
			if r.Method == http.MethodGet && r.URL.Path == "/v1/invoice_payments" {
				writeJSONResponse(t, w, http.StatusOK, map[string]any{"object": "list", "has_more": false, "data": []map[string]any{}})
				return
			}
			t.Errorf("unexpected Stripe request: %s %s", r.Method, r.URL.String())
			w.WriteHeader(http.StatusInternalServerError)
		})
		ctrl := &StripeController{
			StripeClients: ente.StripeClientPerAccount{ente.StripeUS: stripeClient},
		}
		rawPI, err := json.Marshal(map[string]any{
			"id":     "pi_standalone",
			"object": "payment_intent",
			"last_payment_error": map[string]any{
				"payment_method": map[string]any{"type": "upi"},
			},
		})
		require.NoError(t, err)
		err = ctrl.handleWebhookEvent(stripe.Event{
			ID:   "evt_standalone_pi",
			Type: "payment_intent.payment_failed",
			Data: &stripe.EventData{Raw: rawPI},
		}, ente.StripeUS)
		require.NoError(t, err)
	})

	t.Run("payment_intent.payment_failed prioritizes open invoice payment over canceled", func(t *testing.T) {
		sub := &ente.Subscription{
			ID:                    6,
			UserID:                2006,
			ProductID:             "price_yearly",
			OriginalTransactionID: "sub_open_pi",
			ExpiryTime:            1700000000000000,
			PaymentProvider:       ente.Stripe,
			Attributes:            ente.SubscriptionAttributes{CustomerID: "cus_1", StripeAccountCountry: ente.StripeUS},
		}
		var retrievedInvoices []string
		stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
			switch {
			case r.Method == http.MethodGet && r.URL.Path == "/v1/invoice_payments":
				writeJSONResponse(t, w, http.StatusOK, map[string]any{
					"object":   "list",
					"has_more": false,
					"data": []map[string]any{
						{"id": "inpay_canceled", "object": "invoice_payment", "status": "canceled", "invoice": "in_canceled_pi"},
						{"id": "inpay_open", "object": "invoice_payment", "status": "open", "is_default": true, "invoice": "in_open_pi"},
					},
				})
			case r.Method == http.MethodGet && r.URL.Path == "/v1/invoices/in_open_pi":
				retrievedInvoices = append(retrievedInvoices, "in_open_pi")
				writeJSONResponse(t, w, http.StatusOK, map[string]any{
					"id":     "in_open_pi",
					"object": "invoice",
					"status": "paid",
					"parent": map[string]any{
						"type":                 "subscription_details",
						"subscription_details": map[string]any{"subscription": "sub_open_pi"},
					},
				})
			case r.Method == http.MethodGet && r.URL.Path == "/v1/subscriptions/sub_open_pi":
				writeJSONResponse(t, w, http.StatusOK, map[string]any{
					"id":     "sub_open_pi",
					"object": "subscription",
					"status": "active",
					"items": map[string]any{
						"object": "list",
						"data":   []map[string]any{{"id": "si_1", "price": map[string]any{"id": "price_yearly"}}},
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
			"id":     "pi_multi_assoc",
			"object": "payment_intent",
			"last_payment_error": map[string]any{
				"payment_method": map[string]any{"type": "upi"},
			},
		})
		require.NoError(t, err)
		err = ctrl.handleWebhookEvent(stripe.Event{
			ID:   "evt_multi_assoc",
			Type: "payment_intent.payment_failed",
			Data: &stripe.EventData{Raw: rawPI},
		}, ente.StripeUS)
		require.NoError(t, err)
		require.Equal(t, []string{"in_open_pi"}, retrievedInvoices)
		dbState.mu.Lock()
		defer dbState.mu.Unlock()
		require.Len(t, dbState.logs, 1)
	})
}

func TestStripeCancelSubAndDeleteCustomer(t *testing.T) {
	t.Run("404 resource_missing marks canceled and deletes customer", func(t *testing.T) {
		var calls []string
		stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
			calls = append(calls, r.Method+" "+r.URL.Path)
			switch {
			case r.Method == http.MethodDelete && r.URL.Path == "/v1/subscriptions/sub_del_missing":
				writeJSONResponse(t, w, http.StatusNotFound, map[string]any{
					"error": map[string]any{"type": "invalid_request_error", "code": "resource_missing", "message": "No such subscription"},
				})
			case r.Method == http.MethodDelete && r.URL.Path == "/v1/customers/cus_del":
				writeJSONResponse(t, w, http.StatusOK, map[string]any{"id": "cus_del", "deleted": true})
			default:
				t.Errorf("unexpected Stripe request: %s %s", r.Method, r.URL.String())
				w.WriteHeader(http.StatusInternalServerError)
			}
		})
		sub := ente.Subscription{
			UserID:                2006,
			OriginalTransactionID: "sub_del_missing",
			Attributes:            ente.SubscriptionAttributes{CustomerID: "cus_del", StripeAccountCountry: ente.StripeUS},
		}
		subCopy := sub
		billingRepo, dbState := newTestBillingRepo(t, &subCopy)
		ctrl := &StripeController{
			StripeClients:     ente.StripeClientPerAccount{ente.StripeUS: stripeClient},
			BillingRepo:       billingRepo,
			DiscordController: &discord.DiscordController{},
		}
		var discordBuf strings.Builder
		prevOut := log.StandardLogger().Out
		log.StandardLogger().SetOutput(&discordBuf)
		defer log.StandardLogger().SetOutput(prevOut)

		var entryBuf strings.Builder
		testLogger := log.New()
		testLogger.SetOutput(&entryBuf)

		err := ctrl.CancelSubAndDeleteCustomer(sub, log.NewEntry(testLogger))
		require.NoError(t, err)
		require.Equal(t, []string{"DELETE /v1/subscriptions/sub_del_missing", "DELETE /v1/customers/cus_del"}, calls)
		require.Contains(t, entryBuf.String(), "level=warning")
		require.NotContains(t, discordBuf.String(), "Skipping sending Discord message")
		dbState.mu.Lock()
		defer dbState.mu.Unlock()
		require.True(t, dbState.subscription.Attributes.IsCancelled)
	})

	t.Run("404 without resource_missing returns error and skips customer delete", func(t *testing.T) {
		var calls []string
		stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
			calls = append(calls, r.Method+" "+r.URL.Path)
			if r.Method == http.MethodDelete && r.URL.Path == "/v1/subscriptions/sub_del_404" {
				writeJSONResponse(t, w, http.StatusNotFound, map[string]any{
					"error": map[string]any{"type": "invalid_request_error", "message": "not found"},
				})
				return
			}
			t.Errorf("unexpected Stripe request: %s %s", r.Method, r.URL.String())
			w.WriteHeader(http.StatusInternalServerError)
		})
		sub := ente.Subscription{
			UserID:                2010,
			OriginalTransactionID: "sub_del_404",
			Attributes:            ente.SubscriptionAttributes{CustomerID: "cus_del", StripeAccountCountry: ente.StripeUS},
		}
		subCopy := sub
		billingRepo, dbState := newTestBillingRepo(t, &subCopy)
		ctrl := &StripeController{
			StripeClients:     ente.StripeClientPerAccount{ente.StripeUS: stripeClient},
			BillingRepo:       billingRepo,
			DiscordController: &discord.DiscordController{},
		}
		err := ctrl.CancelSubAndDeleteCustomer(sub, log.NewEntry(log.New()))
		require.Error(t, err)
		require.Equal(t, []string{"DELETE /v1/subscriptions/sub_del_404"}, calls)
		dbState.mu.Lock()
		defer dbState.mu.Unlock()
		require.False(t, dbState.subscription.Attributes.IsCancelled)
	})

	t.Run("400 invalid_request_error confirms terminal status and deletes customer", func(t *testing.T) {
		for _, terminalStatus := range []string{"canceled", "incomplete_expired"} {
			t.Run(terminalStatus, func(t *testing.T) {
				var calls []string
				stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
					calls = append(calls, r.Method+" "+r.URL.Path)
					switch {
					case r.Method == http.MethodDelete && r.URL.Path == "/v1/subscriptions/sub_del_400_done":
						writeJSONResponse(t, w, http.StatusBadRequest, map[string]any{
							"error": map[string]any{"type": "invalid_request_error", "message": "cannot cancel"},
						})
					case r.Method == http.MethodGet && r.URL.Path == "/v1/subscriptions/sub_del_400_done":
						writeJSONResponse(t, w, http.StatusOK, map[string]any{
							"id":     "sub_del_400_done",
							"object": "subscription",
							"status": terminalStatus,
						})
					case r.Method == http.MethodDelete && r.URL.Path == "/v1/customers/cus_del":
						writeJSONResponse(t, w, http.StatusOK, map[string]any{"id": "cus_del", "deleted": true})
					default:
						t.Errorf("unexpected Stripe request: %s %s", r.Method, r.URL.String())
						w.WriteHeader(http.StatusInternalServerError)
					}
				})
				sub := ente.Subscription{
					UserID:                2011,
					OriginalTransactionID: "sub_del_400_done",
					Attributes:            ente.SubscriptionAttributes{CustomerID: "cus_del", StripeAccountCountry: ente.StripeUS},
				}
				subCopy := sub
				billingRepo, dbState := newTestBillingRepo(t, &subCopy)
				ctrl := &StripeController{
					StripeClients:     ente.StripeClientPerAccount{ente.StripeUS: stripeClient},
					BillingRepo:       billingRepo,
					DiscordController: &discord.DiscordController{},
				}
				var discordBuf strings.Builder
				prevOut := log.StandardLogger().Out
				log.StandardLogger().SetOutput(&discordBuf)
				defer log.StandardLogger().SetOutput(prevOut)

				var entryBuf strings.Builder
				testLogger := log.New()
				testLogger.SetOutput(&entryBuf)

				err := ctrl.CancelSubAndDeleteCustomer(sub, log.NewEntry(testLogger))
				require.NoError(t, err)
				require.Equal(t, []string{
					"DELETE /v1/subscriptions/sub_del_400_done",
					"GET /v1/subscriptions/sub_del_400_done",
					"DELETE /v1/customers/cus_del",
				}, calls)
				require.Contains(t, entryBuf.String(), "level=warning")
				require.NotContains(t, discordBuf.String(), "Skipping sending Discord message")
				dbState.mu.Lock()
				defer dbState.mu.Unlock()
				require.True(t, dbState.subscription.Attributes.IsCancelled)
			})
		}
	})

	t.Run("400 invalid_request_error aborts when subscription is active or retrieve fails", func(t *testing.T) {
		for _, tc := range []struct {
			name         string
			retrieveCode int
			retrieveBody map[string]any
		}{
			{
				name:         "active subscription",
				retrieveCode: http.StatusOK,
				retrieveBody: map[string]any{"id": "sub_del_400_active", "object": "subscription", "status": "active"},
			},
			{
				name:         "retrieve fails",
				retrieveCode: http.StatusInternalServerError,
				retrieveBody: map[string]any{"error": map[string]any{"type": "api_error", "message": "temporary error"}},
			},
		} {
			t.Run(tc.name, func(t *testing.T) {
				var calls []string
				stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
					calls = append(calls, r.Method+" "+r.URL.Path)
					switch {
					case r.Method == http.MethodDelete && r.URL.Path == "/v1/subscriptions/sub_del_400_active":
						writeJSONResponse(t, w, http.StatusBadRequest, map[string]any{
							"error": map[string]any{"type": "invalid_request_error", "message": "managed by schedule"},
						})
					case r.Method == http.MethodGet && r.URL.Path == "/v1/subscriptions/sub_del_400_active":
						writeJSONResponse(t, w, tc.retrieveCode, tc.retrieveBody)
					default:
						t.Errorf("unexpected Stripe request: %s %s", r.Method, r.URL.String())
						w.WriteHeader(http.StatusInternalServerError)
					}
				})
				sub := ente.Subscription{
					UserID:                2012,
					OriginalTransactionID: "sub_del_400_active",
					Attributes:            ente.SubscriptionAttributes{CustomerID: "cus_del", StripeAccountCountry: ente.StripeUS},
				}
				subCopy := sub
				billingRepo, dbState := newTestBillingRepo(t, &subCopy)
				ctrl := &StripeController{
					StripeClients:     ente.StripeClientPerAccount{ente.StripeUS: stripeClient},
					BillingRepo:       billingRepo,
					DiscordController: &discord.DiscordController{},
				}
				var discordBuf strings.Builder
				prevOut := log.StandardLogger().Out
				log.StandardLogger().SetOutput(&discordBuf)
				defer log.StandardLogger().SetOutput(prevOut)

				var entryBuf strings.Builder
				testLogger := log.New()
				testLogger.SetOutput(&entryBuf)

				err := ctrl.CancelSubAndDeleteCustomer(sub, log.NewEntry(testLogger))
				require.Error(t, err)
				require.Equal(t, []string{
					"DELETE /v1/subscriptions/sub_del_400_active",
					"GET /v1/subscriptions/sub_del_400_active",
				}, calls)
				require.Contains(t, entryBuf.String(), "level=error")
				require.Contains(t, discordBuf.String(), "Skipping sending Discord message")
				dbState.mu.Lock()
				defer dbState.mu.Unlock()
				require.False(t, dbState.subscription.Attributes.IsCancelled)
			})
		}
	})

	t.Run("missing subscription id returns error without calling stripe", func(t *testing.T) {
		var stripeCalled bool
		stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
			stripeCalled = true
			w.WriteHeader(http.StatusInternalServerError)
		})
		ctrl := &StripeController{
			StripeClients: ente.StripeClientPerAccount{ente.StripeUS: stripeClient},
		}
		sub := ente.Subscription{
			UserID:     2013,
			Attributes: ente.SubscriptionAttributes{CustomerID: "cus_del", StripeAccountCountry: ente.StripeUS},
		}
		err := ctrl.CancelSubAndDeleteCustomer(sub, log.NewEntry(log.New()))
		require.Error(t, err)
		require.False(t, stripeCalled)
	})

	t.Run("already canceled deletes customer and ignores resource_missing", func(t *testing.T) {
		stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
			if r.Method == http.MethodDelete && r.URL.Path == "/v1/customers/cus_missing" {
				writeJSONResponse(t, w, http.StatusNotFound, map[string]any{
					"error": map[string]any{"type": "invalid_request_error", "code": "resource_missing", "message": "No such customer"},
				})
				return
			}
			t.Errorf("unexpected Stripe request: %s %s", r.Method, r.URL.String())
			w.WriteHeader(http.StatusInternalServerError)
		})
		ctrl := &StripeController{
			StripeClients: ente.StripeClientPerAccount{ente.StripeUS: stripeClient},
		}
		sub := ente.Subscription{
			UserID:                2007,
			OriginalTransactionID: "sub_done",
			Attributes:            ente.SubscriptionAttributes{CustomerID: "cus_missing", IsCancelled: true, StripeAccountCountry: ente.StripeUS},
		}
		err := ctrl.CancelSubAndDeleteCustomer(sub, log.NewEntry(log.New()))
		require.NoError(t, err)
	})

	t.Run("non-stripe error does not panic", func(t *testing.T) {
		ctrl := &StripeController{
			StripeClients: ente.StripeClientPerAccount{
				ente.StripeUS: stripe.NewClient("sk_test", stripe.WithBackends(&stripe.Backends{
					API: stripe.GetBackendWithConfig(stripe.APIBackend, &stripe.BackendConfig{
						URL:               new("http://127.0.0.1:1"),
						HTTPClient:        &http.Client{Timeout: 50 * time.Millisecond},
						MaxNetworkRetries: stripe.Int64(0),
					}),
				})),
			},
		}
		sub := ente.Subscription{
			UserID:                2008,
			OriginalTransactionID: "sub_net_err",
			Attributes:            ente.SubscriptionAttributes{CustomerID: "cus_net", StripeAccountCountry: ente.StripeUS},
		}
		require.NotPanics(t, func() {
			err := ctrl.CancelSubAndDeleteCustomer(sub, log.NewEntry(log.New()))
			require.Error(t, err)
		})
	})

	t.Run("handleStripeError does not panic on non-stripe error", func(t *testing.T) {
		ctrl := &StripeController{}
		rawErr := errors.New("network error")
		require.NotPanics(t, func() {
			err := ctrl.handleStripeError(rawErr, 1, "test")
			require.ErrorIs(t, err, rawErr)
		})
	})

	t.Run("already canceled deletes customer successfully", func(t *testing.T) {
		var deleted bool
		stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
			if r.Method == http.MethodDelete && r.URL.Path == "/v1/customers/cus_ok" {
				deleted = true
				writeJSONResponse(t, w, http.StatusOK, map[string]any{"id": "cus_ok", "deleted": true})
				return
			}
			t.Errorf("unexpected Stripe request: %s %s", r.Method, r.URL.String())
			w.WriteHeader(http.StatusInternalServerError)
		})
		ctrl := &StripeController{
			StripeClients:  ente.StripeClientPerAccount{ente.StripeUS: stripeClient},
			CommonBillCtrl: &commonbilling.Controller{},
		}
		sub := ente.Subscription{
			UserID:                2009,
			OriginalTransactionID: "sub_ok",
			Attributes:            ente.SubscriptionAttributes{CustomerID: "cus_ok", IsCancelled: true, StripeAccountCountry: ente.StripeUS},
		}
		err := ctrl.CancelSubAndDeleteCustomer(sub, log.NewEntry(log.New()))
		require.NoError(t, err)
		require.True(t, deleted)
	})
}

func TestStripeHandleWebhookEventNilDataReturnsError(t *testing.T) {
	ctrl := &StripeController{}
	for _, eventType := range []stripe.EventType{
		"checkout.session.completed",
		"customer.subscription.updated",
		"customer.subscription.deleted",
		"invoice.paid",
		"payment_intent.payment_failed",
	} {
		t.Run(string(eventType), func(t *testing.T) {
			require.NotPanics(t, func() {
				err := ctrl.handleWebhookEvent(stripe.Event{
					ID:   "evt_nil_data",
					Type: eventType,
				}, ente.StripeUS)
				require.Error(t, err)
				require.Contains(t, err.Error(), "missing event data")
			})
		})
	}
}

func TestStripeUpdateSubscriptionAllowIncompleteEmptyExpandedPaymentsSkipsList(t *testing.T) {
	const (
		userID = int64(2010)
		subID  = "sub_upi_empty_payments"
	)
	plans := testUSBillingPlans(
		ente.BillingPlan{ID: "50gb_monthly_v4", StripeID: "price_50_m", Storage: 50 * 1024 * 1024 * 1024},
		ente.BillingPlan{ID: "50gb_yearly_v4", StripeID: "price_50_y", Storage: 50 * 1024 * 1024 * 1024},
	)
	sub := newTestStripeSub(20, userID, subID, "price_50_m", "cus_upi", 50*1024*1024*1024)
	stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
		switch {
		case r.Method == http.MethodGet && r.URL.Path == "/v1/subscriptions/"+subID:
			writeTestSubscriptionWithPM(t, w, subID, "price_50_m", "upi")
		case r.Method == http.MethodPost && r.URL.Path == "/v1/subscriptions/"+subID:
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"id":     subID,
				"object": "subscription",
				"status": "active",
				"latest_invoice": map[string]any{
					"id":     "in_empty_payments",
					"object": "invoice",
					"status": "open",
					"payments": map[string]any{
						"object":   "list",
						"has_more": false,
						"data":     []map[string]any{},
					},
				},
			})
		default:
			t.Errorf("unexpected Stripe request: %s %s", r.Method, r.URL.String())
			w.WriteHeader(http.StatusInternalServerError)
		}
	})
	billingRepo, _ := newTestBillingRepo(t, sub)
	ctrl := &StripeController{
		StripeClients:          ente.StripeClientPerAccount{ente.StripeUS: stripeClient},
		BillingRepo:            billingRepo,
		BillingPlansPerAccount: plans,
	}
	resp, err := ctrl.UpdateSubscription("price_50_y", userID)
	require.NoError(t, err)
	require.Equal(t, ente.SubscriptionUpdateResponse{Status: "success"}, resp)
}

func TestStripeUpdateSubscriptionCancellationStatus(t *testing.T) {
	const (
		userID = int64(2020)
		subID  = "sub_reactivate_ctx"
	)

	sub := newTestStripeSub(21, userID, subID, "price_50_m", "cus_ctx", 50*1024*1024*1024)
	sub.Attributes.IsCancelled = true

	var observedDeadline time.Time
	var hasDeadline bool
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodPost && r.URL.Path == "/v1/subscriptions/"+subID {
			assert.NoError(t, r.ParseForm())
			assert.Equal(t, "false", r.Form.Get("cancel_at_period_end"))
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"id":                   subID,
				"object":               "subscription",
				"status":               "active",
				"cancel_at_period_end": false,
			})
			return
		}
		t.Errorf("unexpected Stripe request: %s %s", r.Method, r.URL.String())
		w.WriteHeader(http.StatusInternalServerError)
	}))
	t.Cleanup(server.Close)
	httpClient := &http.Client{
		Transport: roundTripFunc(func(req *http.Request) (*http.Response, error) {
			observedDeadline, hasDeadline = req.Context().Deadline()
			return server.Client().Transport.RoundTrip(req)
		}),
	}
	backend := stripe.GetBackendWithConfig(stripe.APIBackend, &stripe.BackendConfig{
		URL:               new(server.URL),
		HTTPClient:        httpClient,
		MaxNetworkRetries: stripe.Int64(0),
	})
	stripeClient := stripe.NewClient("sk_test", stripe.WithBackends(&stripe.Backends{API: backend}))

	billingRepo, dbState := newTestBillingRepo(t, sub)
	ctrl := &StripeController{
		StripeClients: ente.StripeClientPerAccount{ente.StripeUS: stripeClient},
		BillingRepo:   billingRepo,
	}

	before := time.Now()
	updated, err := ctrl.UpdateSubscriptionCancellationStatus(userID, false)
	require.NoError(t, err)
	require.False(t, updated.Attributes.IsCancelled)
	require.True(t, hasDeadline)
	require.True(t, observedDeadline.After(before))
	require.False(t, observedDeadline.After(before.Add(stripeRequestTimeout+time.Second)))

	dbState.mu.Lock()
	defer dbState.mu.Unlock()
	require.False(t, dbState.subscription.Attributes.IsCancelled)
	require.Equal(t, 1, dbState.cancelUpdates)
}

func TestStripeUpdateBillingEmail(t *testing.T) {
	var updatedEmail string
	var observedDeadline time.Time
	var hasDeadline bool
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		assert.Equal(t, http.MethodPost, r.Method)
		assert.Equal(t, "/v1/customers/cus_1", r.URL.Path)
		assert.NoError(t, r.ParseForm())
		updatedEmail = r.Form.Get("email")
		writeJSONResponse(t, w, http.StatusOK, map[string]any{
			"id":     "cus_1",
			"object": "customer",
			"email":  updatedEmail,
		})
	}))
	t.Cleanup(server.Close)
	httpClient := &http.Client{
		Transport: roundTripFunc(func(req *http.Request) (*http.Response, error) {
			observedDeadline, hasDeadline = req.Context().Deadline()
			return server.Client().Transport.RoundTrip(req)
		}),
	}
	backend := stripe.GetBackendWithConfig(stripe.APIBackend, &stripe.BackendConfig{
		URL:               new(server.URL),
		HTTPClient:        httpClient,
		MaxNetworkRetries: stripe.Int64(0),
	})
	stripeClient := stripe.NewClient("sk_test", stripe.WithBackends(&stripe.Backends{API: backend}))
	ctrl := &StripeController{
		StripeClients: ente.StripeClientPerAccount{ente.StripeUS: stripeClient},
	}
	sub := ente.Subscription{
		Attributes: ente.SubscriptionAttributes{
			CustomerID:           "cus_1",
			StripeAccountCountry: ente.StripeUS,
		},
	}

	before := time.Now()
	err := ctrl.UpdateBillingEmail(sub, "new@example.com")
	require.NoError(t, err)
	require.Equal(t, "new@example.com", updatedEmail)
	require.True(t, hasDeadline)
	require.True(t, observedDeadline.After(before))
	require.False(t, observedDeadline.After(before.Add(stripeRequestTimeout+time.Second)))
}

func TestNewStripeContext(t *testing.T) {
	before := time.Now()
	ctx, cancel := newStripeContext()
	require.NoError(t, ctx.Err())

	deadline, ok := ctx.Deadline()
	require.True(t, ok)
	require.True(t, deadline.After(before))
	require.False(t, deadline.After(before.Add(stripeRequestTimeout+time.Second)))

	cancel()
	require.ErrorIs(t, ctx.Err(), context.Canceled)
}

func TestInvoicePaymentPickerPrioritizesDefaultNonCanceledWhenNoOpen(t *testing.T) {
	t.Run("prefers later default paid over earlier non-default paid", func(t *testing.T) {
		var picker invoicePaymentPicker
		require.False(t, picker.add(&stripe.InvoicePayment{Status: "paid", IsDefault: false}, "pi_non_default_paid"))
		require.False(t, picker.add(&stripe.InvoicePayment{Status: "paid", IsDefault: true}, "pi_default_paid"))
		require.Equal(t, "pi_default_paid", picker.pick())
	})

	t.Run("prefers open over default paid", func(t *testing.T) {
		var picker invoicePaymentPicker
		require.False(t, picker.add(&stripe.InvoicePayment{Status: "paid", IsDefault: true}, "pi_default_paid"))
		require.False(t, picker.add(&stripe.InvoicePayment{Status: "open", IsDefault: false}, "pi_open"))
		require.Equal(t, "pi_open", picker.pick())
	})

	t.Run("stops early on default open", func(t *testing.T) {
		var picker invoicePaymentPicker
		require.True(t, picker.add(&stripe.InvoicePayment{Status: "open", IsDefault: true}, "pi_default_open"))
		require.Equal(t, "pi_default_open", picker.pick())
	})
}

func TestStripeWebhookSignedNotifications(t *testing.T) {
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
			userID:       3010,
			subID:        "sub_signed_us",
			customerID:   "cus_signed_us",
			newPeriodEnd: 1731000000,
			handle:       (*StripeController).HandleUSNotification,
		},
		{
			name:         "IN",
			country:      ente.StripeIN,
			secret:       inSecret,
			userID:       3011,
			subID:        "sub_signed_in",
			customerID:   "cus_signed_in",
			newPeriodEnd: 1732000000,
			handle:       (*StripeController).HandleINNotification,
		},
	} {
		t.Run(tc.name, func(t *testing.T) {
			const initialExpiry int64 = 1700000000000000
			sub := &ente.Subscription{
				ID:                    30,
				UserID:                tc.userID,
				ProductID:             "price_yearly",
				Storage:               50 * 1024 * 1024 * 1024,
				OriginalTransactionID: tc.subID,
				ExpiryTime:            initialExpiry,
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
				"id":          "evt_matching_ver",
				"object":      "event",
				"api_version": stripe.APIVersion,
				"type":        "invoice.paid",
				"data": map[string]any{
					"object": map[string]any{
						"id":     "in_signed",
						"object": "invoice",
						"status": "paid",
						"parent": map[string]any{
							"type": "subscription_details",
							"subscription_details": map[string]any{
								"subscription": tc.subID,
							},
						},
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

func TestStripeCustomerSubscriptionUpdatedReadsItemPeriodEnd(t *testing.T) {
	sub := &ente.Subscription{
		ID:                    40,
		UserID:                3020,
		ProductID:             "price_old",
		Storage:               50 * 1024 * 1024 * 1024,
		OriginalTransactionID: "sub_upd_item",
		ExpiryTime:            1700000000000000,
		PaymentProvider:       ente.Stripe,
		Attributes: ente.SubscriptionAttributes{
			CustomerID:           "cus_upd_1",
			StripeAccountCountry: ente.StripeUS,
		},
	}
	const newPeriodEnd int64 = 1740000000
	stripeClient := newTestStripeClient(t, func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodGet && r.URL.Path == "/v1/subscriptions/sub_upd_item" {
			writeJSONResponse(t, w, http.StatusOK, map[string]any{
				"id":                     "sub_upd_item",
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
		"id":       "sub_upd_item",
		"object":   "subscription",
		"status":   "active",
		"customer": "cus_upd_1",
		"items": map[string]any{
			"object": "list",
			"data": []map[string]any{
				{
					"id":                 "si_1",
					"current_period_end": newPeriodEnd,
					"price":              map[string]any{"id": "price_new"},
				},
			},
		},
	})
	require.NoError(t, err)

	err = ctrl.handleWebhookEvent(stripe.Event{
		ID:   "evt_sub_upd_item",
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
