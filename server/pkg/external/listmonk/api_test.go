package listmonk

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"net/http/httptrace"
	"reflect"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/stretchr/testify/require"
)

func TestListSubscribersPreservesPreferencesAndLegacyIDs(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodGet || r.URL.Path != "/api/subscribers" {
			t.Errorf("unexpected request: %s %s", r.Method, r.URL.Path)
		}
		query := r.URL.Query()
		if query.Get("order") != "ASC" || query.Get("page") != "2" || query.Get("per_page") != "3" {
			t.Errorf("unexpected pagination: %s", r.URL.RawQuery)
		}
		_, _ = io.WriteString(w, `{"data":{"total":7,"page":2,"per_page":3,"results":[
			{"email":"member@example.test","status":"enabled","lists":[{"id":18,"subscription_status":"unsubscribed","optin":"single"}]},
			{"email":"legacy@example.test","status":"blocklisted","list_ids":[19]},
			{"email":"ids-only@example.test","lists":[20]}
		]}}`)
	}))
	defer server.Close()

	got, err := ListSubscribers(server.URL+"/api/subscribers?order=ASC", "user", "pass", 2, 3)
	if err != nil {
		t.Fatal(err)
	}
	want := SubscribersPage{
		Total: 7, Page: 2, PerPage: 3,
		Results: []Subscriber{
			{
				Email: "member@example.test", Status: "enabled", ListIDs: []int{18},
				Lists: []SubscriberList{{ID: 18, Status: "unsubscribed", OptIn: "single"}},
			},
			{Email: "legacy@example.test", Status: "blocklisted", ListIDs: []int{19}},
			{Email: "ids-only@example.test", ListIDs: []int{20}},
		},
	}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("subscriber page = %+v, want %+v", got, want)
	}
}

func TestGetSubscriberIDReturnsStatusError(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusUnauthorized)
		_, _ = w.Write([]byte("auth failed"))
	}))
	defer server.Close()

	_, err := GetSubscriberID(server.URL, "user", "pass", "missing@example.com")
	if err == nil {
		t.Fatal("expected error")
	}
	if errors.Is(err, ErrSubscriberNotFound) {
		t.Fatal("status failure was reported as subscriber not found")
	}
	if !strings.Contains(err.Error(), "status 401") {
		t.Fatalf("err = %v, want status 401", err)
	}
}

func TestClientGetList(t *testing.T) {
	var calls atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		calls.Add(1)
		switch r.URL.Path {
		case "/api/lists/42":
			_, _ = io.WriteString(w, `{"data":{"id":42,"uuid":"u-42","name":"Dynamic","type":"private","optin":"single","status":"active"}}`)
		case "/api/lists/99":
			w.WriteHeader(http.StatusNotFound)
			_, _ = io.WriteString(w, `{"message":"list not found for leaked@example.com"}`)
		default:
			w.WriteHeader(http.StatusInternalServerError)
		}
	}))
	defer server.Close()

	client := NewClient(Credentials{BaseURL: server.URL + "/", Username: "u", Password: "p"})
	client.RetryBackoff = 0

	_, err := client.GetList(context.Background(), 0)
	require.Error(t, err)
	require.Zero(t, calls.Load())

	got, err := client.GetList(context.Background(), 42)
	require.NoError(t, err)
	require.Equal(t, List{ID: 42, UUID: "u-42", Name: "Dynamic", Type: "private", OptIn: "single", Status: "active"}, got)

	_, err = client.GetList(context.Background(), 99)
	require.ErrorIs(t, err, ErrListNotFound)
	require.NotContains(t, err.Error(), "leaked@example.com")
}

func TestClientListSubscribers(t *testing.T) {
	mode := "ok"
	var calls atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		calls.Add(1)
		switch mode {
		case "forbidden":
			w.WriteHeader(http.StatusForbidden)
			_, _ = io.WriteString(w, `{"message":"forbidden"}`)
		case "invalid_lists":
			_, _ = io.WriteString(w, `{"data":{"total":1,"page":1,"per_page":10,"results":[{"id":1,"email":"bad@example.test","lists":[20]}]}}`)
		default:
			q := r.URL.Query()
			require.Equal(t, "subscribers.id > 10", q.Get("query"))
			require.Equal(t, "1", q.Get("page"))
			require.Equal(t, "5", q.Get("per_page"))
			require.Equal(t, "asc", q.Get("order"))
			_, _ = io.WriteString(w, `{"data":{"total":2,"page":1,"per_page":5,"results":[
				{"id":11,"email":"a@example.test","status":"enabled","lists":[{"id":18,"subscription_status":"confirmed","optin":"single"}]},
				{"id":12,"email":"b@example.test","status":"blocklisted","lists":null}
			]}}`)
		}
	}))
	defer server.Close()

	client := NewClient(Credentials{BaseURL: server.URL, Username: "u", Password: "p"})
	client.RetryBackoff = 0

	var reusedFlags []bool
	tracedCtx := httptrace.WithClientTrace(context.Background(), &httptrace.ClientTrace{
		GotConn: func(info httptrace.GotConnInfo) {
			reusedFlags = append(reusedFlags, info.Reused)
		},
	})

	opts := ListSubscribersOptions{Page: 3, PerPage: 5, Order: "asc", AfterID: 10}
	got, err := client.ListSubscribers(tracedCtx, opts)
	require.NoError(t, err)
	require.Equal(t, SubscribersPage{
		Total: 2, Page: 1, PerPage: 5,
		Results: []Subscriber{
			{ID: 11, Email: "a@example.test", Status: "enabled", Lists: []SubscriberList{{ID: 18, Status: "confirmed", OptIn: "single"}}},
			{ID: 12, Email: "b@example.test", Status: "blocklisted"},
		},
	}, got)

	_, err = client.ListSubscribers(tracedCtx, opts)
	require.NoError(t, err)
	require.Equal(t, []bool{false, true}, reusedFlags)

	mode = "invalid_lists"
	calls.Store(0)
	_, err = client.ListSubscribers(context.Background(), opts)
	require.Error(t, err)
	require.Equal(t, int32(1), calls.Load())

	mode = "forbidden"
	calls.Store(0)
	_, err = client.ListSubscribers(context.Background(), opts)
	require.ErrorIs(t, err, ErrForbidden)
	require.Equal(t, int32(1), calls.Load())
}

func TestClientAddAndRemoveConfirmedSubscribers(t *testing.T) {
	var requests []map[string]interface{}
	forbid := false
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		require.Equal(t, http.MethodPut, r.Method)
		require.Equal(t, "/api/subscribers/query/lists", r.URL.Path)
		if forbid {
			w.WriteHeader(http.StatusForbidden)
			_, _ = io.WriteString(w, `{"message":"forbidden"}`)
			return
		}
		var parsed map[string]interface{}
		require.NoError(t, json.NewDecoder(r.Body).Decode(&parsed))
		requests = append(requests, parsed)
		_, _ = io.WriteString(w, `{"data":true}`)
	}))
	defer server.Close()

	client := NewClient(Credentials{BaseURL: server.URL, Username: "u", Password: "p"})
	client.RetryBackoff = 0

	require.NoError(t, client.AddSubscribersToList(context.Background(), nil, 15))
	require.NoError(t, client.RemoveConfirmedSubscribersFromList(context.Background(), []int{}, 15))
	require.Error(t, client.AddSubscribersToList(context.Background(), []int{1}, 0))
	require.Error(t, client.AddSubscribersToList(context.Background(), []int{0}, 10))
	require.Error(t, client.RemoveConfirmedSubscribersFromList(context.Background(), []int{1}, -1))
	require.Error(t, client.RemoveConfirmedSubscribersFromList(context.Background(), []int{-2}, 10))
	require.Empty(t, requests)

	require.NoError(t, client.AddSubscribersToList(context.Background(), []int{1, 2}, 15))
	require.NoError(t, client.RemoveConfirmedSubscribersFromList(context.Background(), []int{3, 4}, 15))
	require.Len(t, requests, 2)

	require.Equal(t, map[string]interface{}{
		"query":           "subscribers.id IN (1,2)",
		"action":          "add",
		"target_list_ids": []interface{}{float64(15)},
		"status":          "confirmed",
	}, requests[0])
	require.Equal(t, map[string]interface{}{
		"query":               "subscribers.id IN (3,4)",
		"action":              "remove",
		"target_list_ids":     []interface{}{float64(15)},
		"list_ids":            []interface{}{float64(15)},
		"subscription_status": "confirmed",
	}, requests[1])

	forbid = true
	err := client.AddSubscribersToList(context.Background(), []int{1}, 15)
	require.ErrorIs(t, err, ErrForbidden)
}

func TestClientRetries(t *testing.T) {
	t.Run("retries 500, 429, truncated stream, and per-request timeout", func(t *testing.T) {
		for _, tc := range []struct {
			name    string
			timeout time.Duration
			handler func(attempt int, w http.ResponseWriter)
		}{
			{
				name: "500 then 200",
				handler: func(attempt int, w http.ResponseWriter) {
					if attempt == 1 {
						w.WriteHeader(http.StatusInternalServerError)
						return
					}
					_, _ = io.WriteString(w, `{"data":{"id":10,"status":"active"}}`)
				},
			},
			{
				name: "429 then 200",
				handler: func(attempt int, w http.ResponseWriter) {
					if attempt == 1 {
						w.WriteHeader(http.StatusTooManyRequests)
						return
					}
					_, _ = io.WriteString(w, `{"data":{"id":10,"status":"active"}}`)
				},
			},
			{
				name: "truncated transport stream then 200",
				handler: func(attempt int, w http.ResponseWriter) {
					if attempt == 1 {
						hj, ok := w.(http.Hijacker)
						require.True(t, ok)
						conn, buf, err := hj.Hijack()
						require.NoError(t, err)
						_, _ = buf.WriteString("HTTP/1.1 200 OK\r\nContent-Length: 200\r\nContent-Type: application/json\r\n\r\n{\"data\":{")
						_ = buf.Flush()
						_ = conn.Close()
						return
					}
					_, _ = io.WriteString(w, `{"data":{"id":10,"status":"active"}}`)
				},
			},
			{
				name:    "request timeout then 200",
				timeout: 25 * time.Millisecond,
				handler: func(attempt int, w http.ResponseWriter) {
					if attempt == 1 {
						time.Sleep(60 * time.Millisecond)
					}
					_, _ = io.WriteString(w, `{"data":{"id":10,"status":"active"}}`)
				},
			},
		} {
			t.Run(tc.name, func(t *testing.T) {
				var attempts atomic.Int32
				server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
					n := int(attempts.Add(1))
					tc.handler(n, w)
				}))
				defer server.Close()

				client := NewClient(Credentials{BaseURL: server.URL, Username: "u", Password: "p"})
				client.RetryBackoff = 0
				if tc.timeout > 0 {
					client.HTTPClient = &http.Client{Timeout: tc.timeout}
				}

				got, err := client.GetList(context.Background(), 10)
				require.NoError(t, err)
				require.Equal(t, 10, got.ID)
				require.Equal(t, int32(2), attempts.Load())
			})
		}
	})

	t.Run("does not retry 4xx, malformed or empty 200 body, or expired parent context", func(t *testing.T) {
		for _, tc := range []struct {
			name   string
			status int
			body   string
		}{
			{name: "400", status: http.StatusBadRequest},
			{name: "403", status: http.StatusForbidden},
			{name: "404", status: http.StatusNotFound},
			{name: "empty 200", status: http.StatusOK, body: ""},
			{name: "invalid json 200", status: http.StatusOK, body: "{bad"},
		} {
			t.Run(tc.name, func(t *testing.T) {
				var attempts atomic.Int32
				server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
					attempts.Add(1)
					w.WriteHeader(tc.status)
					_, _ = io.WriteString(w, tc.body)
				}))
				defer server.Close()

				client := NewClient(Credentials{BaseURL: server.URL, Username: "u", Password: "p"})
				client.RetryBackoff = 0

				_, err := client.GetList(context.Background(), 10)
				require.Error(t, err)
				require.Equal(t, int32(1), attempts.Load())
			})
		}

		var attempts atomic.Int32
		server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			attempts.Add(1)
			w.WriteHeader(http.StatusInternalServerError)
		}))
		defer server.Close()

		client := NewClient(Credentials{BaseURL: server.URL, Username: "u", Password: "p"})
		client.RetryBackoff = 0

		sentinel := errors.New("parent run timed out")
		ctx, cancel := context.WithTimeoutCause(context.Background(), time.Nanosecond, sentinel)
		defer cancel()
		<-ctx.Done()

		_, err := client.GetList(ctx, 10)
		require.ErrorIs(t, err, sentinel)
		require.Zero(t, attempts.Load())
	})
}
