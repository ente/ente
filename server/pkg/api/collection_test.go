package api

import (
	"encoding/base64"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/internal/testutil"
	"github.com/ente/museum/pkg/controller/collections"
	"github.com/ente/museum/pkg/repo"
	"github.com/gin-gonic/gin"
	"github.com/stretchr/testify/require"
)

func TestCollectionHandlersRejectInvalidKeys(t *testing.T) {
	gin.SetMode(gin.TestMode)
	router := gin.New()
	handler := &CollectionHandler{Controller: &collections.CollectionController{}}
	router.POST("/collections", handler.Create)
	router.POST("/collections/share", handler.Share)

	for _, test := range []struct {
		name string
		path string
		body any
	}{
		{"create invalid base64", "/collections", ente.Collection{
			EncryptedKey:       strings.Repeat("!", base64.StdEncoding.EncodedLen(48)),
			KeyDecryptionNonce: base64.StdEncoding.EncodeToString(make([]byte, 24)),
			Type:               "album",
			Attributes:         ente.CollectionAttributes{Version: 1},
		}},
		{"share incorrect length", "/collections/share", ente.AlterShareRequest{
			CollectionID: 1,
			Email:        "sharee@example.com",
			EncryptedKey: base64.StdEncoding.EncodeToString(make([]byte, 79)),
		}},
	} {
		t.Run(test.name, func(t *testing.T) {
			body, err := json.Marshal(test.body)
			require.NoError(t, err)
			request := httptest.NewRequest(http.MethodPost, test.path, strings.NewReader(string(body)))
			request.Header.Set("Content-Type", "application/json")
			request.Header.Set("X-Auth-User-ID", "1")
			recorder := httptest.NewRecorder()
			router.ServeHTTP(recorder, request)
			require.Equal(t, http.StatusBadRequest, recorder.Code, recorder.Body.String())
			var response ente.ApiError
			require.NoError(t, json.Unmarshal(recorder.Body.Bytes(), &response))
			require.Equal(t, ente.BadRequest, response.Code)
		})
	}
}

func TestBatchShareHandlerValidatesEachShare(t *testing.T) {
	gin.SetMode(gin.TestMode)
	router := gin.New()
	handler := &CollectionHandler{Controller: &collections.CollectionController{}}
	router.POST("/collections/share/batch", handler.BatchShare)

	tests := []struct {
		name string
		body string
	}{
		{"missing collectionID", `{"shares":[{"email":"sharee@example.com","encryptedKey":"a"}]}`},
		{"missing email", `{"shares":[{"collectionID":1,"encryptedKey":"a"}]}`},
		{"one bad item among good ones", `{"shares":[{"collectionID":1,"email":"a@example.com"},{"collectionID":1}]}`},
		{"empty shares list", `{"shares":[]}`},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			recorder := httptest.NewRecorder()
			req := httptest.NewRequest(http.MethodPost, "/collections/share/batch", strings.NewReader(tt.body))
			req.Header.Set("Content-Type", "application/json")
			req.Header.Set("X-Auth-User-ID", "1")
			router.ServeHTTP(recorder, req)
			if recorder.Code != http.StatusBadRequest {
				t.Fatalf("status = %d, want %d; body=%s", recorder.Code, http.StatusBadRequest, recorder.Body.String())
			}
		})
	}
}

func TestDeletedSharedCollectionResponseShape(t *testing.T) {
	collection := ente.Collection{
		ID:                  7,
		Owner:               ente.CollectionUser{ID: 8, Email: "owner@example.com", Name: "Owner", Role: ente.OWNER},
		EncryptedKey:        "share-key",
		KeyDecryptionNonce:  "key-nonce",
		Name:                "secret name",
		EncryptedName:       "encrypted-name",
		NameDecryptionNonce: "name-nonce",
		Type:                "album",
		Attributes:          ente.CollectionAttributes{EncryptedPath: "path", Version: 1},
		Sharees:             []ente.CollectionUser{{ID: 9, Email: "sharee@example.com"}},
		PublicURLs:          []ente.PublicURL{{URL: "https://example.com/secret"}},
		UpdationTime:        10,
		SharedAt:            func() *int64 { value := int64(9); return &value }(),
		IsDeleted:           true,
		MagicMetadata:       &ente.MagicMetadata{Data: "private"},
		PublicMagicMetadata: &ente.MagicMetadata{Data: "public"},
		SharedMagicMetadata: &ente.MagicMetadata{Data: "shared"},
		App:                 string(ente.Photos),
	}

	responses := sharedCollectionResponses([]ente.Collection{collection})
	encoded, err := json.Marshal(responses[0])
	if err != nil {
		t.Fatal(err)
	}
	want := `{"id":7,"owner":{"id":8,"email":""},"encryptedKey":"share-key","type":"album","attributes":{},"updationTime":10,"isDeleted":true}`
	if string(encoded) != want {
		t.Fatalf("deleted shared collection response = %s, want %s", encoded, want)
	}
}

func TestGetV2PendingShareResponse(t *testing.T) {
	testutil.WithServerRoot(t)
	db := testutil.RequireTestDB(t)
	testutil.ResetTables(t, db)
	t.Cleanup(func() { testutil.ResetTables(t, db) })
	owner := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 1, Email: "owner@example.com", CreationTime: 1})
	recipient := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 2, Email: "recipient@example.com", CreationTime: 1})
	admin := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 3, Email: "admin@example.com", CreationTime: 1})
	collectionRepo := &repo.CollectionRepository{DB: db, SecretEncryptionKey: testutil.SecretEncryptionKey()}
	album, err := collectionRepo.Create(ente.Collection{
		Owner: ente.CollectionUser{ID: owner}, App: string(ente.Photos), Type: "favorites",
		EncryptedKey: "owner-key", KeyDecryptionNonce: "nonce", Name: "Favorites", UpdationTime: 1,
	})
	require.NoError(t, err)

	h := &CollectionHandler{Controller: &collections.CollectionController{CollectionRepo: collectionRepo}}
	router := gin.New()
	router.GET("/collections", h.Get)
	router.GET("/collections/v2", h.GetV2)
	router.GET("/collections/v3", h.GetWithLimit)
	get := func(path string, app ente.App) string {
		t.Helper()
		req := httptest.NewRequest(http.MethodGet, path, nil)
		req.Header.Set("X-Auth-User-ID", "2")
		req.Header.Set("X-Client-Package", "io.ente."+string(app))
		recorder := httptest.NewRecorder()
		router.ServeHTTP(recorder, req)
		require.Equal(t, http.StatusOK, recorder.Code, recorder.Body.String())
		return recorder.Body.String()
	}
	const syncPath = "/collections/v2?sinceTime=10"
	const withPending = syncPath + "&includePendingShares=true"
	require.JSONEq(t, `{"collections":[],"pendingShares":[]}`, get(withPending, ente.Photos))

	_, err = db.Exec(`INSERT INTO collection_shares(collection_id, from_user_id, to_user_id, inviter_user_id,
		acceptance_status, encrypted_key, role_type, shared_at, updation_time)
		VALUES ($1, $2, $3, $4, 'PENDING', 'share-key', 'VIEWER', 2, 3)`, album.ID, owner, recipient, admin)
	require.NoError(t, err)

	removal := fmt.Sprintf(`{"id":%d,"owner":{"id":1,"email":""},"encryptedKey":"","type":"favorites","attributes":{},"updationTime":3,"isDeleted":true}`, album.ID)
	legacy := `{"collections":[` + removal + `]}`
	require.JSONEq(t, legacy, get("/collections", ente.Photos))
	require.JSONEq(t, legacy, get("/collections/v2", ente.Photos))
	require.JSONEq(t, legacy, get("/collections/v2?includePendingShares=false", ente.Photos))
	require.JSONEq(t, `{"owned":[],"shared":[`+removal+`]}`, get("/collections/v3?includePendingShares=true", ente.Photos))

	require.JSONEq(t, `{"collections":[],"pendingShares":[]}`, get(withPending, ente.Photos))
	_, err = db.Exec(`INSERT INTO remote_store(user_id, key_name, key_value) VALUES ($1, 'internalUser', 'true')`, recipient)
	require.NoError(t, err)

	const ordinary = `{"collections":[]}`
	require.JSONEq(t, ordinary, get(syncPath, ente.Photos))
	require.JSONEq(t, ordinary, get(syncPath+"&includePendingShares=false", ente.Photos))
	require.JSONEq(t, ordinary, get("/collections?sinceTime=10&includePendingShares=true", ente.Photos))
	require.JSONEq(t, ordinary, get(withPending, ente.Locker))

	pqAlbum, err := collectionRepo.Create(ente.Collection{
		Owner: ente.CollectionUser{ID: owner}, App: string(ente.Photos), Type: "album",
		EncryptedKey: "owner-key", KeyDecryptionNonce: "nonce", Name: "PQ album", UpdationTime: 1,
	})
	require.NoError(t, err)
	_, err = collectionRepo.Share(pqAlbum.ID, owner, recipient, "", "pq-key", ente.VIEWER, 4, owner, true, false)
	require.NoError(t, err)
	require.JSONEq(t, fmt.Sprintf(`{"collections":[],"pendingShares":[{
		"id":%d,"type":"favorites","attributes":{},"name":"Favorites","encryptedKey":"share-key",
		"owner":{"id":1,"email":"owner@example.com"},"invitedBy":{"id":3,"email":"admin@example.com"},
		"role":"VIEWER","sharedAt":2,"updationTime":3
	}]}`, album.ID), get(withPending, ente.Photos))

	_, err = db.Exec(`UPDATE collection_shares SET is_deleted = TRUE WHERE collection_id = $1`, album.ID)
	require.NoError(t, err)
	require.JSONEq(t, `{"collections":[],"pendingShares":[]}`, get(withPending, ente.Photos))
	var response struct{ PendingShares []ente.PendingCollectionShare }
	require.NoError(t, json.Unmarshal([]byte(get(withPending+"&pq=true", ente.Photos)), &response))
	require.Len(t, response.PendingShares, 1)
	require.Equal(t, pqAlbum.ID, response.PendingShares[0].ID)
	require.Equal(t, "pq-key", response.PendingShares[0].PQEncryptedKey)
}
