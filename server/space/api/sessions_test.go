package api

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"strconv"
	"testing"
	"time"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/internal/testutil"
	"github.com/ente/museum/pkg/controller/user"
	"github.com/ente/museum/pkg/middleware"
	baserepo "github.com/ente/museum/pkg/repo"
	"github.com/ente/museum/pkg/utils/auth"
	timeutil "github.com/ente/museum/pkg/utils/time"
	"github.com/ente/museum/space/controller"
	spacerepo "github.com/ente/museum/space/repo"
	"github.com/gin-gonic/gin"
	"github.com/patrickmn/go-cache"
	"github.com/stretchr/testify/require"
)

var testSpaceBrowserSessionWrapKey = base64.StdEncoding.EncodeToString(make([]byte, 32))

func setTestAuthenticatedApp(c *gin.Context) {
	c.Set(auth.AppContextKey, auth.GetApp(c))
	c.Next()
}

type failingUserTokenTerminator struct{}

func (failingUserTokenTerminator) TerminateSession(int64, string) error {
	return errors.New("cache eviction failed")
}

func setupSpaceSessionAPITest(
	t *testing.T,
	webPushConfig *controller.SpaceWebPushConfig,
) (*Handlers, *spacerepo.Module, int64) {
	t.Helper()
	testutil.WithServerRoot(t)
	db := testutil.RequireTestDB(t)
	testutil.ResetTables(t, db)
	t.Cleanup(func() {
		testutil.ResetTables(t, db)
	})
	gin.SetMode(gin.TestMode)
	repos := spacerepo.NewModule(db, nil)
	userID := testutil.InsertUser(t, db, testutil.UserFixture{
		Email:        "space-session@example.com",
		CreationTime: timeutil.Microseconds(),
	})
	_, err := db.Exec(`
		INSERT INTO key_attributes (
			user_id, kek_salt, encrypted_key, key_decryption_nonce,
			public_key, encrypted_secret_key, secret_key_decryption_nonce
		) VALUES ($1, $2, $3, $4, $5, $6, $7)
	`, userID, "salt", "encrypted-key", "nonce", "public-key", "encrypted-secret-key", "secret-nonce")
	require.NoError(t, err)
	return NewHandlers(controller.NewModule(
		repos,
		&baserepo.UserAuthRepository{DB: db},
		controller.NewSpaceWebPushSender(repos.WebPush, webPushConfig),
		webPushConfig,
	)), repos, userID
}

func TestCreateSpaceBrowserSessionReturnsTokenWhenCacheEvictionFails(t *testing.T) {
	handlers, repos, userID := setupSpaceSessionAPITest(t, nil)
	handlers.Module.UserTokens = failingUserTokenTerminator{}
	authToken := "space-bootstrap-token"
	require.NoError(t, (&baserepo.UserAuthRepository{DB: repos.Sessions.DB}).AddToken(userID, ente.Photos, authToken, "127.0.0.1", "space-test"))
	router := gin.New()
	router.POST("/account/space/sessions", setTestAuthenticatedApp, handlers.CreateBrowserSession)
	req := httptest.NewRequest(http.MethodPost, "/account/space/sessions", bytes.NewBufferString(`{"sessionWrapKey":"`+testSpaceBrowserSessionWrapKey+`"}`))
	req.Header.Set("X-Auth-User-ID", strconv.FormatInt(userID, 10))
	req.Header.Set("X-Auth-Token", authToken)
	recorder := httptest.NewRecorder()

	router.ServeHTTP(recorder, req)

	require.Equal(t, http.StatusOK, recorder.Code)
	var resp struct {
		SessionToken string `json:"sessionToken"`
	}
	require.NoError(t, json.Unmarshal(recorder.Body.Bytes(), &resp))
	require.NotEmpty(t, resp.SessionToken)
	tokenHash := sha256.Sum256([]byte(resp.SessionToken))
	session, err := repos.Sessions.GetBrowserSession(context.Background(), tokenHash[:])
	require.NoError(t, err)
	require.Equal(t, userID, session.UserID)
	require.Equal(t, testSpaceBrowserSessionWrapKey, session.SessionWrapKey)
}

func TestCreateSpaceBrowserSessionRejectsInvalidWrapKey(t *testing.T) {
	handlers, repos, userID := setupSpaceSessionAPITest(t, nil)
	router := gin.New()
	router.POST("/account/space/sessions", setTestAuthenticatedApp, handlers.CreateBrowserSession)

	for _, tt := range []struct {
		name string
		key  string
	}{
		{name: "invalid base64", key: testSpaceBrowserSessionWrapKey[:len(testSpaceBrowserSessionWrapKey)-1] + "!"},
		{name: "wrong decoded length", key: base64.StdEncoding.EncodeToString(make([]byte, 31))},
		{name: "too long", key: testSpaceBrowserSessionWrapKey + "A"},
	} {
		t.Run(tt.name, func(t *testing.T) {
			req := httptest.NewRequest(http.MethodPost, "/account/space/sessions", bytes.NewBufferString(`{"sessionWrapKey":"`+tt.key+`"}`))
			req.Header.Set("X-Auth-User-ID", strconv.FormatInt(userID, 10))
			recorder := httptest.NewRecorder()

			router.ServeHTTP(recorder, req)

			require.Equal(t, http.StatusBadRequest, recorder.Code)
		})
	}

	var count int
	require.NoError(t, repos.Sessions.DB.QueryRow(`SELECT COUNT(*) FROM space_browser_sessions WHERE user_id = $1`, userID).Scan(&count))
	require.Zero(t, count)
}

func TestRegisteredTokenSessionRoutesEnforceAppPolicy(t *testing.T) {
	handlers, repos, userID := setupSpaceSessionAPITest(t, nil)
	userAuthRepo := &baserepo.UserAuthRepository{DB: repos.Sessions.DB}
	authCache := cache.New(time.Minute, time.Minute)
	authMiddleware := &middleware.AuthMiddleware{
		UserAuthRepo: userAuthRepo,
		Cache:        authCache,
	}
	handlers.Module.UserTokens = &user.UserController{
		UserAuthRepo: userAuthRepo,
		Cache:        authCache,
	}
	authToken := "auth-route-bootstrap-token"
	lockerToken := "locker-route-bootstrap-token"
	spaceToken := "space-route-bootstrap-token"
	photosToken := "photos-route-bootstrap-token"
	require.NoError(t, userAuthRepo.AddToken(userID, ente.Auth, authToken, "127.0.0.1", "space-test"))
	require.NoError(t, userAuthRepo.AddToken(userID, ente.Locker, lockerToken, "127.0.0.1", "space-test"))
	require.NoError(t, userAuthRepo.AddToken(userID, ente.Space, spaceToken, "127.0.0.1", "space-test"))
	require.NoError(t, userAuthRepo.AddToken(userID, ente.Photos, photosToken, "127.0.0.1", "space-test"))
	router := gin.New()
	tokenPrivateAPI := router.Group("")
	tokenPrivateAPI.Use(authMiddleware.TokenAuthMiddleware(nil))
	spacePrivateAPI := router.Group("")
	spacePrivateAPI.Use(handlers.RequireSpaceAuth(authMiddleware.TokenAuthMiddleware(nil)))
	RegisterTokenSessionRoutes(tokenPrivateAPI, handlers)
	Register(spacePrivateAPI, router.Group(""), handlers)

	for _, tc := range []struct {
		token         string
		clientPackage string
	}{
		{authToken, "io.ente.auth"},
		{lockerToken, "io.ente.locker"},
	} {
		req := httptest.NewRequest(
			http.MethodPost,
			"/account/space/sessions",
			bytes.NewBufferString(`{"sessionWrapKey":"`+testSpaceBrowserSessionWrapKey+`"}`),
		)
		req.Header.Set("X-Auth-Token", tc.token)
		req.Header.Set("X-Client-Package", tc.clientPackage)
		recorder := httptest.NewRecorder()
		router.ServeHTTP(recorder, req)
		require.Equal(t, http.StatusForbidden, recorder.Code, recorder.Body.String())
	}

	warmReq := httptest.NewRequest(http.MethodGet, "/account/space", nil)
	warmReq.Header.Set("X-Auth-Token", spaceToken)
	warmReq.Header.Set("X-Client-Package", "io.ente.space.web")
	warmRecorder := httptest.NewRecorder()
	router.ServeHTTP(warmRecorder, warmReq)
	require.Equal(t, http.StatusOK, warmRecorder.Code, warmRecorder.Body.String())

	for _, tc := range []struct {
		token         string
		clientPackage string
	}{
		{spaceToken, "io.ente.space.web"},
		{photosToken, "io.ente.photos"},
	} {
		sessionReq := httptest.NewRequest(
			http.MethodPost,
			"/account/space/sessions",
			bytes.NewBufferString(`{"sessionWrapKey":"`+testSpaceBrowserSessionWrapKey+`"}`),
		)
		sessionReq.Header.Set("X-Auth-Token", tc.token)
		sessionReq.Header.Set("X-Client-Package", tc.clientPackage)
		sessionRecorder := httptest.NewRecorder()

		router.ServeHTTP(sessionRecorder, sessionReq)

		require.Equal(t, http.StatusOK, sessionRecorder.Code, sessionRecorder.Body.String())
	}

	reusedSpaceReq := httptest.NewRequest(http.MethodGet, "/account/space", nil)
	reusedSpaceReq.Header.Set("X-Auth-Token", spaceToken)
	reusedSpaceReq.Header.Set("X-Client-Package", "io.ente.space.web")
	reusedSpaceRecorder := httptest.NewRecorder()
	router.ServeHTTP(reusedSpaceRecorder, reusedSpaceReq)
	require.Equal(t, http.StatusUnauthorized, reusedSpaceRecorder.Code, reusedSpaceRecorder.Body.String())

	getReq := httptest.NewRequest(http.MethodGet, "/account/space", nil)
	getReq.Header.Set("X-Auth-User-ID", strconv.FormatInt(userID, 10))
	getRecorder := httptest.NewRecorder()

	router.ServeHTTP(getRecorder, getReq)

	require.Equal(t, http.StatusUnauthorized, getRecorder.Code)
}

func TestRequireSpaceAuthAcceptsValidHeader(t *testing.T) {
	handlers, repos, userID := setupSpaceSessionAPITest(t, nil)
	token := "valid-space-session-token"
	tokenHash := sha256.Sum256([]byte(token))
	require.NoError(t, repos.Sessions.CreateBrowserSession(context.Background(), tokenHash[:], userID, "session-wrap-key", timeutil.NDaysFromNow(1)))

	router := gin.New()
	router.GET("/space", handlers.RequireSpaceAuth(testTokenAuthMiddleware(repos)), func(c *gin.Context) {
		c.JSON(http.StatusOK, gin.H{"userID": c.Request.Header.Get("X-Auth-User-ID")})
	})
	req := httptest.NewRequest(http.MethodGet, "/space", nil)
	req.Header.Set("Origin", "https://ente.space")
	req.Header.Set(controller.SpaceBrowserSessionTokenHeader, token)
	recorder := httptest.NewRecorder()

	router.ServeHTTP(recorder, req)

	require.Equal(t, http.StatusOK, recorder.Code)
	require.JSONEq(t, `{"userID":"`+strconv.FormatInt(userID, 10)+`"}`, recorder.Body.String())
}

func TestValidateSpaceBrowserSessionCoalescesLastUsedAtUpdates(t *testing.T) {
	handlers, repos, userID := setupSpaceSessionAPITest(t, nil)
	token := "space-session-touch-token"
	tokenHash := sha256.Sum256([]byte(token))
	require.NoError(t, repos.Sessions.CreateBrowserSession(context.Background(), tokenHash[:], userID, "session-wrap-key", timeutil.NDaysFromNow(1)))
	validate := func() {
		ctx, _ := gin.CreateTestContext(httptest.NewRecorder())
		ctx.Request = httptest.NewRequest(http.MethodGet, "/space", nil)
		_, err := handlers.Module.Sessions.ValidateBrowserSession(ctx, token)
		require.NoError(t, err)
	}

	recent, err := repos.Sessions.GetBrowserSession(context.Background(), tokenHash[:])
	require.NoError(t, err)
	validate()
	afterRecentValidation, err := repos.Sessions.GetBrowserSession(context.Background(), tokenHash[:])
	require.NoError(t, err)
	require.Equal(t, recent.LastUsedAt, afterRecentValidation.LastUsedAt)

	oldLastUsedAt := timeutil.MicrosecondsBeforeMinutes(2)
	_, err = repos.Sessions.DB.Exec(`UPDATE space_browser_sessions SET last_used_at = $1 WHERE token_hash = $2`, oldLastUsedAt, tokenHash[:])
	require.NoError(t, err)
	validate()
	afterOldValidation, err := repos.Sessions.GetBrowserSession(context.Background(), tokenHash[:])
	require.NoError(t, err)
	require.Greater(t, afterOldValidation.LastUsedAt, oldLastUsedAt)
}

func TestRequireSpaceAuthRejectsInvalidHeader(t *testing.T) {
	handlers, repos, _ := setupSpaceSessionAPITest(t, nil)
	router := gin.New()
	router.GET("/space", handlers.RequireSpaceAuth(testTokenAuthMiddleware(repos)), func(c *gin.Context) {
		c.Status(http.StatusOK)
	})
	req := httptest.NewRequest(http.MethodGet, "/space", nil)
	req.Header.Set("Origin", "https://ente.space")
	req.Header.Set(controller.SpaceBrowserSessionTokenHeader, "invalid-session-token")
	recorder := httptest.NewRecorder()

	router.ServeHTTP(recorder, req)

	require.Equal(t, http.StatusUnauthorized, recorder.Code)
}

func TestRequireSpaceAuthAccountToken(t *testing.T) {
	handlers, repos, userID := setupSpaceSessionAPITest(t, nil)
	ctx := context.Background()
	otherUserID := testutil.InsertUser(t, repos.Sessions.DB, testutil.UserFixture{
		Email:        "other-space-account-token@example.com",
		CreationTime: timeutil.Microseconds(),
	})
	userSpace, err := testCreateSpace(ctx, repos, userID, "space_token_owner", "root", "public", "secret", "nonce", "profile")
	require.NoError(t, err)
	otherSpace, err := testCreateSpace(ctx, repos, otherUserID, "space_token_other", "root", "public", "secret", "nonce", "profile")
	require.NoError(t, err)

	userAuthRepo := &baserepo.UserAuthRepository{DB: repos.Sessions.DB}
	spaceToken := "space-account-token"
	photosToken := "space-photos-account-token"
	authToken := "space-auth-account-token"
	lockerToken := "space-locker-account-token"
	require.NoError(t, userAuthRepo.AddToken(userID, ente.Space, spaceToken, "127.0.0.1", "space-test"))
	require.NoError(t, userAuthRepo.AddToken(userID, ente.Photos, photosToken, "127.0.0.1", "space-test"))
	require.NoError(t, userAuthRepo.AddToken(userID, ente.Auth, authToken, "127.0.0.1", "space-test"))
	require.NoError(t, userAuthRepo.AddToken(userID, ente.Locker, lockerToken, "127.0.0.1", "space-test"))

	otherSessionToken := "other-user-space-session-token"
	otherSessionHash := sha256.Sum256([]byte(otherSessionToken))
	require.NoError(t, repos.Sessions.CreateBrowserSession(ctx, otherSessionHash[:], otherUserID, "wrap-key", timeutil.NDaysFromNow(1)))

	router := newTestSpaceRouter(handlers, repos)

	t.Run("accepts space account token", func(t *testing.T) {
		req := httptest.NewRequest(http.MethodGet, "/account/space", nil)
		req.Header.Set("X-Auth-Token", spaceToken)
		req.Header.Set("X-Client-Package", "io.ente.space")
		req.Header.Set("X-Auth-User-ID", strconv.FormatInt(otherUserID, 10))
		recorder := httptest.NewRecorder()

		router.ServeHTTP(recorder, req)

		require.Equal(t, http.StatusOK, recorder.Code, recorder.Body.String())
		var spaces []struct {
			SpaceID string `json:"spaceId"`
		}
		require.NoError(t, json.Unmarshal(recorder.Body.Bytes(), &spaces))
		require.Len(t, spaces, 1)
		require.Equal(t, userSpace.SpaceID, spaces[0].SpaceID)
	})

	t.Run("refuses non-space app tokens", func(t *testing.T) {
		for _, tc := range []struct {
			token         string
			clientPackage string
			wantStatus    int
		}{
			{photosToken, "io.ente.photos", http.StatusForbidden},
			{authToken, "io.ente.auth", http.StatusForbidden},
			{lockerToken, "io.ente.locker", http.StatusForbidden},
			{photosToken, "io.ente.space", http.StatusUnauthorized},
			{authToken, "io.ente.space", http.StatusUnauthorized},
		} {
			req := httptest.NewRequest(http.MethodGet, "/account/space", nil)
			req.Header.Set("X-Auth-Token", tc.token)
			req.Header.Set("X-Client-Package", tc.clientPackage)
			req.Header.Set("X-Auth-User-ID", strconv.FormatInt(otherUserID, 10))
			recorder := httptest.NewRecorder()

			router.ServeHTTP(recorder, req)

			require.Equal(t, tc.wantStatus, recorder.Code, recorder.Body.String())
			if tc.wantStatus == http.StatusForbidden {
				require.JSONEq(t, `{}`, recorder.Body.String())
			}
		}
	})

	t.Run("keeps session token behavior unchanged", func(t *testing.T) {
		req := httptest.NewRequest(http.MethodGet, "/account/space", nil)
		req.Header.Set(controller.SpaceBrowserSessionTokenHeader, otherSessionToken)
		req.Header.Set("X-Auth-Token", spaceToken)
		req.Header.Set("X-Client-Package", "io.ente.space")
		recorder := httptest.NewRecorder()

		router.ServeHTTP(recorder, req)

		require.Equal(t, http.StatusOK, recorder.Code, recorder.Body.String())
		var spaces []struct {
			SpaceID string `json:"spaceId"`
		}
		require.NoError(t, json.Unmarshal(recorder.Body.Bytes(), &spaces))
		require.Len(t, spaces, 1)
		require.Equal(t, otherSpace.SpaceID, spaces[0].SpaceID)

		invalidReq := httptest.NewRequest(http.MethodGet, "/account/space", nil)
		invalidReq.Header.Set(controller.SpaceBrowserSessionTokenHeader, "invalid-session-token")
		invalidReq.Header.Set("X-Auth-Token", spaceToken)
		invalidReq.Header.Set("X-Client-Package", "io.ente.space")
		invalidRecorder := httptest.NewRecorder()

		router.ServeHTTP(invalidRecorder, invalidReq)

		require.Equal(t, http.StatusUnauthorized, invalidRecorder.Code, invalidRecorder.Body.String())
		require.JSONEq(t, `{"error":"invalid session"}`, invalidRecorder.Body.String())
	})

	t.Run("keeps missing header response unchanged", func(t *testing.T) {
		req := httptest.NewRequest(http.MethodGet, "/account/space", nil)
		recorder := httptest.NewRecorder()

		router.ServeHTTP(recorder, req)

		require.Equal(t, http.StatusUnauthorized, recorder.Code, recorder.Body.String())
		require.JSONEq(t, `{"error":"missing session"}`, recorder.Body.String())
	})
}

func TestBootstrapBrowserSessionAcceptsHeader(t *testing.T) {
	handlers, repos, userID := setupSpaceSessionAPITest(t, nil)
	token := "valid-space-session-token"
	tokenHash := sha256.Sum256([]byte(token))
	require.NoError(t, repos.Sessions.CreateBrowserSession(context.Background(), tokenHash[:], userID, "session-wrap-key", timeutil.NDaysFromNow(1)))
	router := gin.New()
	router.POST("/account/space/sessions/bootstrap", handlers.BootstrapBrowserSession)
	req := httptest.NewRequest(http.MethodPost, "/account/space/sessions/bootstrap", nil)
	req.Header.Set(controller.SpaceBrowserSessionTokenHeader, token)
	recorder := httptest.NewRecorder()

	router.ServeHTTP(recorder, req)

	require.Equal(t, http.StatusOK, recorder.Code)
	require.JSONEq(t, `{"sessionWrapKey":"session-wrap-key"}`, recorder.Body.String())
}

func TestBrowserLogoutRevokesAllBrowsersAndKeepsMobileSession(t *testing.T) {
	handlers, repos, userID := setupSpaceSessionAPITest(t, nil)
	otherUserID := testutil.InsertUser(t, repos.Sessions.DB, testutil.UserFixture{
		Email:        "other-space-session@example.com",
		CreationTime: timeutil.Microseconds(),
	})
	token := "valid-space-session-token"
	tokenHash := sha256.Sum256([]byte(token))
	require.NoError(t, repos.Sessions.CreateBrowserSession(context.Background(), tokenHash[:], userID, "session-wrap-key", timeutil.NDaysFromNow(1)))
	secondHash := sha256.Sum256([]byte("second-space-session-token"))
	require.NoError(t, repos.Sessions.CreateBrowserSession(context.Background(), secondHash[:], userID, "second-wrap-key", timeutil.NDaysFromNow(1)))
	otherHash := sha256.Sum256([]byte("other-user-space-session-token"))
	require.NoError(t, repos.Sessions.CreateBrowserSession(context.Background(), otherHash[:], otherUserID, "other-wrap-key", timeutil.NDaysFromNow(1)))
	accountToken := "mobile-space-token"
	userAuthRepo := &baserepo.UserAuthRepository{DB: repos.Sessions.DB}
	require.NoError(t, userAuthRepo.AddToken(userID, ente.Space, accountToken, "127.0.0.1", "space-test"))
	router := newTestSpaceRouter(handlers, repos)
	req := httptest.NewRequest(http.MethodDelete, "/account/space/sessions/current", nil)
	req.Header.Set(controller.SpaceBrowserSessionTokenHeader, token)
	recorder := httptest.NewRecorder()

	router.ServeHTTP(recorder, req)

	require.Equal(t, http.StatusOK, recorder.Code)
	var count int
	require.NoError(t, repos.Sessions.DB.QueryRow(`SELECT COUNT(*) FROM space_browser_sessions WHERE user_id = $1`, userID).Scan(&count))
	require.Zero(t, count)
	require.NoError(t, repos.Sessions.DB.QueryRow(`SELECT COUNT(*) FROM space_browser_sessions WHERE user_id = $1`, otherUserID).Scan(&count))
	require.Equal(t, 1, count)

	mobileReq := httptest.NewRequest(http.MethodGet, "/account/space", nil)
	mobileReq.Header.Set("X-Auth-Token", accountToken)
	mobileReq.Header.Set("X-Client-Package", "io.ente.space")
	mobileRecorder := httptest.NewRecorder()
	router.ServeHTTP(mobileRecorder, mobileReq)
	require.Equal(t, http.StatusOK, mobileRecorder.Code, mobileRecorder.Body.String())
}

func TestDeleteBrowserSessionDoesNotAcceptExpiredSession(t *testing.T) {
	handlers, repos, userID := setupSpaceSessionAPITest(t, nil)
	expiredToken := "expired-space-session-token"
	expiredHash := sha256.Sum256([]byte(expiredToken))
	require.NoError(t, repos.Sessions.CreateBrowserSession(context.Background(), expiredHash[:], userID, "expired-wrap-key", timeutil.Microseconds()-1))
	activeHash := sha256.Sum256([]byte("active-space-session-token"))
	require.NoError(t, repos.Sessions.CreateBrowserSession(context.Background(), activeHash[:], userID, "active-wrap-key", timeutil.NDaysFromNow(1)))
	router := gin.New()
	router.DELETE("/account/space/sessions/current", handlers.DeleteBrowserSession)
	req := httptest.NewRequest(http.MethodDelete, "/account/space/sessions/current", nil)
	req.Header.Set(controller.SpaceBrowserSessionTokenHeader, expiredToken)
	recorder := httptest.NewRecorder()

	router.ServeHTTP(recorder, req)

	require.Equal(t, http.StatusUnauthorized, recorder.Code)
	_, err := repos.Sessions.GetBrowserSession(context.Background(), activeHash[:])
	require.NoError(t, err)
}
