package api

import (
	"bytes"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/ente/museum/pkg/controller/dynamiclists"
	"github.com/gin-gonic/gin"
	"github.com/sirupsen/logrus"
	"github.com/stretchr/testify/require"
)

type stubDynamicListSyncer func(int, *logrus.Entry) error

func (f stubDynamicListSyncer) StartAsyncSync(listID int, logger *logrus.Entry) error {
	return f(listID, logger)
}

func TestAdminSyncDynamicList(t *testing.T) {
	gin.SetMode(gin.TestMode)

	for _, tc := range []struct {
		name     string
		syncer   DynamicListSyncer
		body     string
		wantCode int
	}{
		{
			name:     "nil controller returns 400",
			body:     `{"listID":42}`,
			wantCode: http.StatusBadRequest,
		},
		{
			name:     "silent mode returns 403",
			syncer:   stubDynamicListSyncer(func(int, *logrus.Entry) error { return dynamiclists.ErrSyncDisabled }),
			body:     `{"listID":42}`,
			wantCode: http.StatusForbidden,
		},
		{
			name:     "unconfigured controller returns 400",
			syncer:   stubDynamicListSyncer(func(int, *logrus.Entry) error { return dynamiclists.ErrNotConfigured }),
			body:     `{"listID":42}`,
			wantCode: http.StatusBadRequest,
		},
		{
			name:     "missing listID returns 400",
			syncer:   stubDynamicListSyncer(func(int, *logrus.Entry) error { return nil }),
			body:     `{}`,
			wantCode: http.StatusBadRequest,
		},
		{
			name:     "zero listID returns 400",
			syncer:   stubDynamicListSyncer(func(int, *logrus.Entry) error { return nil }),
			body:     `{"listID":0}`,
			wantCode: http.StatusBadRequest,
		},
		{
			name:     "negative listID returns 400",
			syncer:   stubDynamicListSyncer(func(int, *logrus.Entry) error { return nil }),
			body:     `{"listID":-1}`,
			wantCode: http.StatusBadRequest,
		},
		{
			name:     "unknown list returns 404",
			syncer:   stubDynamicListSyncer(func(int, *logrus.Entry) error { return dynamiclists.ErrUnknownList }),
			body:     `{"listID":99}`,
			wantCode: http.StatusNotFound,
		},
		{
			name:     "conflict returns 409",
			syncer:   stubDynamicListSyncer(func(int, *logrus.Entry) error { return dynamiclists.ErrSyncInProgress }),
			body:     `{"listID":42}`,
			wantCode: http.StatusConflict,
		},
		{
			name:     "unexpected error returns 500",
			syncer:   stubDynamicListSyncer(func(int, *logrus.Entry) error { return errors.New("boom") }),
			body:     `{"listID":42}`,
			wantCode: http.StatusInternalServerError,
		},
	} {
		t.Run(tc.name, func(t *testing.T) {
			router := gin.New()
			h := &AdminHandler{DynamicListsController: tc.syncer}
			router.POST("/admin/listmonk/dynamic-lists/sync", h.SyncDynamicList)
			req := httptest.NewRequest(http.MethodPost, "/admin/listmonk/dynamic-lists/sync", bytes.NewBufferString(tc.body))
			req.Header.Set("Content-Type", "application/json")
			rec := httptest.NewRecorder()
			router.ServeHTTP(rec, req)
			require.Equal(t, tc.wantCode, rec.Code)
		})
	}

	t.Run("accepted returns 202", func(t *testing.T) {
		var gotListID int
		var gotLogger *logrus.Entry
		router := gin.New()
		h := &AdminHandler{
			DynamicListsController: stubDynamicListSyncer(func(listID int, logger *logrus.Entry) error {
				gotListID = listID
				gotLogger = logger
				return nil
			}),
		}
		router.POST("/admin/listmonk/dynamic-lists/sync", h.SyncDynamicList)
		req := httptest.NewRequest(http.MethodPost, "/admin/listmonk/dynamic-lists/sync", bytes.NewBufferString(`{"listID":42}`))
		req.Header.Set("Content-Type", "application/json")
		rec := httptest.NewRecorder()
		router.ServeHTTP(rec, req)

		require.Equal(t, http.StatusAccepted, rec.Code)
		require.Equal(t, 42, gotListID)
		require.NotNil(t, gotLogger)

		var resp struct {
			Status string `json:"status"`
			ListID int    `json:"listID"`
		}
		require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &resp))
		require.Equal(t, "started", resp.Status)
		require.Equal(t, 42, resp.ListID)
	})
}
