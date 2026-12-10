package listmonk

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"

	"github.com/ente/stacktrace"
)

type Credentials struct {
	BaseURL  string
	Username string
	Password string
}

const (
	listmonkRequestTimeout     = 60 * time.Second
	defaultClientRetryAttempts = 2
	defaultClientRetryBackoff  = 500 * time.Millisecond
)

var ErrSubscriberNotFound = errors.New("subscriber not found")
var ErrListNotFound = errors.New("list not found")
var ErrForbidden = errors.New("forbidden")

type APIError struct {
	Op         string
	StatusCode int
	Err        error
}

func (e *APIError) Error() string {
	return fmt.Sprintf("listmonk %s failed with status %d", e.Op, e.StatusCode)
}

func (e *APIError) Unwrap() error {
	return e.Err
}

type List struct {
	ID     int    `json:"id"`
	UUID   string `json:"uuid"`
	Name   string `json:"name"`
	Type   string `json:"type"`
	OptIn  string `json:"optin"`
	Status string `json:"status"`
}

type ListSubscribersOptions struct {
	Page    int
	PerPage int
	Order   string
	AfterID int
}

type Subscriber struct {
	ID      int
	Email   string
	Status  string
	ListIDs []int
	Lists   []SubscriberList
}

type SubscriberList struct {
	ID     int    `json:"id"`
	Status string `json:"subscription_status"`
	OptIn  string `json:"optin"`
}

type SubscribersPage struct {
	Results []Subscriber
	Total   int
	Page    int
	PerPage int
}

func GetSubscriberID(endpoint string, username string, password string, subscriberEmail string) (int, error) {
	type SubscriberResponse struct {
		Data struct {
			Results []struct {
				ID int `json:"id"`
			} `json:"results"`
		} `json:"data"`
	}

	// Escape single quotes to prevent SQL-like injection in Listmonk's query syntax
	sanitizedEmail := strings.ReplaceAll(subscriberEmail, "'", "''")
	queryParams := url.Values{}
	queryParams.Set("query", fmt.Sprintf("subscribers.email = '%s'", sanitizedEmail))

	endpointURL, err := url.Parse(endpoint)
	if err != nil {
		return 0, stacktrace.Propagate(err, "")
	}
	endpointURL.RawQuery = queryParams.Encode()

	req, err := http.NewRequest("GET", endpointURL.String(), nil)
	if err != nil {
		return 0, stacktrace.Propagate(err, "")
	}

	req.SetBasicAuth(username, password)

	client := &http.Client{Timeout: listmonkRequestTimeout}
	resp, err := client.Do(req)
	if err != nil {
		return 0, stacktrace.Propagate(err, "")
	}
	defer resp.Body.Close()

	body, err := io.ReadAll(resp.Body)
	if err != nil {
		return 0, stacktrace.Propagate(err, "")
	}
	if resp.StatusCode != http.StatusOK {
		return 0, stacktrace.Propagate(
			fmt.Errorf("listmonk request failed with status %d: %s", resp.StatusCode, strings.TrimSpace(string(body))),
			"",
		)
	}

	var subscriberResp SubscriberResponse
	if err := json.Unmarshal(body, &subscriberResp); err != nil {
		return 0, stacktrace.Propagate(err, "")
	}

	if len(subscriberResp.Data.Results) == 0 {
		return 0, stacktrace.Propagate(ErrSubscriberNotFound, "")
	}

	id := subscriberResp.Data.Results[0].ID

	return id, nil
}

func ListSubscribers(endpoint string, username string, password string, page int, perPage int) (SubscribersPage, error) {
	type subscriberResponse struct {
		Data struct {
			Results []map[string]json.RawMessage `json:"results"`
			Total   int                          `json:"total"`
			Page    int                          `json:"page"`
			PerPage int                          `json:"per_page"`
		} `json:"data"`
	}

	endpointURL, err := url.Parse(endpoint)
	if err != nil {
		return SubscribersPage{}, stacktrace.Propagate(err, "")
	}

	queryParams := endpointURL.Query()
	queryParams.Set("page", strconv.Itoa(page))
	queryParams.Set("per_page", strconv.Itoa(perPage))
	endpointURL.RawQuery = queryParams.Encode()

	req, err := http.NewRequest("GET", endpointURL.String(), nil)
	if err != nil {
		return SubscribersPage{}, stacktrace.Propagate(err, "")
	}
	req.SetBasicAuth(username, password)

	client := &http.Client{Timeout: listmonkRequestTimeout}
	resp, err := client.Do(req)
	if err != nil {
		return SubscribersPage{}, stacktrace.Propagate(err, "")
	}
	defer resp.Body.Close()

	body, err := io.ReadAll(resp.Body)
	if err != nil {
		return SubscribersPage{}, stacktrace.Propagate(err, "")
	}
	if resp.StatusCode != http.StatusOK {
		return SubscribersPage{}, stacktrace.Propagate(
			fmt.Errorf("listmonk request failed with status %d: %s", resp.StatusCode, strings.TrimSpace(string(body))),
			"",
		)
	}

	var parsed subscriberResponse
	if err := json.Unmarshal(body, &parsed); err != nil {
		return SubscribersPage{}, stacktrace.Propagate(err, "")
	}

	results := make([]Subscriber, 0, len(parsed.Data.Results))
	for _, row := range parsed.Data.Results {
		subscriber, parseErr := parseSubscriber(row)
		if parseErr != nil {
			return SubscribersPage{}, stacktrace.Propagate(parseErr, "")
		}
		results = append(results, subscriber)
	}

	return SubscribersPage{
		Results: results,
		Total:   parsed.Data.Total,
		Page:    parsed.Data.Page,
		PerPage: parsed.Data.PerPage,
	}, nil
}

func parseSubscriber(data map[string]json.RawMessage) (Subscriber, error) {
	emailRaw, ok := data["email"]
	if !ok {
		return Subscriber{}, stacktrace.Propagate(errors.New("missing email in listmonk subscriber payload"), "")
	}
	var email string
	if err := json.Unmarshal(emailRaw, &email); err != nil {
		return Subscriber{}, stacktrace.Propagate(err, "failed to parse listmonk subscriber email")
	}
	subscriber := Subscriber{Email: email}
	if statusRaw, ok := data["status"]; ok {
		if err := json.Unmarshal(statusRaw, &subscriber.Status); err != nil {
			return Subscriber{}, stacktrace.Propagate(err, "failed to parse listmonk subscriber status")
		}
	}

	if listsRaw, ok := data["lists"]; ok {
		ids, err := decodeListIDs(listsRaw)
		if err != nil {
			return Subscriber{}, stacktrace.Propagate(err, "failed to parse listmonk subscriber lists")
		}
		subscriber.ListIDs = ids
		if err := json.Unmarshal(listsRaw, &subscriber.Lists); err != nil {
			subscriber.Lists = nil
		}
	} else if listIDsRaw, ok := data["list_ids"]; ok {
		ids, err := decodeListIDs(listIDsRaw)
		if err != nil {
			return Subscriber{}, stacktrace.Propagate(err, "failed to parse listmonk subscriber list_ids")
		}
		subscriber.ListIDs = ids
	}

	return subscriber, nil
}

func decodeListIDs(raw json.RawMessage) ([]int, error) {
	type listWithID struct {
		ID int `json:"id"`
	}

	if len(raw) == 0 || string(raw) == "null" {
		return []int{}, nil
	}

	var directIntIDs []int
	if err := json.Unmarshal(raw, &directIntIDs); err == nil {
		return directIntIDs, nil
	}

	var objectIDs []listWithID
	if err := json.Unmarshal(raw, &objectIDs); err == nil {
		ids := make([]int, 0, len(objectIDs))
		for _, item := range objectIDs {
			ids = append(ids, item.ID)
		}
		return ids, nil
	}

	var generic []map[string]interface{}
	if err := json.Unmarshal(raw, &generic); err == nil {
		ids := make([]int, 0, len(generic))
		for _, item := range generic {
			value, ok := item["id"]
			if !ok {
				continue
			}
			switch typed := value.(type) {
			case float64:
				ids = append(ids, int(typed))
			case int:
				ids = append(ids, typed)
			case string:
				id, convErr := strconv.Atoi(typed)
				if convErr == nil {
					ids = append(ids, id)
				}
			}
		}
		return ids, nil
	}

	return nil, errors.New("unsupported list ids format")
}

func SendRequest(method string, url string, data interface{}, username string, password string) error {
	jsonData, err := json.Marshal(data)
	if err != nil {
		return stacktrace.Propagate(err, "")
	}

	client := &http.Client{Timeout: listmonkRequestTimeout}
	req, err := http.NewRequest(method, url, bytes.NewBuffer(jsonData))
	if err != nil {
		return stacktrace.Propagate(err, "")
	}

	req.SetBasicAuth(username, password)
	req.Header.Set("Content-Type", "application/json")

	resp, err := client.Do(req)
	if err != nil {
		return stacktrace.Propagate(err, "")
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		body, readErr := io.ReadAll(resp.Body)
		if readErr != nil {
			return stacktrace.Propagate(readErr, "")
		}
		return stacktrace.Propagate(
			fmt.Errorf("listmonk request failed with status %d: %s", resp.StatusCode, strings.TrimSpace(string(body))),
			"",
		)
	}

	return nil
}

type Client struct {
	Credentials   Credentials
	HTTPClient    *http.Client
	RetryAttempts int
	RetryBackoff  time.Duration
}

func NewClient(creds Credentials) *Client {
	creds.BaseURL = strings.TrimRight(strings.TrimSpace(creds.BaseURL), "/")
	return &Client{
		Credentials:   creds,
		HTTPClient:    &http.Client{Timeout: listmonkRequestTimeout},
		RetryAttempts: defaultClientRetryAttempts,
		RetryBackoff:  defaultClientRetryBackoff,
	}
}

func (c *Client) httpClient() *http.Client {
	if c.HTTPClient != nil {
		return c.HTTPClient
	}
	return &http.Client{Timeout: listmonkRequestTimeout}
}

func (c *Client) baseURL() string {
	return strings.TrimRight(strings.TrimSpace(c.Credentials.BaseURL), "/")
}

func (c *Client) doJSON(ctx context.Context, op string, method string, endpoint string, payload interface{}, out interface{}) error {
	var raw []byte
	if payload != nil {
		var err error
		raw, err = json.Marshal(payload)
		if err != nil {
			return err
		}
	}

	maxAttempts := max(c.RetryAttempts, 0)
	var lastErr error
	for attempt := 0; attempt <= maxAttempts; attempt++ {
		if cause := context.Cause(ctx); cause != nil {
			return cause
		}

		var bodyReader io.Reader
		if payload != nil {
			bodyReader = bytes.NewReader(raw)
		}
		req, err := http.NewRequestWithContext(ctx, method, endpoint, bodyReader)
		if err != nil {
			return err
		}
		req.SetBasicAuth(c.Credentials.Username, c.Credentials.Password)
		if payload != nil {
			req.Header.Set("Content-Type", "application/json")
		}

		resp, err := c.httpClient().Do(req)
		if err != nil {
			if cause := context.Cause(ctx); cause != nil {
				return cause
			}
			lastErr = err
		} else if resp.StatusCode != http.StatusOK {
			_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 64*1024))
			resp.Body.Close()
			apiErr := &APIError{Op: op, StatusCode: resp.StatusCode}
			switch resp.StatusCode {
			case http.StatusForbidden:
				apiErr.Err = ErrForbidden
			case http.StatusNotFound:
				if op == "get_list" {
					apiErr.Err = ErrListNotFound
				}
			}
			if resp.StatusCode >= http.StatusInternalServerError || resp.StatusCode == http.StatusTooManyRequests {
				lastErr = apiErr
			} else {
				return apiErr
			}
		} else {
			body, readErr := io.ReadAll(resp.Body)
			resp.Body.Close()
			if readErr != nil {
				if cause := context.Cause(ctx); cause != nil {
					return cause
				}
				lastErr = readErr
			} else {
				if out != nil {
					if err := json.Unmarshal(body, out); err != nil {
						return fmt.Errorf("listmonk %s failed to decode response: %w", op, err)
					}
				}
				return nil
			}
		}

		if attempt == maxAttempts {
			return lastErr
		}
		if wait := c.RetryBackoff * time.Duration(attempt+1); wait > 0 {
			timer := time.NewTimer(wait)
			select {
			case <-ctx.Done():
				timer.Stop()
				return context.Cause(ctx)
			case <-timer.C:
			}
		}
	}
	return lastErr
}

func (c *Client) GetList(ctx context.Context, listID int) (List, error) {
	if listID <= 0 {
		return List{}, fmt.Errorf("invalid list id %d", listID)
	}
	var parsed struct {
		Data List `json:"data"`
	}
	endpoint := fmt.Sprintf("%s/api/lists/%d", c.baseURL(), listID)
	if err := c.doJSON(ctx, "get_list", http.MethodGet, endpoint, nil, &parsed); err != nil {
		return List{}, err
	}
	return parsed.Data, nil
}

func (c *Client) ListSubscribers(ctx context.Context, opts ListSubscribersOptions) (SubscribersPage, error) {
	endpointURL, err := url.Parse(c.baseURL() + "/api/subscribers")
	if err != nil {
		return SubscribersPage{}, err
	}

	page := opts.Page
	if page <= 0 {
		page = 1
	}
	perPage := opts.PerPage
	if perPage <= 0 {
		perPage = 100
	}

	queryParams := endpointURL.Query()
	if opts.AfterID > 0 {
		page = 1
		queryParams.Set("query", fmt.Sprintf("subscribers.id > %d", opts.AfterID))
	}
	queryParams.Set("page", strconv.Itoa(page))
	queryParams.Set("per_page", strconv.Itoa(perPage))
	if opts.Order != "" {
		queryParams.Set("order", opts.Order)
	}
	endpointURL.RawQuery = queryParams.Encode()

	var parsed struct {
		Data struct {
			Results []struct {
				ID     int              `json:"id"`
				Email  *string          `json:"email"`
				Status string           `json:"status"`
				Lists  []SubscriberList `json:"lists"`
			} `json:"results"`
			Total   int `json:"total"`
			Page    int `json:"page"`
			PerPage int `json:"per_page"`
		} `json:"data"`
	}
	if err := c.doJSON(ctx, "list_subscribers", http.MethodGet, endpointURL.String(), nil, &parsed); err != nil {
		return SubscribersPage{}, err
	}

	results := make([]Subscriber, 0, len(parsed.Data.Results))
	for _, row := range parsed.Data.Results {
		if row.Email == nil {
			return SubscribersPage{}, errors.New("missing email in listmonk subscriber payload")
		}
		results = append(results, Subscriber{
			ID:     row.ID,
			Email:  *row.Email,
			Status: row.Status,
			Lists:  row.Lists,
		})
	}

	return SubscribersPage{
		Results: results,
		Total:   parsed.Data.Total,
		Page:    parsed.Data.Page,
		PerPage: parsed.Data.PerPage,
	}, nil
}

type queryListUpdateRequest struct {
	Query              string `json:"query"`
	Action             string `json:"action"`
	TargetListIDs      []int  `json:"target_list_ids"`
	Status             string `json:"status,omitempty"`
	ListIDs            []int  `json:"list_ids,omitempty"`
	SubscriptionStatus string `json:"subscription_status,omitempty"`
}

func (c *Client) updateListSubscribers(ctx context.Context, op string, subscriberIDs []int, listID int, req queryListUpdateRequest) error {
	if len(subscriberIDs) == 0 {
		return nil
	}
	if listID <= 0 {
		return fmt.Errorf("invalid list id %d", listID)
	}
	idStrings := make([]string, len(subscriberIDs))
	for i, id := range subscriberIDs {
		if id <= 0 {
			return fmt.Errorf("invalid subscriber id %d", id)
		}
		idStrings[i] = strconv.Itoa(id)
	}
	req.Query = fmt.Sprintf("subscribers.id IN (%s)", strings.Join(idStrings, ","))
	req.TargetListIDs = []int{listID}
	return c.doJSON(ctx, op, http.MethodPut, c.baseURL()+"/api/subscribers/query/lists", req, nil)
}

func (c *Client) AddSubscribersToList(ctx context.Context, subscriberIDs []int, listID int) error {
	return c.updateListSubscribers(ctx, "add_subscribers_to_list", subscriberIDs, listID, queryListUpdateRequest{
		Action: "add",
		Status: "confirmed",
	})
}

func (c *Client) RemoveConfirmedSubscribersFromList(ctx context.Context, subscriberIDs []int, listID int) error {
	return c.updateListSubscribers(ctx, "remove_confirmed_subscribers_from_list", subscriberIDs, listID, queryListUpdateRequest{
		Action:             "remove",
		ListIDs:            []int{listID},
		SubscriptionStatus: "confirmed",
	})
}
