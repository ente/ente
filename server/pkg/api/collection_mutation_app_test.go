package api

import (
	"encoding/base64"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/internal/testutil"
	"github.com/ente/museum/pkg/controller"
	"github.com/ente/museum/pkg/controller/access"
	"github.com/ente/museum/pkg/controller/collections"
	"github.com/ente/museum/pkg/controller/email"
	"github.com/ente/museum/pkg/controller/public"
	"github.com/ente/museum/pkg/middleware"
	"github.com/ente/museum/pkg/repo"
	castrepo "github.com/ente/museum/pkg/repo/cast"
	publicrepo "github.com/ente/museum/pkg/repo/public"
	socialrepo "github.com/ente/museum/pkg/repo/social"
	"github.com/gin-gonic/gin"
	"github.com/patrickmn/go-cache"
	"github.com/spf13/viper"
	"github.com/stretchr/testify/require"
)

func TestCollectionMutationAppIsolation(t *testing.T) {
	testutil.WithServerRoot(t)
	db := testutil.RequireTestDB(t)
	testutil.ResetTables(t, db)
	t.Cleanup(func() { testutil.ResetTables(t, db) })
	silent := viper.GetBool("internal.silent")
	viper.Set("internal.silent", true)
	t.Cleanup(func() { viper.Set("internal.silent", silent) })
	ownerID := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 1, Email: "owner@ente.com", CreationTime: 1})
	memberID := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 2, Email: "member@ente.com", CreationTime: 1})
	adminID := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 3, Email: "admin@ente.com", CreationTime: 1})
	freeOwnerID := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 4, Email: "free-owner@ente.com", CreationTime: 1})
	testutil.InsertSubscription(t, db, testutil.SubscriptionFixture{UserID: ownerID, Storage: 1 << 30, ExpiryTime: 4102444800000000})
	testutil.InsertSubscription(t, db, testutil.SubscriptionFixture{UserID: freeOwnerID, Storage: ente.FreePlanStorage, ExpiryTime: 4102444800000000, ProductID: ente.FreePlanProductID})
	userRepo := &repo.UserRepository{DB: db, HashingKey: testutil.HashingKey(), SecretEncryptionKey: testutil.SecretEncryptionKey()}
	linkRepo := publicrepo.NewCollectionLinkRepository(db, "")
	linkRepo.Cache = publicrepo.NewLinkCache(time.Minute, time.Minute)
	collectionRepo := &repo.CollectionRepository{DB: db, CollectionLinkRepo: linkRepo, SecretEncryptionKey: testutil.SecretEncryptionKey()}
	h := &CollectionHandler{Controller: &collections.CollectionController{
		AccessCtrl: access.NewAccessController(collectionRepo, nil), CollectionRepo: collectionRepo,
		CastRepo: &castrepo.Repository{DB: db}, CollectionLinkCtrl: &public.CollectionLinkController{CollectionLinkRepo: linkRepo, CollectionRepo: collectionRepo, JwtSecret: []byte("collection-link-test-secret")},
		BillingCtrl: &controller.BillingController{UserRepo: userRepo, BillingRepo: &repo.BillingRepository{DB: db}},
		UserLookup:  controller.NewUserLookupController(userRepo, nil), PushCtrl: &controller.PushController{},
		EmailCtrl: &email.EmailNotificationController{UserRepo: userRepo},
	}}
	userAuthRepo := &repo.UserAuthRepository{DB: db}
	authMiddleware := &middleware.AuthMiddleware{UserAuthRepo: userAuthRepo, Cache: cache.New(time.Minute, time.Minute)}
	router := gin.New()
	storage := router.Group("/collections", authMiddleware.TokenAuthMiddleware(nil), middleware.RequireStorageApp())
	linkAuth := &middleware.CollectionLinkMiddleware{
		CollectionLinkRepo: linkRepo, CollectionRepo: collectionRepo, Cache: linkRepo.Cache,
		BillingCtrl: h.Controller.BillingCtrl, PublicCollectionCtrl: h.Controller.CollectionLinkCtrl,
	}
	publicAPI := router.Group("/public-collection", linkAuth.Authenticate(func(c *gin.Context) string { return c.FullPath() }))
	socialHandler := &PublicCommentsHandler{AnonIdentityCtrl: &public.AnonIdentityController{
		JwtSecret: []byte("guest-identity-test-secret"), AnonUsersRepo: &socialrepo.AnonUsersRepository{DB: db},
	}}
	publicAPI.POST("/anon-identity", socialHandler.CreateAnonIdentity)
	storage.POST("/share-url", h.ShareURL)
	storage.PUT("/share-url", h.UpdateShareURL)
	storage.DELETE("/share-url/:collectionID", h.UnShareURL)
	storage.POST("/share", h.Share)
	storage.POST("/share/batch", h.BatchShare)
	storage.POST("/share/bulk", h.BulkShare)
	storage.POST("/unshare", h.UnShare)
	storage.POST("/unshare/bulk", h.BulkUnShare)
	storage.POST("/rename", h.Rename)
	storage.PUT("/magic-metadata", h.PrivateMagicMetadataUpdate)
	storage.PUT("/public-magic-metadata", h.PublicMagicMetadataUpdate)
	storage.POST("/join-link", h.JoinLink)
	storage.POST("/leave/:collectionID", h.Leave)
	storage.GET("/file", h.GetFile)
	actionRepo := &repo.CollectionActionsRepository{DB: db}
	actionHandler := &CollectionActionsHandler{Controller: &controller.CollectionActionsController{Repo: actionRepo}}
	actionsAPI := router.Group("/collection-actions", authMiddleware.TokenAuthMiddleware(nil), middleware.RequireStorageApp())
	actionsAPI.GET("/pending-remove", actionHandler.ListPendingRemove)
	actionsAPI.GET("/delete-suggestions", actionHandler.ListDeleteSuggestions)
	actionsAPI.POST("/reject-delete-suggestions", actionHandler.RejectDeleteSuggestions)
	snapshot := func(id int64) string {
		var state string
		err := db.QueryRow(`SELECT jsonb_build_object('collection', to_jsonb(c),
			'shares', (SELECT jsonb_agg(to_jsonb(s) ORDER BY to_user_id) FROM collection_shares s WHERE s.collection_id = c.collection_id),
			'links', (SELECT jsonb_agg(to_jsonb(l) ORDER BY id) FROM public_collection_tokens l WHERE l.collection_id = c.collection_id))::text FROM collections c WHERE collection_id = $1`, id).Scan(&state)
		require.NoError(t, err)
		return state
	}
	key := base64.StdEncoding.EncodeToString(make([]byte, 80))
	share := `{"collectionID":%[1]d,"email":"member@ente.com","encryptedKey":"` + key + `","role":"ADMIN"}`
	metadata := `{"id":%[1]d,"magicMetadata":{"version":1,"count":1,"data":"data","header":"header"}}`
	cases := []struct {
		name, method, path, body  string
		link, member, admin, bulk bool
	}{
		{name: "create_link", method: "POST", path: "/share-url", body: `{"collectionID":%[1]d}`},
		{name: "edit_link", method: "PUT", path: "/share-url", body: `{"collectionID":%[1]d,"disablePassword":true,"deviceLimit":0}`, link: true},
		{name: "disable_link", method: "DELETE", path: "/share-url/%[1]d", link: true},
		{name: "share", method: "POST", path: "/share", body: share, admin: true},
		{name: "batch_share", method: "POST", path: "/share/batch", body: `{"shares":[` + share + `]}`, admin: true},
		{name: "bulk_share", method: "POST", path: "/share/bulk", body: `{"recipientUserID":2,"recipientEmail":"member@ente.com","source":"manual","collections":[{"collectionID":%[1]d,"encryptedKey":"` + key + `","role":"ADMIN"}]}`, admin: true, bulk: true},
		{name: "unshare", method: "POST", path: "/unshare", body: `{"collectionID":%[1]d,"email":"member@ente.com"}`, admin: true},
		{name: "bulk_unshare", method: "POST", path: "/unshare/bulk", body: `{"recipientUserID":2,"source":"manual","collectionIDs":[%[1]d]}`, admin: true, bulk: true},
		{name: "rename", method: "POST", path: "/rename", body: `{"collectionID":%[1]d,"encryptedName":"renamed","nameDecryptionNonce":"nonce"}`},
		{name: "private_metadata", method: "PUT", path: "/magic-metadata", body: metadata},
		{name: "public_metadata", method: "PUT", path: "/public-magic-metadata", body: metadata},
		{name: "join", method: "POST", path: "/join-link", body: `{"collectionID":%[1]d,"encryptedKey":"` + key + `"}`, link: true, member: true},
		{name: "leave", method: "POST", path: "/leave/%[1]d", member: true},
		{name: "file", method: "GET", path: "/file?collectionID=%[1]d&fileID=%[2]d"},
		{name: "shared_file", method: "GET", path: "/file?collectionID=%[1]d&fileID=%[2]d", member: true},
	}
	for _, app := range []ente.App{ente.Photos, ente.Locker} {
		for _, userID := range []int64{ownerID, memberID, adminID, freeOwnerID} {
			require.NoError(t, userAuthRepo.AddToken(userID, app, fmt.Sprintf("%s-%d", app, userID), "127.0.0.1", "test"))
		}
		linkRequest := func(t *testing.T, method string, actorID, collectionID int64, fields string, wantStatus int) string {
			t.Helper()
			req := httptest.NewRequest(method, "/collections/share-url", strings.NewReader(fmt.Sprintf(`{"collectionID":%d,%s}`, collectionID, fields)))
			req.Header.Set("Content-Type", "application/json")
			req.Header.Set("X-Auth-Token", fmt.Sprintf("%s-%d", app, actorID))
			req.Header.Set("X-Client-Package", "io.ente."+string(app))
			response := httptest.NewRecorder()
			router.ServeHTTP(response, req)
			require.Equal(t, wantStatus, response.Code, "%s: %s", fields, response.Body.String())
			return response.Body.String()
		}
		t.Run(string(app)+"/free_device_limit", func(t *testing.T) {
			album, err := collectionRepo.Create(ente.Collection{Owner: ente.CollectionUser{ID: freeOwnerID}, App: string(app), Type: "album", Name: "album", EncryptedKey: "key", KeyDecryptionNonce: "nonce", UpdationTime: 1})
			require.NoError(t, err)
			updateLimit := func(limit, wantStatus int) string {
				return linkRequest(t, http.MethodPut, freeOwnerID, album.ID, fmt.Sprintf(`"deviceLimit":%d`, limit), wantStatus)
			}
			checkSavedLimit := func(want int) {
				t.Helper()
				saved, err := linkRepo.GetActiveCollectionLinkRow(t.Context(), album.ID)
				require.NoError(t, err)
				require.Equal(t, want, saved.DeviceLimit)
			}
			linkRequest(t, http.MethodPost, freeOwnerID, album.ID, `"deviceLimit":0`, http.StatusOK)
			checkSavedLimit(10)
			for _, limit := range []int{2, 5, 10, 1} {
				updateLimit(limit, http.StatusOK)
				checkSavedLimit(limit)
			}
			for _, limit := range []int{0, 11, 25, 50} {
				require.Contains(t, updateLimit(limit, http.StatusForbidden), string(ente.LinkEditNotAllowed))
			}
			updateLimit(-1, http.StatusBadRequest)
			checkSavedLimit(1)
		})
		t.Run(string(app)+"/approval_setting", func(t *testing.T) {
			album, err := collectionRepo.Create(ente.Collection{Owner: ente.CollectionUser{ID: ownerID}, App: string(app), Type: "album", Name: "album", EncryptedKey: "key", KeyDecryptionNonce: "nonce", UpdationTime: 1})
			require.NoError(t, err)
			_, err = collectionRepo.Share(album.ID, ownerID, adminID, "admin-key", "", ente.ADMIN, 1, ownerID, false, false)
			require.NoError(t, err)
			created := linkRequest(t, http.MethodPost, ownerID, album.ID, `"enableCollect":true,"enableComment":false,"requireApproval":true`, http.StatusOK)
			require.Contains(t, created, `"requireApproval":false`)
			linkRequest(t, http.MethodPut, adminID, album.ID, `"requireApproval":true`, http.StatusForbidden)
			if app == ente.Locker {
				linkRequest(t, http.MethodPut, ownerID, album.ID, `"requireApproval":true`, http.StatusBadRequest)
				return
			}

			enabled := linkRequest(t, http.MethodPut, ownerID, album.ID, `"requireApproval":true`, http.StatusOK)
			require.Contains(t, enabled, `"requireApproval":true`)
			updated := linkRequest(t, http.MethodPut, ownerID, album.ID, `"enableJoin":false`, http.StatusOK)
			require.Contains(t, updated, `"requireApproval":true`)

			link, err := linkRepo.GetActiveCollectionLinkRow(t.Context(), album.ID)
			require.NoError(t, err)
			requestIdentity := func() *httptest.ResponseRecorder {
				body := `{"cipher":"` + base64.StdEncoding.EncodeToString(make([]byte, 20)) + `","nonce":"nonce"}`
				req := httptest.NewRequest(http.MethodPost, "/public-collection/anon-identity", strings.NewReader(body))
				req.Header.Set("Content-Type", "application/json")
				req.Header.Set("X-Auth-Access-Token", link.Token)
				response := httptest.NewRecorder()
				router.ServeHTTP(response, req)
				return response
			}
			guest := requestIdentity()
			require.Equal(t, http.StatusCreated, guest.Code, guest.Body.String())
			var identity public.AnonIdentityResponse
			require.NoError(t, json.Unmarshal(guest.Body.Bytes(), &identity))
			require.NotEmpty(t, identity.Token)
			require.NotEmpty(t, identity.AnonUserID)

			disabled := linkRequest(t, http.MethodPut, ownerID, album.ID, `"requireApproval":false`, http.StatusOK)
			require.Contains(t, disabled, `"requireApproval":false`)
			require.Equal(t, http.StatusMethodNotAllowed, requestIdentity().Code)
			linkRequest(t, http.MethodPut, ownerID, album.ID, `"enableComment":true`, http.StatusOK)
			require.Equal(t, http.StatusCreated, requestIdentity().Code)
		})
		for _, tc := range cases {
			actors := []int64{ownerID}
			if tc.member {
				actors = []int64{memberID}
			}
			if tc.admin {
				actors = append(actors, adminID)
			}
			for _, actorID := range actors {
				for _, targetApp := range []ente.App{ente.Photos, ente.Locker} {
					t.Run(fmt.Sprintf("%s/%s/actor_%d/%s", app, tc.name, actorID, targetApp), func(t *testing.T) {
						collection, err := collectionRepo.Create(ente.Collection{Owner: ente.CollectionUser{ID: ownerID}, App: string(targetApp), Type: "album", EncryptedKey: "key", KeyDecryptionNonce: "nonce", Name: "album", UpdationTime: 1})
						require.NoError(t, err)
						id := collection.ID
						if tc.name != "join" {
							_, err = collectionRepo.Share(id, ownerID, memberID, "original-key", "", ente.VIEWER, 1, ownerID, false, false)
							require.NoError(t, err)
						}
						_, err = collectionRepo.Share(id, ownerID, adminID, "admin-key", "", ente.ADMIN, 1, ownerID, false, false)
						require.NoError(t, err)
						linkToken := fmt.Sprintf("link-%d", id)
						if tc.link {
							enableJoin := true
							require.NoError(t, linkRepo.Insert(t.Context(), id, linkToken, 0, 1, false, false, &enableJoin))
							if tc.name == "edit_link" {
								_, err = db.Exec(`UPDATE public_collection_tokens SET pw_hash = 'password', pw_nonce = 'nonce', mem_limit = 67108864, ops_limit = 2 WHERE collection_id = $1`, id)
								require.NoError(t, err)
							}
						}
						var fileID int64
						if tc.method == "GET" {
							err = db.QueryRow(`WITH f AS (INSERT INTO files(owner_id, file_decryption_header, thumbnail_decryption_header, metadata_decryption_header, encrypted_metadata, updation_time, info) VALUES ($1, 'file', 'thumb', 'meta', 'data', 1, '{}') RETURNING file_id)
								INSERT INTO collection_files(collection_id, file_id, encrypted_key, key_decryption_nonce, updation_time, c_owner_id, f_owner_id) SELECT $2, file_id, 'key', 'nonce', 1, $1, $1 FROM f RETURNING file_id`, ownerID, id).Scan(&fileID)
							require.NoError(t, err)
						}

						before := snapshot(id)
						format := func(s string) string {
							if strings.Contains(s, "%[") {
								return fmt.Sprintf(s, id, fileID)
							}
							return s
						}
						req := httptest.NewRequest(tc.method, "/collections"+format(tc.path), strings.NewReader(format(tc.body)))
						req.Header.Set("Content-Type", "application/json")
						req.Header.Set("X-Auth-Token", fmt.Sprintf("%s-%d", app, actorID))
						req.Header.Set("X-Client-Package", "io.ente."+string(app))
						req.Header.Set("X-Auth-Access-Token", linkToken)
						response := httptest.NewRecorder()
						router.ServeHTTP(response, req)
						if app != targetApp {
							require.Equal(t, before, snapshot(id), "cross-app request changed persistent state")
							if tc.bulk {
								require.Equal(t, http.StatusOK, response.Code, response.Body.String())
								require.JSONEq(t, fmt.Sprintf(`{"results":[{"collectionID":%d,"status":"failed"}]}`, id), response.Body.String())
							} else {
								require.Equal(t, http.StatusForbidden, response.Code, response.Body.String())
							}
						} else {
							require.Equal(t, http.StatusOK, response.Code, response.Body.String())
							if tc.method != "GET" {
								require.NotEqual(t, before, snapshot(id), "same-app mutation did not persist")
							}
						}
					})
				}
			}
		}
		t.Run(string(app)+"/mixed_bulk", func(t *testing.T) {
			ids := make(map[ente.App]int64)
			for _, targetApp := range []ente.App{ente.Photos, ente.Locker} {
				collection, err := collectionRepo.Create(ente.Collection{Owner: ente.CollectionUser{ID: ownerID}, App: string(targetApp), Type: "album", EncryptedKey: "key", KeyDecryptionNonce: "nonce", Name: "album", UpdationTime: 1})
				require.NoError(t, err)
				ids[targetApp] = collection.ID
				_, err = collectionRepo.Share(collection.ID, ownerID, memberID, "original-key", "", ente.VIEWER, 1, ownerID, false, false)
				require.NoError(t, err)
			}
			otherApp := ente.Photos
			if app == ente.Photos {
				otherApp = ente.Locker
			}
			for _, operation := range []string{"share", "unshare"} {
				before := snapshot(ids[otherApp])
				body := fmt.Sprintf(`{"recipientUserID":2,"recipientEmail":"member@ente.com","source":"manual","collections":[{"collectionID":%d,"encryptedKey":"%s","role":"ADMIN"},{"collectionID":%d,"encryptedKey":"%s","role":"ADMIN"}]}`, ids[ente.Photos], key, ids[ente.Locker], key)
				status := "shared"
				if operation == "unshare" {
					body = fmt.Sprintf(`{"recipientUserID":2,"source":"manual","collectionIDs":[%d,%d]}`, ids[ente.Photos], ids[ente.Locker])
					status = "unshared"
				}
				req := httptest.NewRequest("POST", "/collections/"+operation+"/bulk", strings.NewReader(body))
				req.Header.Set("Content-Type", "application/json")
				req.Header.Set("X-Auth-Token", fmt.Sprintf("%s-%d", app, ownerID))
				req.Header.Set("X-Client-Package", "io.ente."+string(app))
				response := httptest.NewRecorder()
				router.ServeHTTP(response, req)
				require.Equal(t, http.StatusOK, response.Code, response.Body.String())
				statuses := map[ente.App]string{app: status, otherApp: "failed"}
				require.JSONEq(t, fmt.Sprintf(`{"results":[{"collectionID":%d,"status":"%s"},{"collectionID":%d,"status":"%s"}]}`, ids[ente.Photos], statuses[ente.Photos], ids[ente.Locker], statuses[ente.Locker]), response.Body.String())
				require.Equal(t, before, snapshot(ids[otherApp]))
			}
		})
		t.Run(string(app)+"/actions", func(t *testing.T) {
			t.Cleanup(func() {
				_, err := db.Exec(`DELETE FROM collection_actions`)
				require.NoError(t, err)
			})
			ids := make(map[ente.App]int64)
			files := make(map[ente.App]int64)
			for _, targetApp := range []ente.App{ente.Photos, ente.Locker} {
				collection, err := collectionRepo.Create(ente.Collection{Owner: ente.CollectionUser{ID: ownerID}, App: string(targetApp), Type: "album", EncryptedKey: "key", KeyDecryptionNonce: "nonce", Name: "album", UpdationTime: 1})
				require.NoError(t, err)
				ids[targetApp] = collection.ID
				var fileID int64
				err = db.QueryRow(`WITH f AS (INSERT INTO files(owner_id, file_decryption_header, thumbnail_decryption_header, metadata_decryption_header, encrypted_metadata, updation_time, info) VALUES ($1, 'file', 'thumb', 'meta', 'data', 1, '{}') RETURNING file_id)
					INSERT INTO collection_files(collection_id, file_id, encrypted_key, key_decryption_nonce, updation_time, c_owner_id, f_owner_id, action) SELECT $2, file_id, 'key', 'nonce', 1, $1, $1, $3 FROM f RETURNING file_id`, ownerID, collection.ID, ente.ActionRemove).Scan(&fileID)
				require.NoError(t, err)
				files[targetApp] = fileID
				for _, action := range []string{ente.ActionRemove, ente.ActionDeleteSuggested} {
					for _, id := range []int64{fileID, -fileID} {
						_, err = actionRepo.Create(t.Context(), ownerID, memberID, collection.ID, targetApp, &id, nil, action, true, 1)
						require.NoError(t, err)
					}
				}
			}
			otherApp := ente.Photos
			if app == ente.Photos {
				otherApp = ente.Locker
			}
			for _, path := range []string{"pending-remove", "delete-suggestions", "reject-delete-suggestions"} {
				method := http.MethodGet
				body := ""
				if path == "reject-delete-suggestions" {
					method = http.MethodPost
					body = fmt.Sprintf(`{"fileIDs":[%d,%d]}`, files[ente.Photos], files[ente.Locker])
				}
				req := httptest.NewRequest(method, "/collection-actions/"+path, strings.NewReader(body))
				req.Header.Set("Content-Type", "application/json")
				req.Header.Set("X-Auth-Token", fmt.Sprintf("%s-%d", app, ownerID))
				req.Header.Set("X-Client-Package", "io.ente."+string(app))
				response := httptest.NewRecorder()
				router.ServeHTTP(response, req)
				require.Equal(t, http.StatusOK, response.Code, response.Body.String())
				if method == http.MethodGet {
					var result struct {
						Actions []ente.CollectionAction `json:"actions"`
					}
					require.NoError(t, json.Unmarshal(response.Body.Bytes(), &result))
					require.Len(t, result.Actions, 1)
					require.Equal(t, ids[app], result.Actions[0].CollectionID)
				} else {
					require.JSONEq(t, `{"updated":1}`, response.Body.String())
				}
				var pending int
				require.NoError(t, db.QueryRow(`SELECT count(*) FROM collection_actions WHERE collection_id = $1 AND is_pending`, ids[otherApp]).Scan(&pending))
				require.Equal(t, 4, pending, "other app's pending actions changed")
			}
		})
	}

	t.Run("photos/join_existing_share", func(t *testing.T) {
		memberID := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 5, Email: "joiner@ente.com", CreationTime: 1})
		require.NoError(t, userAuthRepo.AddToken(memberID, ente.Photos, fmt.Sprintf("photos-%d", memberID), "127.0.0.1", "test"))
		_, err := db.Exec(`INSERT INTO remote_store(user_id, key_name, key_value) VALUES ($1, 'internalUser', 'true')`, memberID)
		require.NoError(t, err)
		createAlbum := func() int64 {
			t.Helper()
			album, err := collectionRepo.Create(ente.Collection{Owner: ente.CollectionUser{ID: ownerID}, App: string(ente.Photos),
				Type: "album", EncryptedKey: "key", KeyDecryptionNonce: "nonce", Name: "album", UpdationTime: 1})
			require.NoError(t, err)
			return album.ID
		}
		invite := func(status string, role ente.CollectionParticipantRole) int64 {
			t.Helper()
			id := createAlbum()
			_, err := db.Exec(`INSERT INTO collection_shares(collection_id, from_user_id, to_user_id, inviter_user_id,
				acceptance_status, encrypted_key, role_type, shared_at, updation_time)
				VALUES ($1, $2, $3, $4, $5, 'original-key', $6, 1, 1)`, id, ownerID, memberID, adminID, status, role)
			require.NoError(t, err)
			return id
		}
		join := func(id int64, enableCollect bool) {
			t.Helper()
			token := fmt.Sprintf("link-%d", id)
			require.NoError(t, linkRepo.Insert(t.Context(), id, token, 0, 1, enableCollect, false, nil))
			body := fmt.Sprintf(`{"collectionID":%d,"encryptedKey":"%s"}`, id, key)
			req := httptest.NewRequest(http.MethodPost, "/collections/join-link", strings.NewReader(body))
			req.Header.Set("Content-Type", "application/json")
			req.Header.Set("X-Auth-Token", fmt.Sprintf("photos-%d", memberID))
			req.Header.Set("X-Client-Package", "io.ente.photos")
			req.Header.Set("X-Auth-Access-Token", token)
			response := httptest.NewRecorder()
			router.ServeHTTP(response, req)
			require.Equal(t, http.StatusOK, response.Code, response.Body.String())
		}
		other := invite("PENDING", ente.ADMIN)
		before := snapshot(other)

		linked := createAlbum()
		join(linked, false)
		role, err := collectionRepo.GetCollectionShareeRole(linked, memberID)
		require.NoError(t, err)
		require.Equal(t, ente.VIEWER, *role)

		for _, status := range []string{"PENDING", "ACCEPTED"} {
			id := invite(status, ente.ADMIN)
			join(id, false)
			role, err := collectionRepo.GetCollectionShareeRole(id, memberID)
			require.NoError(t, err)
			require.Equal(t, ente.ADMIN, *role)
			var inviter, sharedAt int64
			require.NoError(t, db.QueryRow(`SELECT inviter_user_id, shared_at FROM collection_shares
				WHERE collection_id = $1 AND to_user_id = $2`, id, memberID).Scan(&inviter, &sharedAt))
			if status == "ACCEPTED" {
				require.Equal(t, adminID, inviter)
				require.Equal(t, int64(1), sharedAt)
			} else {
				require.Equal(t, memberID, inviter)
				require.Greater(t, sharedAt, int64(1))
			}

			viewer := invite(status, ente.VIEWER)
			join(viewer, true)
			role, err = collectionRepo.GetCollectionShareeRole(viewer, memberID)
			require.NoError(t, err)
			require.Equal(t, ente.COLLABORATOR, *role)
		}
		removed := invite("ACCEPTED", ente.ADMIN)
		require.NoError(t, collectionRepo.UnShare(removed, memberID))
		join(removed, false)
		role, err = collectionRepo.GetCollectionShareeRole(removed, memberID)
		require.NoError(t, err)
		require.Equal(t, ente.VIEWER, *role)
		require.Equal(t, before, snapshot(other))

		accepted, err := collectionRepo.Share(createAlbum(), ownerID, memberID, key, "", ente.VIEWER, 2, ownerID, true, false)
		require.NoError(t, err)
		require.False(t, accepted)
	})
}
