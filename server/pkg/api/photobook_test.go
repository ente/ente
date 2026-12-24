package api

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/internal/testutil"
	"github.com/ente/museum/pkg/controller/authsession"
	"github.com/ente/museum/pkg/controller/user"
	"github.com/ente/museum/pkg/middleware"
	"github.com/ente/museum/pkg/repo"
	"github.com/ente/museum/pkg/utils/auth"
	"github.com/gin-gonic/gin"
	"github.com/golang-jwt/jwt/v4"
	"github.com/patrickmn/go-cache"
	"github.com/stretchr/testify/require"
)

func TestPhotobookImport(t *testing.T) {
	testutil.WithServerRoot(t)
	db := testutil.RequireTestDB(t)
	testutil.ResetTables(t, db)
	t.Cleanup(func() { testutil.ResetTables(t, db) })
	now := time.Now().UnixMicro()
	owner := testutil.InsertUser(t, db, testutil.UserFixture{Email: "owner@ente.test", CreationTime: now})
	viewer := testutil.InsertUser(t, db, testutil.UserFixture{Email: "viewer@ente.test", CreationTime: now})
	collections := &repo.CollectionRepository{DB: db}
	album, err := collections.Create(ente.Collection{
		Owner: ente.CollectionUser{ID: owner}, App: string(ente.Photos), Type: "album",
		EncryptedKey: "key", KeyDecryptionNonce: "nonce", Name: "Private album", UpdationTime: now,
	})
	require.NoError(t, err)
	users := &user.UserController{
		UserAuthRepo: &repo.UserAuthRepository{DB: db}, CollectionRepo: collections,
		Cache: cache.New(time.Minute, time.Minute), JwtSecret: auth.GenerateRandomBytes(32),
		SecretEncryptionKey: testutil.SecretEncryptionKey(),
	}
	require.NoError(t, users.UserAuthRepo.AddToken(owner, ente.Photos, "owner-session", "127.0.0.1", "test"))
	require.NoError(t, users.UserAuthRepo.AddToken(viewer, ente.Photos, "viewer-session", "127.0.0.1", "test"))
	h := &PhotobookHandler{UserController: users}
	m := middleware.AuthMiddleware{UserAuthRepo: users.UserAuthRepo, Cache: users.Cache}
	router := gin.New()
	photobook := router.Group("/photobook")
	photobook.POST("/import", m.TokenAuthMiddleware(nil), h.CreateImport)
	photobook.POST("/redeem", h.RedeemImport)
	photobook.GET("/diff", h.AuthenticateAlbumRead, func(c *gin.Context) {
		grant := auth.MustGetPublicAccessContext(c)
		require.Equal(t, album.ID, grant.CollectionID)
		require.Equal(t, "no-store", c.Writer.Header().Get("Cache-Control"))
		c.Status(http.StatusNoContent)
	})
	post := func(path, session string, body any) *httptest.ResponseRecorder {
		data, err := json.Marshal(body)
		require.NoError(t, err)
		w := httptest.NewRecorder()
		req := httptest.NewRequest(http.MethodPost, "/photobook"+path, bytes.NewReader(data))
		req.Header.Set("X-Auth-Token", session)
		router.ServeHTTP(w, req)
		return w
	}
	read := func(token string) int {
		w := httptest.NewRecorder()
		req := httptest.NewRequest(http.MethodGet, "/photobook/diff", nil)
		req.Header.Set("X-Auth-Access-Token", token)
		router.ServeHTTP(w, req)
		return w.Code
	}
	request := ente.PhotobookImport{CollectionID: album.ID, EncryptedKey: strings.Repeat("a", 64), KeyDecryptionNonce: strings.Repeat("b", 32)}
	create := func(session string) string {
		w := post("/import", session, request)
		require.Equal(t, http.StatusOK, w.Code, w.Body.String())
		var payload map[string]string
		require.NoError(t, json.Unmarshal(w.Body.Bytes(), &payload))
		return payload["code"]
	}
	redeem := func(code string) *httptest.ResponseRecorder {
		return post("/redeem", "", gin.H{"code": code})
	}
	exchange := func(code string) ente.PhotobookAccess {
		w := redeem(code)
		require.Equal(t, http.StatusOK, w.Code, w.Body.String())
		var grant ente.PhotobookAccess
		require.NoError(t, json.Unmarshal(w.Body.Bytes(), &grant))
		require.Equal(t, request.EncryptedKey, grant.EncryptedKey)
		require.Equal(t, request.KeyDecryptionNonce, grant.KeyDecryptionNonce)
		require.InDelta(t, time.Now().Add(7*24*time.Hour).UnixMicro(), grant.ExpiresAt, 2e6)
		return grant
	}
	require.Equal(t, http.StatusUnauthorized, read("PUBLICLINK"))
	require.Equal(t, http.StatusUnauthorized, read(""))
	require.Equal(t, http.StatusUnauthorized, read(ente.PhotobookTokenPrefix+"invalid"))
	require.Equal(t, http.StatusUnauthorized, post("/import", "", request).Code)
	require.Equal(t, http.StatusNotFound, post("/import", "viewer-session", request).Code)
	code := create("owner-session")
	payload, err := base64.RawURLEncoding.DecodeString(strings.Split(code, ".")[1])
	require.NoError(t, err)
	require.NotContains(t, string(payload), request.EncryptedKey)
	require.NotContains(t, string(payload), "owner-session")
	require.Equal(t, http.StatusGone, redeem(code+"x").Code)
	require.Equal(t, http.StatusUnauthorized, read(ente.PhotobookTokenPrefix+code))
	grant := exchange(code)
	readToken := strings.TrimPrefix(grant.AccessToken, ente.PhotobookTokenPrefix)
	payload, err = base64.RawURLEncoding.DecodeString(strings.Split(readToken, ".")[1])
	require.NoError(t, err)
	require.NotContains(t, string(payload), "wrappedKey")
	require.NotContains(t, string(payload), request.KeyDecryptionNonce)
	require.Equal(t, http.StatusOK, redeem(code).Code)
	users.Cache.Flush()
	require.Equal(t, http.StatusNoContent, read(grant.AccessToken))
	ownerHash := auth.HashToken("owner-session")
	_, _, cached, err := authsession.Authenticate(users.UserAuthRepo, users.Cache, ownerHash[:], ente.Photos)
	require.NoError(t, err)
	require.True(t, cached)
	require.Equal(t, http.StatusUnauthorized, read(grant.AccessToken+"x"))
	require.Equal(t, http.StatusGone, redeem(readToken).Code)
	require.Equal(t, http.StatusUnauthorized, post("/import", grant.AccessToken, request).Code)

	clock := jwt.TimeFunc
	t.Cleanup(func() { jwt.TimeFunc = clock })
	jwt.TimeFunc = func() time.Time { return time.Now().Add(2 * time.Minute) }
	require.Equal(t, http.StatusGone, redeem(code).Code)
	require.Equal(t, http.StatusNoContent, read(grant.AccessToken))
	jwt.TimeFunc = func() time.Time { return time.UnixMicro(grant.ExpiresAt) }
	require.Equal(t, http.StatusUnauthorized, read(grant.AccessToken))
	jwt.TimeFunc = clock

	_, err = collections.Share(album.ID, owner, viewer, "key", "", ente.VIEWER, now, owner, false, false)
	require.NoError(t, err)
	const setStatus = `UPDATE collection_shares SET acceptance_status = $1 WHERE collection_id = $2 AND to_user_id = $3`
	_, err = db.Exec(setStatus, "PENDING", album.ID, viewer)
	require.NoError(t, err)
	require.Equal(t, http.StatusNotFound, post("/import", "viewer-session", request).Code)
	require.Equal(t, http.StatusNoContent, read(grant.AccessToken))
	_, err = db.Exec(setStatus, "ACCEPTED", album.ID, viewer)
	require.NoError(t, err)
	viewerCode := create("viewer-session")
	shared := exchange(viewerCode)
	require.Equal(t, http.StatusNoContent, read(shared.AccessToken))
	require.NoError(t, collections.UnShare(album.ID, viewer))
	require.Equal(t, http.StatusUnauthorized, read(shared.AccessToken))
	_, err = collections.Share(album.ID, owner, viewer, "key", "", ente.VIEWER, time.Now().UnixMicro(), owner, false, false)
	require.NoError(t, err)
	require.Equal(t, http.StatusGone, redeem(viewerCode).Code)
	require.Equal(t, http.StatusUnauthorized, read(shared.AccessToken))
	viewerCode = create("viewer-session")
	shared = exchange(viewerCode)
	require.NoError(t, users.TerminateSession(viewer, "viewer-session"))
	require.Equal(t, http.StatusGone, redeem(viewerCode).Code)
	require.Equal(t, http.StatusUnauthorized, read(shared.AccessToken))
	require.Equal(t, http.StatusNoContent, read(grant.AccessToken))
	_, err = db.Exec("UPDATE collections SET is_deleted = true WHERE collection_id = $1", album.ID)
	require.NoError(t, err)
	require.Equal(t, http.StatusUnauthorized, read(grant.AccessToken))
	_, err = db.Exec("UPDATE collections SET is_deleted = false WHERE collection_id = $1", album.ID)
	require.NoError(t, err)
	require.NoError(t, users.SetSuspended(t.Context(), owner, true))
	require.Equal(t, http.StatusGone, redeem(code).Code)
	require.Equal(t, http.StatusUnauthorized, read(grant.AccessToken))
}
