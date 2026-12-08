package api

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/ente/museum/pkg/controller/dynamiclists"
	"github.com/gin-gonic/gin"
	"github.com/sirupsen/logrus"
	"github.com/stretchr/testify/require"
)

type stubDynamicListSyncer func([]int, *logrus.Entry) error

func (f stubDynamicListSyncer) StartAsyncSync(listIDs []int, logger *logrus.Entry) error {
	return f(listIDs, logger)
}

func TestAdminSyncDynamicLists(t *testing.T) {
	gin.SetMode(gin.TestMode)

	listIDs := make([]int, 21)
	for i := range listIDs {
		listIDs[i] = i + 1
	}
	atLimit, err := json.Marshal(gin.H{"listIDs": listIDs[:20]})
	require.NoError(t, err)
	overLimit, err := json.Marshal(gin.H{"listIDs": listIDs})
	require.NoError(t, err)

	for _, tc := range []struct {
		name     string
		syncer   DynamicListSyncer
		body     string
		wantCode int
		wantBody string
	}{
		{
			name:     "nil controller returns 400",
			body:     `{"listIDs":[42]}`,
			wantCode: http.StatusBadRequest,
		},
		{
			name:     "silent mode returns 403",
			syncer:   stubDynamicListSyncer(func([]int, *logrus.Entry) error { return dynamiclists.ErrSyncDisabled }),
			body:     `{"listIDs":[42]}`,
			wantCode: http.StatusForbidden,
		},
		{
			name:     "unconfigured controller returns 400",
			syncer:   stubDynamicListSyncer(func([]int, *logrus.Entry) error { return dynamiclists.ErrNotConfigured }),
			body:     `{"listIDs":[42]}`,
			wantCode: http.StatusBadRequest,
		},
		{
			name:     "missing listIDs returns 400",
			syncer:   stubDynamicListSyncer(func([]int, *logrus.Entry) error { return nil }),
			body:     `{}`,
			wantCode: http.StatusBadRequest,
		},
		{
			name:     "empty listIDs returns 400",
			syncer:   stubDynamicListSyncer(func([]int, *logrus.Entry) error { return nil }),
			body:     `{"listIDs":[]}`,
			wantCode: http.StatusBadRequest,
		},
		{
			name:     "null listIDs returns 400",
			syncer:   stubDynamicListSyncer(func([]int, *logrus.Entry) error { return nil }),
			body:     `{"listIDs":null}`,
			wantCode: http.StatusBadRequest,
		},
		{
			name:     "zero element in listIDs returns 400",
			syncer:   stubDynamicListSyncer(func([]int, *logrus.Entry) error { return nil }),
			body:     `{"listIDs":[42,0]}`,
			wantCode: http.StatusBadRequest,
		},
		{
			name:     "negative element in listIDs returns 400",
			syncer:   stubDynamicListSyncer(func([]int, *logrus.Entry) error { return nil }),
			body:     `{"listIDs":[42,-1]}`,
			wantCode: http.StatusBadRequest,
		},
		{
			name:     "21 listIDs returns 400",
			syncer:   stubDynamicListSyncer(func([]int, *logrus.Entry) error { return nil }),
			body:     string(overLimit),
			wantCode: http.StatusBadRequest,
		},
		{
			name:     "duplicate listIDs returns 400",
			syncer:   stubDynamicListSyncer(func([]int, *logrus.Entry) error { return nil }),
			body:     `{"listIDs":[42,10,42]}`,
			wantCode: http.StatusBadRequest,
		},
		{
			name:     "ErrNoLists from syncer returns 400",
			syncer:   stubDynamicListSyncer(func([]int, *logrus.Entry) error { return dynamiclists.ErrNoLists }),
			body:     `{"listIDs":[42]}`,
			wantCode: http.StatusBadRequest,
		},
		{
			name: "unknown list returns 404",
			syncer: stubDynamicListSyncer(func([]int, *logrus.Entry) error {
				return fmt.Errorf("%w: [99]", dynamiclists.ErrUnknownList)
			}),
			body:     `{"listIDs":[42,99]}`,
			wantCode: http.StatusNotFound,
			wantBody: "unknown dynamic list: [99]",
		},
		{
			name:     "conflict returns 409",
			syncer:   stubDynamicListSyncer(func([]int, *logrus.Entry) error { return dynamiclists.ErrSyncInProgress }),
			body:     `{"listIDs":[42,10]}`,
			wantCode: http.StatusConflict,
		},
		{
			name:     "unexpected error returns 500",
			syncer:   stubDynamicListSyncer(func([]int, *logrus.Entry) error { return errors.New("boom") }),
			body:     `{"listIDs":[42]}`,
			wantCode: http.StatusInternalServerError,
		},
	} {
		t.Run(tc.name, func(t *testing.T) {
			router := gin.New()
			h := &AdminHandler{DynamicListsController: tc.syncer}
			router.POST("/admin/listmonk/dynamic-lists/sync", h.SyncDynamicLists)
			req := httptest.NewRequest(http.MethodPost, "/admin/listmonk/dynamic-lists/sync", bytes.NewBufferString(tc.body))
			req.Header.Set("Content-Type", "application/json")
			rec := httptest.NewRecorder()
			router.ServeHTTP(rec, req)
			require.Equal(t, tc.wantCode, rec.Code)
			if tc.wantBody != "" {
				require.Contains(t, rec.Body.String(), tc.wantBody)
			}
		})
	}

	for _, tc := range []struct {
		name        string
		body        string
		wantListIDs []int
	}{
		{
			name:        "single list accepted returns 202",
			body:        `{"listIDs":[42]}`,
			wantListIDs: []int{42},
		},
		{
			name:        "20 listIDs returns 202",
			body:        string(atLimit),
			wantListIDs: listIDs[:20],
		},
		{
			name:        "multiple lists accepted returns 202",
			body:        `{"listIDs":[42,10]}`,
			wantListIDs: []int{42, 10},
		},
	} {
		t.Run(tc.name, func(t *testing.T) {
			var gotListIDs []int
			var gotLogger *logrus.Entry
			router := gin.New()
			h := &AdminHandler{
				DynamicListsController: stubDynamicListSyncer(func(listIDs []int, logger *logrus.Entry) error {
					gotListIDs = listIDs
					gotLogger = logger
					return nil
				}),
			}
			router.POST("/admin/listmonk/dynamic-lists/sync", h.SyncDynamicLists)
			req := httptest.NewRequest(http.MethodPost, "/admin/listmonk/dynamic-lists/sync", bytes.NewBufferString(tc.body))
			req.Header.Set("Content-Type", "application/json")
			rec := httptest.NewRecorder()
			router.ServeHTTP(rec, req)

			require.Equal(t, http.StatusAccepted, rec.Code)
			require.Equal(t, tc.wantListIDs, gotListIDs)
			require.NotNil(t, gotLogger)

			var resp struct {
				Status  string `json:"status"`
				ListIDs []int  `json:"listIDs"`
			}
			require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &resp))
			require.Equal(t, "started", resp.Status)
			require.Equal(t, tc.wantListIDs, resp.ListIDs)
		})
	}
}
