package api

import (
	"encoding/base64"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/internal/testutil"
	"github.com/ente/museum/pkg/controller"
	"github.com/ente/museum/pkg/repo"
	"github.com/ente/museum/pkg/utils/auth"
	"github.com/gin-gonic/gin"
	"github.com/stretchr/testify/require"
)

func TestPushRegistrationBindsRequestSession(t *testing.T) {
	testutil.WithServerRoot(t)
	db := testutil.RequireTestDB(t)
	testutil.ResetTables(t, db)
	t.Cleanup(func() { testutil.ResetTables(t, db) })
	router := gin.New()
	handler := PushHandler{PushController: &controller.PushController{PushRepo: &repo.PushTokenRepository{DB: db}}}
	router.POST("/push/token", handler.AddToken)
	for _, id := range []int64{1, 2} {
		testutil.InsertUser(t, db, testutil.UserFixture{UserID: id, Email: fmt.Sprintf("user%d@example.com", id), CreationTime: 1})
		session := fmt.Sprintf("session-%d", id)
		require.NoError(t, (&repo.UserAuthRepository{DB: db}).AddToken(id, ente.Photos, session, "", ""))
		body := fmt.Sprintf(`{"fcmToken":"device", "apnsToken":"apns-%d", "sessionTokenHash":"%s"}`, id, base64.StdEncoding.EncodeToString([]byte("untrusted-session")))
		request := httptest.NewRequest(http.MethodPost, "/push/token", strings.NewReader(body))
		request.Header.Set("Content-Type", "application/json")
		request.Header.Set("X-Auth-User-ID", fmt.Sprint(id))
		request.Header.Set("X-Auth-Token", session)
		response := httptest.NewRecorder()
		router.ServeHTTP(response, request)
		require.Equal(t, http.StatusOK, response.Code)
		var owner int64
		var apns string
		require.NoError(t, db.QueryRow(`SELECT user_id, apns_token FROM push_tokens WHERE fcm_token = 'device'`).Scan(&owner, &apns))
		require.Equal(t, id, owner)
		require.Equal(t, fmt.Sprintf("apns-%d", id), apns)
	}
	oldHash := auth.HashToken("session-1")
	_, err := (&repo.UserAuthRepository{DB: db}).RemoveTokenByHash(1, oldHash[:])
	require.NoError(t, err)
	for _, session := range []string{"session-1", "session-2"} {
		request := httptest.NewRequest(http.MethodPost, "/push/token", strings.NewReader(`{"fcmToken":"device"}`))
		request.Header.Set("Content-Type", "application/json")
		request.Header.Set("X-Auth-User-ID", "1")
		request.Header.Set("X-Auth-Token", session)
		response := httptest.NewRecorder()
		router.ServeHTTP(response, request)
		require.Equal(t, http.StatusUnauthorized, response.Code)
		var owner int64
		require.NoError(t, db.QueryRow(`SELECT user_id FROM push_tokens WHERE fcm_token = 'device'`).Scan(&owner))
		require.Equal(t, int64(2), owner)
	}
	var hash []byte
	require.NoError(t, db.QueryRow(`SELECT session_token_hash FROM push_tokens WHERE fcm_token = 'device'`).Scan(&hash))
	expected := auth.HashToken("session-2")
	require.Equal(t, expected[:], hash)
}

func TestPushPlatformRegistration(t *testing.T) {
	testutil.WithServerRoot(t)
	db := testutil.RequireTestDB(t)
	testutil.ResetTables(t, db)
	t.Cleanup(func() { testutil.ResetTables(t, db) })
	testutil.InsertUser(t, db, testutil.UserFixture{UserID: 1, Email: "push@example.com", CreationTime: 1})
	require.NoError(t, (&repo.UserAuthRepository{DB: db}).AddToken(1, ente.Photos, "session", "", ""))
	router := gin.New()
	handler := PushHandler{PushController: &controller.PushController{PushRepo: &repo.PushTokenRepository{DB: db}}}
	router.POST("/push/token", handler.AddToken)
	for _, tc := range []struct {
		name, fields, platform string
		status                 int
	}{
		{"old client", "", "ios", http.StatusOK},
		{"android", `,"platform":"android","apnsToken":null`, "android", http.StatusOK},
		{"ios", `,"platform":"ios"`, "ios", http.StatusOK},
		{"invalid platform", `,"platform":"web"`, "ios", http.StatusBadRequest},
		{"null platform", `,"platform":null`, "ios", http.StatusBadRequest},
	} {
		t.Run(tc.name, func(t *testing.T) {
			request := httptest.NewRequest(http.MethodPost, "/push/token", strings.NewReader(`{"fcmToken":"device"`+tc.fields+`}`))
			request.Header.Set("Content-Type", "application/json")
			request.Header.Set("X-Auth-User-ID", "1")
			request.Header.Set("X-Auth-Token", "session")
			response := httptest.NewRecorder()
			router.ServeHTTP(response, request)
			require.Equal(t, tc.status, response.Code, response.Body.String())
			var platform string
			require.NoError(t, db.QueryRow(`SELECT platform FROM push_tokens WHERE fcm_token='device'`).Scan(&platform))
			require.Equal(t, tc.platform, platform)
		})
	}
}

func TestPushTokenRegisterAndRemoveForSpace(t *testing.T) {
	testutil.WithServerRoot(t)
	db := testutil.RequireTestDB(t)
	testutil.ResetTables(t, db)
	t.Cleanup(func() { testutil.ResetTables(t, db) })
	testutil.InsertUser(t, db, testutil.UserFixture{UserID: 1, Email: "space-push@example.com", CreationTime: 1})
	authRepo := &repo.UserAuthRepository{DB: db}
	require.NoError(t, authRepo.AddToken(1, ente.Space, "space-s1", "", ""))
	require.NoError(t, authRepo.AddToken(1, ente.Space, "space-s2", "", ""))

	router := gin.New()
	handler := PushHandler{PushController: &controller.PushController{PushRepo: &repo.PushTokenRepository{DB: db}}}
	router.POST("/push/token", handler.AddToken)
	router.DELETE("/push/token", handler.RemoveToken)

	_, pubB64 := testutil.PQKeyPair(t)
	pubBytes, err := base64.StdEncoding.DecodeString(pubB64)
	require.NoError(t, err)

	for _, tc := range []struct {
		name string
		body string
	}{
		{"blank token", fmt.Sprintf(`{"fcmToken":"   ","platform":"android","notificationKey":"%s"}`, pubB64)},
		{"whitespace token", fmt.Sprintf(`{"fcmToken":"bad token","platform":"android","notificationKey":"%s"}`, pubB64)},
		{"oversized token", fmt.Sprintf(`{"fcmToken":"%s","platform":"android","notificationKey":"%s"}`, strings.Repeat("a", 4097), pubB64)},
		{"invalid key", `{"fcmToken":"valid-tok","platform":"android","notificationKey":"AAAA"}`},
	} {
		t.Run(tc.name, func(t *testing.T) {
			req := httptest.NewRequest(http.MethodPost, "/push/token", strings.NewReader(tc.body))
			req.Header.Set("Content-Type", "application/json")
			req.Header.Set("X-Auth-User-ID", "1")
			req.Header.Set("X-Auth-Token", "space-s1")
			resp := httptest.NewRecorder()
			router.ServeHTTP(resp, req)
			require.Equal(t, http.StatusBadRequest, resp.Code, resp.Body.String())
		})
	}

	for _, tc := range []struct {
		session string
		fcm     string
	}{
		{"space-s1", "fcm-space-1"},
		{"space-s2", "fcm-space-2"},
	} {
		body := fmt.Sprintf(`{"fcmToken":"%s","platform":"android","notificationKey":"%s"}`, tc.fcm, pubB64)
		req := httptest.NewRequest(http.MethodPost, "/push/token", strings.NewReader(body))
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set("X-Auth-User-ID", "1")
		req.Header.Set("X-Auth-Token", tc.session)
		resp := httptest.NewRecorder()
		router.ServeHTTP(resp, req)
		require.Equal(t, http.StatusOK, resp.Code, resp.Body.String())
	}

	var storedKey []byte
	var storedPlatform string
	require.NoError(t, db.QueryRow(`SELECT platform, notification_public_key FROM push_tokens WHERE fcm_token = 'fcm-space-1'`).Scan(&storedPlatform, &storedKey))
	require.Equal(t, "android", storedPlatform)
	require.Equal(t, pubBytes, storedKey)

	delReq := httptest.NewRequest(http.MethodDelete, "/push/token", nil)
	delReq.Header.Set("X-Auth-User-ID", "1")
	delReq.Header.Set("X-Auth-Token", "space-s1")
	delResp := httptest.NewRecorder()
	router.ServeHTTP(delResp, delReq)
	require.Equal(t, http.StatusOK, delResp.Code, delResp.Body.String())

	var count1, count2 int
	require.NoError(t, db.QueryRow(`SELECT count(*) FROM push_tokens WHERE fcm_token = 'fcm-space-1'`).Scan(&count1))
	require.NoError(t, db.QueryRow(`SELECT count(*) FROM push_tokens WHERE fcm_token = 'fcm-space-2'`).Scan(&count2))
	require.Equal(t, 0, count1)
	require.Equal(t, 1, count2)
}
