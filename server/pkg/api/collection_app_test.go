package api

import (
	"encoding/base64"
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
	"github.com/ente/museum/pkg/controller"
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
			storage := router.Group("/", authMiddleware.TokenAuthMiddleware(nil), middleware.RequireStorageApp())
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
	admin := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 3, Email: "admin@example.com", CreationTime: 1})
	_, err := db.Exec(`INSERT INTO remote_store(user_id, key_name, key_value) VALUES
		($1, 'internalUser', 'true'), ($2, 'internalUser', 'true')`, owner, recipient)
	require.NoError(t, err)
	collectionRepo := &repo.CollectionRepository{
		DB: db, SecretEncryptionKey: testutil.SecretEncryptionKey(),
		CollectionLinkRepo: publicrepo.NewCollectionLinkRepository(db, ""),
	}
	createAlbum := func(app ente.App) (int64, string) {
		t.Helper()
		album, err := collectionRepo.Create(ente.Collection{
			Owner: ente.CollectionUser{ID: owner}, App: string(app), Type: "album",
			EncryptedKey: "owner-key", KeyDecryptionNonce: "nonce", Name: "Album", UpdationTime: 1,
		})
		require.NoError(t, err)
		var fileID int64
		err = db.QueryRow(`WITH f AS (
			INSERT INTO files(owner_id, file_decryption_header, thumbnail_decryption_header, metadata_decryption_header, encrypted_metadata, updation_time, info)
			VALUES ($1, 'file', 'thumb', 'meta', 'data', 1, '{}') RETURNING file_id
		) INSERT INTO collection_files(collection_id, file_id, encrypted_key, key_decryption_nonce, updation_time, c_owner_id, f_owner_id)
			SELECT $2, file_id, 'key', 'nonce', 1, $1, $1 FROM f RETURNING file_id`, owner, album.ID).Scan(&fileID)
		require.NoError(t, err)
		return album.ID, fmt.Sprintf("file?collectionID=%d&fileID=%d", album.ID, fileID)
	}
	userAuthRepo := &repo.UserAuthRepository{DB: db}
	for _, app := range []ente.App{ente.Photos, ente.Locker} {
		for _, userID := range []int64{owner, admin, recipient} {
			require.NoError(t, userAuthRepo.AddToken(userID, app, fmt.Sprintf("%s-%d", app, userID), "127.0.0.1", "test"))
		}
	}
	authMiddleware := &middleware.AuthMiddleware{UserAuthRepo: userAuthRepo, Cache: cache.New(time.Minute, time.Minute)}
	userRepo := &repo.UserRepository{DB: db, HashingKey: testutil.HashingKey(), SecretEncryptionKey: testutil.SecretEncryptionKey()}
	h := &CollectionHandler{Controller: &collections.CollectionController{
		CollectionRepo: collectionRepo, UserRepo: userRepo, AccessCtrl: access.NewAccessController(collectionRepo, nil),
		UserLookup: controller.NewUserLookupController(userRepo, nil), PushCtrl: &controller.PushController{},
		CastRepo: &castrepo.Repository{DB: db},
	}}
	router := gin.New()
	storage := router.Group("/collections", authMiddleware.TokenAuthMiddleware(nil), middleware.RequireStorageApp())
	storage.POST("/share", h.Share)
	storage.POST("/unshare", h.UnShare)
	storage.GET("/file", h.GetFile)
	storage.POST("/leave/:collectionID", h.Leave)
	storage.PUT("/sharee-magic-metadata", h.ShareeMagicMetadataUpdate)
	storage.POST("/share-requests/accept", h.AcceptCollectionShareRequest)
	storage.POST("/share-requests/decline", h.DeclineCollectionShareRequest)
	storage.GET("/v2", h.GetV2)
	request := func(actor int64, method, path, body string, app ente.App, want int) string {
		t.Helper()
		req := httptest.NewRequest(method, "/collections/"+path, strings.NewReader(body))
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set("X-Client-Package", "io.ente."+string(app))
		if app != "" {
			req.Header.Set("X-Auth-Token", fmt.Sprintf("%s-%d", app, actor))
		}
		recorder := httptest.NewRecorder()
		router.ServeHTTP(recorder, req)
		require.Equal(t, want, recorder.Code, "%s: %s", path, recorder.Body.String())
		return recorder.Body.String()
	}

	type syncResponse struct {
		Collections   []ente.Collection
		PendingShares []ente.PendingCollectionShare
	}
	var since int64
	checkSync := func(wantInviters map[int64]int64, wantDeleted map[int64]bool) {
		t.Helper()
		path := fmt.Sprintf("v2?sinceTime=%d&includePendingShares=true", since)
		body := request(recipient, http.MethodGet, path, "", ente.Photos, http.StatusOK)
		var sync syncResponse
		require.NoError(t, json.Unmarshal([]byte(body), &sync))
		require.NotNil(t, sync.PendingShares)
		require.Len(t, sync.PendingShares, len(wantInviters))
		require.Len(t, sync.Collections, len(wantDeleted))
		inviters := make(map[int64]int64)
		for _, share := range sync.PendingShares {
			require.Equal(t, owner, share.Owner.ID)
			inviters[share.ID] = share.InvitedBy.ID
		}
		require.Equal(t, wantInviters, inviters)
		deleted := make(map[int64]bool)
		for _, album := range sync.Collections {
			deleted[album.ID] = album.IsDeleted
			since = max(since, album.UpdationTime)
		}
		require.Equal(t, wantDeleted, deleted)
	}

	first, firstFile := createAlbum(ente.Photos)
	second, secondFile := createAlbum(ente.Photos)
	key := base64.StdEncoding.EncodeToString(make([]byte, ente.ClassicalSealedKeyLength))
	grantAdmin := fmt.Sprintf(`{"collectionID":%d,"email":"admin@example.com","role":"ADMIN","encryptedKey":"%s"}`, second, key)
	invite := `{"collectionID":%d,"email":"recipient@example.com","encryptedKey":"` + key + `"}`
	secondInvite := fmt.Sprintf(invite, second)
	request(owner, http.MethodPost, "share", grantAdmin, ente.Photos, http.StatusOK)
	request(admin, http.MethodGet, secondFile, "", ente.Photos, http.StatusOK)
	const sharees = `{"sharees":[{"id":2,"email":"recipient@example.com","name":"","role":"VIEWER"}]}`
	require.JSONEq(t, sharees, request(owner, http.MethodPost, "share", fmt.Sprintf(invite, first), ente.Photos, http.StatusOK))
	request(admin, http.MethodPost, "share", secondInvite, ente.Photos, http.StatusOK)
	checkSync(map[int64]int64{first: owner, second: admin}, map[int64]bool{first: true, second: true})
	request(recipient, http.MethodGet, firstFile, "", ente.Photos, http.StatusForbidden)
	request(recipient, http.MethodGet, secondFile, "", ente.Photos, http.StatusForbidden)

	request(recipient, http.MethodPost, fmt.Sprintf("leave/%d", first), "", ente.Photos, http.StatusOK)
	metadata := fmt.Sprintf(`{"id":%d,"magicMetadata":{"version":1,"count":1,"data":"data","header":"header"}}`, first)
	request(recipient, http.MethodPut, "sharee-magic-metadata", metadata, ente.Photos, http.StatusNotFound)
	checkSync(map[int64]int64{first: owner, second: admin}, map[int64]bool{})

	locker, lockerFile := createAlbum(ente.Locker)
	require.JSONEq(t, sharees, request(owner, http.MethodPost, "share", fmt.Sprintf(invite, locker), ente.Locker, http.StatusOK))
	request(recipient, http.MethodGet, lockerFile, "", ente.Locker, http.StatusOK)
	ordinary := request(recipient, http.MethodGet, "v2", "", ente.Locker, http.StatusOK)
	var lockerSync struct{ Collections []ente.Collection }
	require.NoError(t, json.Unmarshal([]byte(ordinary), &lockerSync))
	require.Len(t, lockerSync.Collections, 1)
	require.Equal(t, locker, lockerSync.Collections[0].ID)
	require.Equal(t, key, lockerSync.Collections[0].EncryptedKey)
	require.NotContains(t, ordinary, "pendingShares")
	require.JSONEq(t, ordinary, request(recipient, http.MethodGet, "v2?includePendingShares=true", "", ente.Locker, http.StatusOK))

	accept := fmt.Sprintf(`{"inviterUserID":%d,"collectionIDs":[%d],"autoAcceptFuture":true}`, owner, first)
	decision := fmt.Sprintf(`{"inviterUserID":%d,"collectionIDs":[%d]}`, admin, second)
	_, err = db.Exec(`UPDATE remote_store SET key_value = 'false' WHERE user_id = $1 AND key_name = 'internalUser'`, recipient)
	require.NoError(t, err)
	checkSync(map[int64]int64{}, map[int64]bool{})
	request(recipient, http.MethodPost, "share-requests/accept", accept, ente.Photos, http.StatusOK)
	request(recipient, http.MethodPost, "share-requests/decline", decision, ente.Photos, http.StatusOK)
	request(recipient, http.MethodGet, firstFile, "", ente.Photos, http.StatusForbidden)
	_, err = db.Exec(`UPDATE remote_store SET key_value = 'true' WHERE user_id = $1 AND key_name = 'internalUser'`, recipient)
	require.NoError(t, err)
	checkSync(map[int64]int64{first: owner, second: admin}, map[int64]bool{})

	request(recipient, http.MethodPost, "share-requests/accept", accept, "", http.StatusUnauthorized)
	request(recipient, http.MethodPost, "share-requests/decline", decision, ente.Locker, http.StatusForbidden)
	request(recipient, http.MethodPost, "share-requests/accept", `{}`, ente.Photos, http.StatusBadRequest)
	require.Empty(t, request(recipient, http.MethodPost, "share-requests/accept", accept, ente.Photos, http.StatusOK))

	require.NoError(t, userRepo.SetKeyAttributes(recipient, ente.KeyAttributes{
		KEKSalt: "salt", EncryptedKey: "key", KeyDecryptionNonce: "nonce", PublicKey: "public-key",
		EncryptedSecretKey: "secret-key", SecretKeyDecryptionNonce: "secret-nonce", MemLimit: 1, OpsLimit: 1,
	}))
	_, publicKey := testutil.PQKeyPair(t)
	_, err = userRepo.SetPQKeyAttributesIfAbsent(recipient, ente.PQKeyAttributes{
		PublicKey: publicKey, EncryptedSecretKey: "pq-secret-key", SecretKeyDecryptionNonce: "pq-secret-nonce",
	})
	require.NoError(t, err)
	path := fmt.Sprintf("v2?sinceTime=%d&includePendingShares=true&pq=true", since)
	body := request(recipient, http.MethodGet, path, "", ente.Photos, http.StatusOK)
	var sync syncResponse
	require.NoError(t, json.Unmarshal([]byte(body), &sync))
	require.Len(t, sync.Collections, 1)
	require.Equal(t, first, sync.Collections[0].ID)
	require.Empty(t, sync.Collections[0].EncryptedKey)
	require.NotEmpty(t, sync.Collections[0].PQWrappedEncryptedKey)
	require.Len(t, sync.PendingShares, 1)
	require.Equal(t, second, sync.PendingShares[0].ID)
	require.Empty(t, sync.PendingShares[0].EncryptedKey)
	require.NotEmpty(t, sync.PendingShares[0].PQWrappedEncryptedKey)

	require.Empty(t, request(recipient, http.MethodPost, "share-requests/decline", decision, ente.Photos, http.StatusOK))
	checkSync(map[int64]int64{}, map[int64]bool{first: false, second: true})
	request(recipient, http.MethodGet, firstFile, "", ente.Photos, http.StatusOK)
	request(recipient, http.MethodGet, secondFile, "", ente.Photos, http.StatusForbidden)

	request(admin, http.MethodPost, "share", secondInvite, ente.Photos, http.StatusOK)
	checkSync(map[int64]int64{second: admin}, map[int64]bool{second: true})
	withdraw := fmt.Sprintf(`{"collectionID":%d,"email":"recipient@example.com"}`, second)
	request(owner, http.MethodPost, "unshare", withdraw, ente.Photos, http.StatusOK)
	request(recipient, http.MethodPost, "share-requests/accept", decision, ente.Photos, http.StatusOK)
	checkSync(map[int64]int64{}, map[int64]bool{second: true})
	request(recipient, http.MethodGet, secondFile, "", ente.Photos, http.StatusForbidden)

	request(admin, http.MethodPost, "share", secondInvite, ente.Photos, http.StatusOK)
	checkSync(map[int64]int64{second: admin}, map[int64]bool{second: true})
	request(recipient, http.MethodGet, secondFile, "", ente.Photos, http.StatusForbidden)
	request(recipient, http.MethodPost, "share-requests/accept", decision, ente.Photos, http.StatusOK)
	checkSync(map[int64]int64{}, map[int64]bool{second: false})
	request(recipient, http.MethodGet, secondFile, "", ente.Photos, http.StatusOK)
}
