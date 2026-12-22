package api

import (
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/internal/testutil"
	"github.com/ente/museum/pkg/controller/access"
	castctrl "github.com/ente/museum/pkg/controller/cast"
	"github.com/ente/museum/pkg/controller/collections"
	"github.com/ente/museum/pkg/controller/public"
	"github.com/ente/museum/pkg/middleware"
	"github.com/ente/museum/pkg/repo"
	castrepo "github.com/ente/museum/pkg/repo/cast"
	publicrepo "github.com/ente/museum/pkg/repo/public"
	"github.com/ente/museum/pkg/utils/auth"
	"github.com/gin-gonic/gin"
	"github.com/patrickmn/go-cache"
	"github.com/stretchr/testify/require"
)

func TestCollectionAppIsolation(t *testing.T) {
	for _, app := range []ente.App{ente.Photos, ente.Locker} {
		t.Run(string(app), func(t *testing.T) {
			testutil.WithServerRoot(t)
			db := testutil.RequireTestDB(t)
			testutil.ResetTables(t, db)
			_, err := db.Exec(`DELETE FROM queue WHERE queue_name = $1`, repo.TrashCollectionQueueV3)
			require.NoError(t, err)
			t.Cleanup(func() {
				_, err := db.Exec(`DELETE FROM queue WHERE queue_name = $1`, repo.TrashCollectionQueueV3)
				require.NoError(t, err)
				testutil.ResetTables(t, db)
			})
			ownerID := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 1, Email: "owner@ente.com", CreationTime: 1})
			otherID := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 2, Email: "other@ente.com", CreationTime: 1})
			linkRepo := publicrepo.NewCollectionLinkRepository(db, "")
			collectionRepo := &repo.CollectionRepository{
				DB: db, CollectionLinkRepo: linkRepo, QueueRepo: &repo.QueueRepository{DB: db},
				SecretEncryptionKey: testutil.SecretEncryptionKey(),
			}
			castRepo := &castrepo.Repository{DB: db}
			accessCtrl := access.NewAccessController(collectionRepo, nil)
			owned := make(map[ente.App]int64)
			shared := make(map[ente.App]int64)
			for _, collectionApp := range []ente.App{ente.Photos, ente.Locker} {
				for _, userID := range []int64{ownerID, otherID} {
					collection, err := collectionRepo.Create(ente.Collection{
						Owner: ente.CollectionUser{ID: userID}, App: string(collectionApp), Type: "album",
						EncryptedKey: "key", KeyDecryptionNonce: "nonce", Name: "collection", UpdationTime: 1,
					})
					require.NoError(t, err)
					if userID == ownerID {
						owned[collectionApp] = collection.ID
						require.NoError(t, linkRepo.Insert(t.Context(), collection.ID, string(collectionApp), 0, 0, false, false, nil))
						code, err := castRepo.AddCode(t.Context(), "key", nil, "127.0.0.1", "device")
						require.NoError(t, err)
						_, err = castRepo.InsertCastData(t.Context(), ownerID, code, collection.ID, string(collectionApp), "payload")
						require.NoError(t, err)
					} else {
						shared[collectionApp] = collection.ID
						_, err = db.Exec(`INSERT INTO collection_shares(collection_id, from_user_id, to_user_id, encrypted_key, updation_time, role_type, shared_at)
							VALUES ($1, $2, $3, 'shared-key', 1, $4, 1)`, collection.ID, otherID, ownerID, ente.VIEWER)
						require.NoError(t, err)
					}
				}
			}
			userAuthRepo := &repo.UserAuthRepository{DB: db}
			const token = "collection-app-test-token"
			require.NoError(t, userAuthRepo.AddToken(ownerID, app, token, "127.0.0.1", "test"))
			authMiddleware := &middleware.AuthMiddleware{UserAuthRepo: userAuthRepo, Cache: cache.New(time.Minute, time.Minute)}
			collectionHandler := &CollectionHandler{Controller: &collections.CollectionController{
				AccessCtrl: accessCtrl, CollectionRepo: collectionRepo, CastRepo: castRepo,
				CollectionLinkCtrl: &public.CollectionLinkController{CollectionLinkRepo: linkRepo},
			}}
			gin.SetMode(gin.TestMode)
			router := gin.New()
			storage := router.Group("/", authMiddleware.TokenAuthMiddleware(nil), middleware.RejectAuthApp())
			storage.GET("/collections/:collectionID", collectionHandler.GetCollectionByID)
			storage.GET("/collections/file", collectionHandler.GetFile)
			storage.DELETE("/collections/v3/:collectionID", collectionHandler.TrashV3)
			castHandler := &CastHandler{Ctrl: castctrl.NewController(castRepo, accessCtrl)}
			storage.POST("/cast/cast-data", castHandler.InsertCastData)
			request := func(method, path string, clientApp ente.App) *httptest.ResponseRecorder {
				req := httptest.NewRequest(method, path, nil)
				req.Header.Set("X-Auth-Token", token)
				req.Header.Set("X-Client-Package", "io.ente."+string(clientApp))
				recorder := httptest.NewRecorder()
				router.ServeHTTP(recorder, req)
				return recorder
			}
			otherApp := ente.Photos
			if app == ente.Photos {
				otherApp = ente.Locker
			}
			t.Run("point_access", func(t *testing.T) {
				for _, ids := range []map[ente.App]int64{owned, shared} {
					for _, targetApp := range []ente.App{app, otherApp} {
						response := request(http.MethodGet, fmt.Sprintf("/collections/%d", ids[targetApp]), app)
						wantStatus := http.StatusForbidden
						if targetApp == app {
							wantStatus = http.StatusOK
						}
						require.Equal(t, wantStatus, response.Code, response.Body.String())
					}
				}
			})
			t.Run("file_status", func(t *testing.T) {
				album, err := collectionRepo.Create(ente.Collection{
					Owner: ente.CollectionUser{ID: otherID}, App: string(app), Type: "album",
					EncryptedKey: "key", KeyDecryptionNonce: "nonce", Name: "album", UpdationTime: 1,
				})
				require.NoError(t, err)
				var fileID int64
				err = db.QueryRow(`WITH f AS (
					INSERT INTO files(owner_id, file_decryption_header, thumbnail_decryption_header, metadata_decryption_header, encrypted_metadata, updation_time, info)
					VALUES ($1, 'file', 'thumb', 'meta', 'data', 1, '{}') RETURNING file_id
				) INSERT INTO collection_files(collection_id, file_id, encrypted_key, key_decryption_nonce, updation_time, c_owner_id, f_owner_id)
					SELECT $2, file_id, 'key', 'nonce', 1, $3, $1 FROM f RETURNING file_id`, ownerID, album.ID, otherID).Scan(&fileID)
				require.NoError(t, err)
				check := func(collectionID, fileID int64, status int, code string) {
					t.Helper()
					response := request(http.MethodGet, fmt.Sprintf("/collections/file?collectionID=%d&fileID=%d", collectionID, fileID), app)
					require.Equal(t, status, response.Code, response.Body.String())
					var result ente.ApiError
					require.NoError(t, json.Unmarshal(response.Body.Bytes(), &result))
					require.Equal(t, code, string(result.Code))
				}
				check(0, fileID, http.StatusBadRequest, "")
				check(album.ID, 0, http.StatusBadRequest, "")
				check(owned[otherApp], fileID, http.StatusForbidden, "")
				check(album.ID+1, fileID, http.StatusForbidden, "COLLECTION_NOT_ACCESSIBLE")
				check(album.ID, fileID, http.StatusForbidden, "COLLECTION_NOT_ACCESSIBLE")

				_, err = collectionRepo.Share(album.ID, otherID, ownerID, "key", "", ente.COLLABORATOR, 1, otherID, false, false)
				require.NoError(t, err)
				check(album.ID, fileID+1, http.StatusNotFound, "FILE_NOT_FOUND_IN_ALBUM")
				check(album.ID, fileID, http.StatusOK, "")

				_, err = db.Exec(`UPDATE collection_files SET is_deleted = TRUE WHERE collection_id = $1 AND file_id = $2`, album.ID, fileID)
				require.NoError(t, err)
				check(album.ID, fileID, http.StatusGone, "FILE_NOT_FOUND_IN_ALBUM")

				require.NoError(t, collectionRepo.UnShare(album.ID, ownerID))
				check(album.ID, fileID, http.StatusForbidden, "COLLECTION_NOT_ACCESSIBLE")
			})
			t.Run("cross_app_delete", func(t *testing.T) {
				id := owned[otherApp]
				path := fmt.Sprintf("/collections/v3/%d?collectionID=%d&keepFiles=false", id, id)
				response := request(http.MethodDelete, path, app)
				require.Equal(t, http.StatusForbidden, response.Code, response.Body.String())
				response = request(http.MethodDelete, path, otherApp)
				require.Equal(t, http.StatusUnauthorized, response.Code, response.Body.String())
				collection, err := collectionRepo.Get(id)
				require.NoError(t, err)
				require.False(t, collection.IsDeleted)
				require.Len(t, collection.PublicURLs, 1)
				_, _, err = castRepo.GetCollectionAndCasterIDForToken(t.Context(), string(otherApp))
				require.NoError(t, err)
				var queued bool
				require.NoError(t, db.QueryRow(`SELECT EXISTS (SELECT 1 FROM queue WHERE queue_name = $1 AND item = $2)`, repo.TrashCollectionQueueV3, strconv.FormatInt(id, 10)).Scan(&queued))
				require.False(t, queued)
			})
			t.Run("cast_pairing", func(t *testing.T) {
				for _, ids := range []map[ente.App]int64{owned, shared} {
					for _, targetApp := range []ente.App{app, otherApp} {
						id := ids[targetApp]
						code, err := castRepo.AddCode(t.Context(), "key", nil, "127.0.0.1", "device")
						require.NoError(t, err)
						castToken := fmt.Sprintf("pairing-%d", id)
						body := fmt.Sprintf(`{"collectionID":%d,"deviceCode":"%s","castToken":"%s","encPayload":"payload"}`, id, code, castToken)
						req := httptest.NewRequest(http.MethodPost, "/cast/cast-data", strings.NewReader(body))
						req.Header.Set("Content-Type", "application/json")
						req.Header.Set("X-Auth-Token", token)
						req.Header.Set("X-Client-Package", "io.ente."+string(app))
						response := httptest.NewRecorder()
						router.ServeHTTP(response, req)
						if targetApp == app {
							require.Equal(t, http.StatusOK, response.Code, response.Body.String())
							ctx, _ := gin.CreateTestContext(httptest.NewRecorder())
							ctx.Request = httptest.NewRequest(http.MethodGet, "/cast/info", nil)
							castContext, err := castHandler.Ctrl.GetCollectionAndCasterIDForToken(ctx, castToken)
							require.NoError(t, err)
							require.Equal(t, id, castContext.CollectionID)
						} else {
							require.Equal(t, http.StatusForbidden, response.Code, response.Body.String())
							payload, err := castRepo.GetEncCastData(t.Context(), code)
							require.NoError(t, err)
							require.Nil(t, payload)
						}
					}
				}
			})
			t.Run("same_app_delete", func(t *testing.T) {
				id := owned[app]
				response := request(http.MethodDelete, fmt.Sprintf("/collections/v3/%d?collectionID=%d&keepFiles=false", id, id), app)
				require.Equal(t, http.StatusOK, response.Code, response.Body.String())
				collection, err := collectionRepo.Get(id)
				require.NoError(t, err)
				require.True(t, collection.IsDeleted)
				response = request(http.MethodGet, fmt.Sprintf("/collections/file?collectionID=%d&fileID=1", id), app)
				require.Equal(t, http.StatusForbidden, response.Code)
				require.Contains(t, response.Body.String(), "COLLECTION_NOT_ACCESSIBLE")
				var queued bool
				require.NoError(t, db.QueryRow(`SELECT EXISTS (SELECT 1 FROM queue WHERE queue_name = $1 AND item = $2)`, repo.TrashCollectionQueueV3, strconv.FormatInt(id, 10)).Scan(&queued))
				require.True(t, queued)
			})
			t.Run("cast_access", func(t *testing.T) {
				ctx, _ := gin.CreateTestContext(httptest.NewRecorder())
				ctx.Request = httptest.NewRequest(http.MethodGet, "/cast/collection", nil)
				ctx.Request.Header.Set("X-Client-Package", "io.ente."+string(app))
				_, present := auth.GetAuthenticatedApp(ctx)
				require.False(t, present)
				castCtrl := castctrl.NewController(castRepo, accessCtrl)
				castCtx, err := castCtrl.GetCollectionAndCasterIDForToken(ctx, string(otherApp))
				require.NoError(t, err)
				require.Equal(t, owned[otherApp], castCtx.CollectionID)
				require.Equal(t, ownerID, castCtx.UserID)
			})
			t.Run("non_member_access", func(t *testing.T) {
				_, err := db.Exec(`DELETE FROM collection_shares WHERE to_user_id = $1`, ownerID)
				require.NoError(t, err)
				for _, id := range shared {
					response := request(http.MethodGet, fmt.Sprintf("/collections/%d", id), app)
					require.Equal(t, http.StatusNotFound, response.Code, response.Body.String())
				}
			})
		})
	}
}

func TestCollectionShareDecisions(t *testing.T) {
	testutil.WithServerRoot(t)
	db := testutil.RequireTestDB(t)
	testutil.ResetTables(t, db)
	t.Cleanup(func() { testutil.ResetTables(t, db) })
	owner := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 1, Email: "owner@example.com", CreationTime: 1})
	recipient := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 2, Email: "recipient@example.com", CreationTime: 1})
	collectionRepo := &repo.CollectionRepository{
		DB: db, SecretEncryptionKey: testutil.SecretEncryptionKey(),
		CollectionLinkRepo: publicrepo.NewCollectionLinkRepository(db, ""),
	}
	invite := func() int64 {
		t.Helper()
		album, err := collectionRepo.Create(ente.Collection{
			Owner: ente.CollectionUser{ID: owner}, App: string(ente.Photos), Type: "album",
			EncryptedKey: "owner-key", KeyDecryptionNonce: "nonce", Name: "Album", UpdationTime: 1,
		})
		require.NoError(t, err)
		_, err = db.Exec(`INSERT INTO collection_shares(collection_id, from_user_id, to_user_id, invited_by_user_id,
			acceptance_status, encrypted_key, role_type, shared_at, updation_time)
			VALUES ($1, $2, $3, $2, 'PENDING', 'share-key', 'VIEWER', 2, 2)`, album.ID, owner, recipient)
		require.NoError(t, err)
		return album.ID
	}
	accepted, declined := invite(), invite()
	userAuthRepo := &repo.UserAuthRepository{DB: db}
	for _, app := range []ente.App{ente.Photos, ente.Locker} {
		require.NoError(t, userAuthRepo.AddToken(recipient, app, string(app)+"-token", "127.0.0.1", "test"))
	}
	authMiddleware := &middleware.AuthMiddleware{UserAuthRepo: userAuthRepo, Cache: cache.New(time.Minute, time.Minute)}
	h := &CollectionHandler{Controller: &collections.CollectionController{CollectionRepo: collectionRepo}}
	router := gin.New()
	storage := router.Group("/collections", authMiddleware.TokenAuthMiddleware(nil), middleware.RejectAuthApp())
	storage.POST("/share-requests/accept", h.AcceptCollectionShares)
	storage.POST("/share-requests/decline", h.DeclineCollectionShares)
	storage.GET("/v2", h.GetV2)
	request := func(method, path, body string, app ente.App, want int) string {
		t.Helper()
		req := httptest.NewRequest(method, "/collections/"+path, strings.NewReader(body))
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set("X-Client-Package", "io.ente."+string(app))
		if app != "" {
			req.Header.Set("X-Auth-Token", string(app)+"-token")
		}
		recorder := httptest.NewRecorder()
		router.ServeHTTP(recorder, req)
		require.Equal(t, want, recorder.Code, "%s: %s", path, recorder.Body.String())
		return recorder.Body.String()
	}

	accept := fmt.Sprintf(`{"inviterUserID":%d,"collectionIDs":[%d],"autoAcceptFuture":true}`, owner, accepted)
	decline := fmt.Sprintf(`{"inviterUserID":%d,"collectionIDs":[%d]}`, owner, declined)
	request(http.MethodPost, "share-requests/accept", accept, "", http.StatusUnauthorized)
	request(http.MethodPost, "share-requests/decline", decline, ente.Locker, http.StatusForbidden)
	request(http.MethodPost, "share-requests/accept", `{}`, ente.Photos, http.StatusBadRequest)
	require.Empty(t, request(http.MethodPost, "share-requests/accept", accept, ente.Photos, http.StatusOK))
	require.Empty(t, request(http.MethodPost, "share-requests/decline", decline, ente.Photos, http.StatusOK))

	body := request(http.MethodGet, "v2?sinceTime=2&includePendingShares=true", "", ente.Photos, http.StatusOK)
	var sync struct {
		Collections   []ente.Collection
		PendingShares []ente.PendingShare
	}
	require.NoError(t, json.Unmarshal([]byte(body), &sync))
	require.Equal(t, []ente.PendingShare{}, sync.PendingShares)
	deleted := make(map[int64]bool)
	for _, album := range sync.Collections {
		deleted[album.ID] = album.IsDeleted
	}
	require.Equal(t, map[int64]bool{accepted: false, declined: true}, deleted)
}
