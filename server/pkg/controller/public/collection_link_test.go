package public

import (
	"bytes"
	"context"
	"crypto/md5"
	"encoding/base64"
	"io"
	"net/http"
	"net/http/httptest"
	"path"
	"strconv"
	"sync"
	"testing"
	"time"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/ente/cache"
	"github.com/ente/museum/internal/testutil"
	"github.com/ente/museum/pkg/controller"
	"github.com/ente/museum/pkg/controller/usercache"
	"github.com/ente/museum/pkg/repo"
	"github.com/ente/museum/pkg/repo/public"
	"github.com/ente/museum/pkg/repo/storagebonus"
	"github.com/ente/museum/pkg/utils/auth"
	"github.com/ente/museum/pkg/utils/config"
	"github.com/ente/museum/pkg/utils/s3config"
	"github.com/gin-gonic/gin"
	"github.com/sirupsen/logrus"
	"github.com/spf13/viper"
	"github.com/stretchr/testify/require"
)

func TestHandleAccountDeletionDeletesMemoryShares(t *testing.T) {
	testutil.WithServerRoot(t)
	db := testutil.RequireTestDB(t)
	testutil.ResetTables(t, db)
	t.Cleanup(func() { testutil.ResetTables(t, db) })
	ctx := context.Background()
	userID := testutil.InsertUser(t, db, testutil.UserFixture{Email: "owner@example.com", CreationTime: 1})
	otherUserID := testutil.InsertUser(t, db, testutil.UserFixture{Email: "other@example.com", CreationTime: 1})
	memoryShareRepo := repo.NewMemoryShareRepository(db)
	userShare, err := memoryShareRepo.Create(ctx, ente.MemoryShare{UserID: userID, Type: ente.MemoryShareTypeShare, EncryptedKey: "key", KeyDecryptionNonce: "nonce", AccessToken: "owner-token"})
	require.NoError(t, err)
	otherShare, err := memoryShareRepo.Create(ctx, ente.MemoryShare{UserID: otherUserID, Type: ente.MemoryShareTypeShare, EncryptedKey: "key", KeyDecryptionNonce: "nonce", AccessToken: "other-token"})
	require.NoError(t, err)
	c := &CollectionLinkController{
		CollectionLinkRepo: &public.CollectionLinkRepo{DB: db},
		FileLinkRepo:       &public.FileLinkRepository{DB: db},
		MemoryShareRepo:    memoryShareRepo,
	}

	require.NoError(t, c.HandleAccountDeletion(ctx, userID, logrus.NewEntry(logrus.New())))

	deletedShare, err := memoryShareRepo.GetByID(ctx, userShare.ID)
	require.NoError(t, err)
	require.True(t, deletedShare.IsDeleted)
	remainingShare, err := memoryShareRepo.GetByID(ctx, otherShare.ID)
	require.NoError(t, err)
	require.False(t, remainingShare.IsDeleted)
}

func TestUploadsNeedGuestIdentityWhenApprovalIsOn(t *testing.T) {
	testutil.WithServerRoot(t)
	db := testutil.RequireTestDB(t)
	testutil.ResetTables(t, db)
	t.Cleanup(func() { testutil.ResetTables(t, db) })
	ownerID := testutil.InsertUser(t, db, testutil.UserFixture{Email: "owner@example.com", CreationTime: 1})
	linkRepo := &public.CollectionLinkRepo{DB: db}
	collectionRepo := &repo.CollectionRepository{DB: db, CollectionLinkRepo: linkRepo, SecretEncryptionKey: testutil.SecretEncryptionKey()}
	collection, err := collectionRepo.Create(ente.Collection{Owner: ente.CollectionUser{ID: ownerID}, App: string(ente.Photos), Type: "album",
		Name: "album", EncryptedKey: "key", KeyDecryptionNonce: "nonce", UpdationTime: 1})
	require.NoError(t, err)
	require.NoError(t, linkRepo.Insert(context.Background(), collection.ID, "approval-token", 0, 0, true, false, nil))
	_, err = db.Exec(`UPDATE public_collection_tokens SET require_approval = TRUE WHERE collection_id = $1`, collection.ID)
	require.NoError(t, err)

	ctx, _ := gin.CreateTestContext(httptest.NewRecorder())
	ctx.Request = httptest.NewRequest("POST", "/public-collection/file", nil)
	ctx.Set(auth.PublicAccessKey, ente.PublicAccessContext{CollectionID: collection.ID})
	controller := &CollectionLinkController{CollectionRepo: collectionRepo}
	_, err = controller.CreateFile(ctx, ente.File{CollectionID: collection.ID}, ente.Photos)
	require.ErrorIs(t, err, ente.ErrAuthenticationRequired)
	_, err = controller.GetPublicCollection(ctx, true)
	require.ErrorIs(t, err, ente.ErrAuthenticationRequired)
	_, err = controller.GetPublicCollection(ctx, false)
	require.NoError(t, err)
	auth.SetPublicAnonUserID(ctx, "guest")
	_, err = controller.GetPublicCollection(ctx, true)
	require.NoError(t, err)
}

func TestCollectionLinkCreateFileConflictSkipsRollback(t *testing.T) {
	testutil.WithServerRoot(t)
	viper.Reset()
	require.NoError(t, config.ConfigureViper("local"))
	t.Cleanup(viper.Reset)

	var mutex sync.Mutex
	objects := make(map[string]int64)
	versionLists := make(map[string]int)
	storage := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.Method {
		case http.MethodPut:
			size, err := io.Copy(io.Discard, r.Body)
			if err != nil {
				w.WriteHeader(http.StatusBadRequest)
				return
			}
			mutex.Lock()
			objects[r.URL.Path] = size
			mutex.Unlock()
		case http.MethodHead:
			mutex.Lock()
			size, exists := objects[r.URL.Path]
			mutex.Unlock()
			if !exists {
				w.WriteHeader(http.StatusNotFound)
				return
			}
			w.Header().Set("Content-Length", strconv.FormatInt(size, 10))
		case http.MethodGet:
			mutex.Lock()
			versionLists[path.Join(r.URL.Path, r.URL.Query().Get("prefix"))]++
			mutex.Unlock()
			_, _ = w.Write([]byte(`<ListVersionsResult/>`))
		default:
			w.WriteHeader(http.StatusMethodNotAllowed)
		}
	}))
	t.Cleanup(storage.Close)

	for _, bucket := range []string{"b2-eu-cen", "wasabi-eu-central-2-v3"} {
		for key, value := range map[string]any{
			"key": "test-key", "secret": "test-secret", "endpoint": storage.URL,
			"region": "us-east-1", "bucket": bucket, "disable_ssl": true,
		} {
			viper.Set("s3."+bucket+"."+key, value)
		}
	}
	viper.Set("s3.use_path_style_urls", true)
	viper.Set("s3.hot_storage.primary", "b2-eu-cen")
	viper.Set("s3.hot_storage.secondary", "wasabi-eu-central-2-v3")

	db := testutil.RequireTestDB(t)
	testutil.ResetTables(t, db)
	t.Cleanup(func() { testutil.ResetTables(t, db) })

	ownerID := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 1, Email: "public-collect@example.com", CreationTime: 1})
	testutil.InsertUsage(t, db, ownerID, 1)
	testutil.InsertSubscription(t, db, testutil.SubscriptionFixture{UserID: ownerID, Storage: 1 << 30, ExpiryTime: time.Now().Add(time.Hour).UnixMicro()})

	var collectionID int64
	require.NoError(t, db.QueryRow(`
		INSERT INTO collections(owner_id, encrypted_key, key_decryption_nonce, name, type, attributes, updation_time, app)
		VALUES($1, 'encrypted-key', 'key-nonce', 'Public Album', 'album', '{}', 1, 'photos')
		RETURNING collection_id`, ownerID).Scan(&collectionID))

	s3Config := s3config.NewS3Config()
	objectRepo := &repo.ObjectRepository{DB: db}
	objectCleanupRepo := &repo.ObjectCleanupRepository{DB: db}
	objectCopiesRepo := &repo.ObjectCopiesRepository{DB: db}
	fileRepo := &repo.FileRepository{
		DB:                db,
		S3Config:          s3Config,
		QueueRepo:         &repo.QueueRepository{DB: db},
		ObjectRepo:        objectRepo,
		ObjectCleanupRepo: objectCleanupRepo,
		ObjectCopiesRepo:  objectCopiesRepo,
	}
	users := &repo.UserRepository{DB: db}
	collectionLinkRepo := public.NewCollectionLinkRepository(db, "")
	collectionRepo := &repo.CollectionRepository{DB: db, CollectionLinkRepo: collectionLinkRepo}
	fileCtrl := &controller.FileController{
		FileRepo:          fileRepo,
		ObjectRepo:        objectRepo,
		ObjectCleanupRepo: objectCleanupRepo,
		ObjectCleanupCtrl: controller.NewObjectCleanupController(objectCleanupRepo, objectRepo, s3Config),
		TrashRepository:   &repo.TrashRepository{DB: db},
		CollectionRepo:    collectionRepo,
		S3Config:          s3Config,
		UsageCtrl: &controller.UsageController{
			UploadURLRepo:     &repo.UploadURLRepository{DB: db},
			UserRepo:          users,
			UsageRepo:         &repo.UsageRepository{DB: db},
			UploadResultCache: make(map[int64]bool),
			UserCacheCtrl:     &usercache.Controller{UserCache: cache.NewUserCache(), StoreBonusRepo: &storagebonus.Repository{DB: db}},
			BillingCtrl:       &controller.BillingController{UserRepo: users, BillingRepo: &repo.BillingRepository{DB: db}},
		},
	}
	ctrl := &CollectionLinkController{
		FileController:     fileCtrl,
		CollectionLinkRepo: collectionLinkRepo,
		CollectionRepo:     collectionRepo,
	}

	require.NoError(t, collectionLinkRepo.Insert(t.Context(), collectionID, "COLLECT123", 0, 0, true, false, nil))

	stageAndPut := func(size int) string {
		body := bytes.Repeat([]byte("a"), size)
		sum := md5.Sum(body)
		encoded := base64.StdEncoding.EncodeToString(sum[:])
		upload, err := fileCtrl.GetUploadURLWithMetadata(t.Context(), ownerID, ente.UploadURLRequest{
			ContentLength: int64(size),
			ContentMD5:    encoded,
		}, ente.Photos, "test")
		require.NoError(t, err)
		req, err := http.NewRequestWithContext(t.Context(), http.MethodPut, upload.URL, bytes.NewReader(body))
		require.NoError(t, err)
		req.Header.Set("Content-MD5", encoded)
		resp, err := http.DefaultClient.Do(req)
		require.NoError(t, err)
		require.NoError(t, resp.Body.Close())
		require.Equal(t, http.StatusOK, resp.StatusCode)
		return upload.ObjectKey
	}

	fileKey := stageAndPut(100)
	thumbKey := stageAndPut(10)
	reqFile := ente.File{
		CollectionID:       collectionID,
		EncryptedKey:       "encrypted-key",
		KeyDecryptionNonce: "key-nonce",
		File: ente.FileAttributes{
			ObjectKey:        fileKey,
			DecryptionHeader: "file-header",
		},
		Thumbnail: ente.FileAttributes{
			ObjectKey:        thumbKey,
			DecryptionHeader: "thumb-header",
		},
		Metadata: ente.FileAttributes{
			EncryptedData:    "encrypted-meta",
			DecryptionHeader: "meta-header",
		},
	}

	newCtx := func() *gin.Context {
		c, _ := gin.CreateTestContext(httptest.NewRecorder())
		c.Request = httptest.NewRequest(http.MethodPost, "/public-collection/file", nil)
		c.Set(auth.PublicAccessKey, ente.PublicAccessContext{CollectionID: collectionID})
		return c
	}

	created, err := ctrl.CreateFile(newCtx(), reqFile, ente.Photos)
	require.NoError(t, err)
	retried, err := ctrl.CreateFile(newCtx(), reqFile, ente.Photos)
	require.NoError(t, err)
	require.Equal(t, created.ID, retried.ID)
	_, err = db.Exec(`UPDATE object_copies SET b2 = 1, wasabi = 1, scw = CASE WHEN want_scw THEN 1 END`)
	require.NoError(t, err)

	var before string
	require.NoError(t, db.QueryRow(`SELECT jsonb_agg(to_jsonb(object_copies) ORDER BY object_key)::text FROM object_copies`).Scan(&before))

	attackerReq := reqFile
	attackerReq.File.DecryptionHeader = "attacker-header"
	_, err = ctrl.CreateFile(newCtx(), attackerReq, ente.Photos)
	require.ErrorIs(t, err, ente.ErrFileUploadConflict)

	fileCtrl.WaitForRollbacks()
	mutex.Lock()
	require.Empty(t, versionLists)
	mutex.Unlock()
	var after string
	require.NoError(t, db.QueryRow(`SELECT jsonb_agg(to_jsonb(object_copies) ORDER BY object_key)::text FROM object_copies`).Scan(&after))
	require.Equal(t, before, after)

	var privateCollectionID int64
	require.NoError(t, db.QueryRow(`
		INSERT INTO collections(owner_id, encrypted_key, key_decryption_nonce, name, type, attributes, updation_time, app)
		VALUES($1, 'encrypted-key', 'key-nonce', 'Private Album', 'album', '{}', 1, 'photos')
		RETURNING collection_id`, ownerID).Scan(&privateCollectionID))

	privateFileKey := stageAndPut(100)
	privateThumbKey := stageAndPut(10)
	privateFile := ente.File{
		OwnerID:            ownerID,
		CollectionID:       privateCollectionID,
		EncryptedKey:       "encrypted-key",
		KeyDecryptionNonce: "key-nonce",
		UpdationTime:       1,
		File: ente.FileAttributes{
			ObjectKey:        privateFileKey,
			DecryptionHeader: "private-file-header",
		},
		Thumbnail: ente.FileAttributes{
			ObjectKey:        privateThumbKey,
			DecryptionHeader: "private-thumb-header",
		},
		Metadata: ente.FileAttributes{
			EncryptedData:    "private-encrypted-meta",
			DecryptionHeader: "private-meta-header",
		},
	}

	ownerCtx, _ := gin.CreateTestContext(httptest.NewRecorder())
	ownerCtx.Request = httptest.NewRequest(http.MethodPost, "/files", nil)
	ownerCtx.Request.Header.Set("X-Auth-User-ID", strconv.FormatInt(ownerID, 10))
	_, err = fileCtrl.Create(ownerCtx, ownerID, privateFile, "test", ente.Photos)
	require.NoError(t, err)
	_, err = db.Exec(`UPDATE object_copies SET b2 = 1, wasabi = 1, scw = CASE WHEN want_scw THEN 1 END`)
	require.NoError(t, err)

	var beforePrivate string
	require.NoError(t, db.QueryRow(`SELECT jsonb_agg(to_jsonb(object_copies) ORDER BY object_key)::text FROM object_copies`).Scan(&beforePrivate))

	for _, exactMatch := range []bool{true, false} {
		crossReq := privateFile
		crossReq.CollectionID = collectionID
		if !exactMatch {
			crossReq.File.DecryptionHeader = "attacker-header"
		}
		_, err = ctrl.CreateFile(newCtx(), crossReq, ente.Photos)
		var apiErr *ente.ApiError
		require.ErrorAs(t, err, &apiErr)
		require.Equal(t, ente.BadRequest, apiErr.Code)
		require.Equal(t, "staged upload not found", apiErr.Message)

		fileCtrl.WaitForRollbacks()
		mutex.Lock()
		require.Empty(t, versionLists)
		mutex.Unlock()
		var afterPrivate string
		require.NoError(t, db.QueryRow(`SELECT jsonb_agg(to_jsonb(object_copies) ORDER BY object_key)::text FROM object_copies`).Scan(&afterPrivate))
		require.Equal(t, beforePrivate, afterPrivate)
	}
}

func TestCollectionLinkModeratedCreateFileRetryAndIsolation(t *testing.T) {
	testutil.WithServerRoot(t)
	viper.Reset()
	require.NoError(t, config.ConfigureViper("local"))
	t.Cleanup(viper.Reset)

	var mutex sync.Mutex
	objects := make(map[string]int64)
	versionLists := make(map[string]int)
	storage := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.Method {
		case http.MethodPut:
			size, err := io.Copy(io.Discard, r.Body)
			if err != nil {
				w.WriteHeader(http.StatusBadRequest)
				return
			}
			mutex.Lock()
			objects[r.URL.Path] = size
			mutex.Unlock()
		case http.MethodHead:
			mutex.Lock()
			size, exists := objects[r.URL.Path]
			mutex.Unlock()
			if !exists {
				w.WriteHeader(http.StatusNotFound)
				return
			}
			w.Header().Set("Content-Length", strconv.FormatInt(size, 10))
		case http.MethodGet:
			mutex.Lock()
			versionLists[path.Join(r.URL.Path, r.URL.Query().Get("prefix"))]++
			mutex.Unlock()
			_, _ = w.Write([]byte(`<ListVersionsResult/>`))
		default:
			w.WriteHeader(http.StatusMethodNotAllowed)
		}
	}))
	t.Cleanup(storage.Close)

	for _, bucket := range []string{"b2-eu-cen", "wasabi-eu-central-2-v3"} {
		for key, value := range map[string]any{
			"key": "test-key", "secret": "test-secret", "endpoint": storage.URL,
			"region": "us-east-1", "bucket": bucket, "disable_ssl": true,
		} {
			viper.Set("s3."+bucket+"."+key, value)
		}
	}
	viper.Set("s3.use_path_style_urls", true)
	viper.Set("s3.hot_storage.primary", "b2-eu-cen")
	viper.Set("s3.hot_storage.secondary", "wasabi-eu-central-2-v3")

	db := testutil.RequireTestDB(t)
	testutil.ResetTables(t, db)
	t.Cleanup(func() { testutil.ResetTables(t, db) })

	ownerID := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 1, Email: "public-moderated-collect@example.com", CreationTime: 1})
	testutil.InsertUsage(t, db, ownerID, 1)
	testutil.InsertSubscription(t, db, testutil.SubscriptionFixture{UserID: ownerID, Storage: 1 << 30, ExpiryTime: time.Now().Add(time.Hour).UnixMicro()})

	var collectionID int64
	require.NoError(t, db.QueryRow(`
		INSERT INTO collections(owner_id, encrypted_key, key_decryption_nonce, name, type, attributes, updation_time, app)
		VALUES($1, 'encrypted-key', 'key-nonce', 'Moderated Public Album', 'album', '{}', 1, 'photos')
		RETURNING collection_id`, ownerID).Scan(&collectionID))

	s3Config := s3config.NewS3Config()
	objectRepo := &repo.ObjectRepository{DB: db}
	objectCleanupRepo := &repo.ObjectCleanupRepository{DB: db}
	objectCopiesRepo := &repo.ObjectCopiesRepository{DB: db}
	fileRepo := &repo.FileRepository{
		DB:                db,
		S3Config:          s3Config,
		QueueRepo:         &repo.QueueRepository{DB: db},
		ObjectRepo:        objectRepo,
		ObjectCleanupRepo: objectCleanupRepo,
		ObjectCopiesRepo:  objectCopiesRepo,
	}
	users := &repo.UserRepository{DB: db}
	collectionLinkRepo := public.NewCollectionLinkRepository(db, "")
	collectionRepo := &repo.CollectionRepository{DB: db, CollectionLinkRepo: collectionLinkRepo}
	fileCtrl := &controller.FileController{
		FileRepo:          fileRepo,
		ObjectRepo:        objectRepo,
		ObjectCleanupRepo: objectCleanupRepo,
		ObjectCleanupCtrl: controller.NewObjectCleanupController(objectCleanupRepo, objectRepo, s3Config),
		TrashRepository:   &repo.TrashRepository{DB: db},
		CollectionRepo:    collectionRepo,
		S3Config:          s3Config,
		UsageCtrl: &controller.UsageController{
			UploadURLRepo:     &repo.UploadURLRepository{DB: db},
			UserRepo:          users,
			UsageRepo:         &repo.UsageRepository{DB: db},
			UploadResultCache: make(map[int64]bool),
			UserCacheCtrl:     &usercache.Controller{UserCache: cache.NewUserCache(), StoreBonusRepo: &storagebonus.Repository{DB: db}},
			BillingCtrl:       &controller.BillingController{UserRepo: users, BillingRepo: &repo.BillingRepository{DB: db}},
		},
	}
	ctrl := &CollectionLinkController{
		FileController:     fileCtrl,
		CollectionLinkRepo: collectionLinkRepo,
		CollectionRepo:     collectionRepo,
	}

	require.NoError(t, collectionLinkRepo.Insert(t.Context(), collectionID, "MODERATE123", 0, 0, true, false, nil))
	_, err := db.Exec(`UPDATE public_collection_tokens SET require_approval = TRUE WHERE collection_id = $1`, collectionID)
	require.NoError(t, err)

	stageAndPut := func(size int) string {
		body := bytes.Repeat([]byte("a"), size)
		sum := md5.Sum(body)
		encoded := base64.StdEncoding.EncodeToString(sum[:])
		upload, err := fileCtrl.GetUploadURLWithMetadata(t.Context(), ownerID, ente.UploadURLRequest{
			ContentLength: int64(size),
			ContentMD5:    encoded,
		}, ente.Photos, "test")
		require.NoError(t, err)
		req, err := http.NewRequestWithContext(t.Context(), http.MethodPut, upload.URL, bytes.NewReader(body))
		require.NoError(t, err)
		req.Header.Set("Content-MD5", encoded)
		resp, err := http.DefaultClient.Do(req)
		require.NoError(t, err)
		require.NoError(t, resp.Body.Close())
		require.Equal(t, http.StatusOK, resp.StatusCode)
		return upload.ObjectKey
	}

	fileKey := stageAndPut(100)
	thumbKey := stageAndPut(10)
	reqFile := ente.File{
		CollectionID:       collectionID,
		EncryptedKey:       "encrypted-key",
		KeyDecryptionNonce: "key-nonce",
		File: ente.FileAttributes{
			ObjectKey:        fileKey,
			DecryptionHeader: "file-header",
		},
		Thumbnail: ente.FileAttributes{
			ObjectKey:        thumbKey,
			DecryptionHeader: "thumb-header",
		},
		Metadata: ente.FileAttributes{
			EncryptedData:    "encrypted-meta",
			DecryptionHeader: "meta-header",
		},
	}

	newCtx := func(guestID string, requireApproval bool) *gin.Context {
		c, _ := gin.CreateTestContext(httptest.NewRecorder())
		c.Request = httptest.NewRequest(http.MethodPost, "/public-collection/file", nil)
		c.Set(auth.PublicAccessKey, ente.PublicAccessContext{CollectionID: collectionID, RequireApproval: requireApproval})
		if guestID != "" {
			auth.SetPublicAnonUserID(c, guestID)
		}
		return c
	}

	created, err := ctrl.CreateFile(newCtx("guest-a", true), reqFile, ente.Photos)
	require.NoError(t, err)
	require.NotNil(t, created.ModerationStatus)
	require.Equal(t, ente.ModerationPending, *created.ModerationStatus)
	require.NotNil(t, created.AnonUserID)
	require.Equal(t, "guest-a", *created.AnonUserID)

	var persistedStatus, persistedAnonUser *string
	require.NoError(t, db.QueryRow(`SELECT moderation_status, anon_user_id FROM collection_files WHERE collection_id = $1 AND file_id = $2`,
		collectionID, created.ID).Scan(&persistedStatus, &persistedAnonUser))
	require.NotNil(t, persistedStatus)
	require.Equal(t, ente.ModerationPending, *persistedStatus)
	require.NotNil(t, persistedAnonUser)
	require.Equal(t, "guest-a", *persistedAnonUser)

	retried, err := ctrl.CreateFile(newCtx("guest-a", true), reqFile, ente.Photos)
	require.NoError(t, err)
	require.Equal(t, created.ID, retried.ID)
	require.NotNil(t, retried.ModerationStatus)
	require.Equal(t, ente.ModerationPending, *retried.ModerationStatus)
	require.NotNil(t, retried.AnonUserID)
	require.Equal(t, "guest-a", *retried.AnonUserID)

	_, err = db.Exec(`UPDATE object_copies SET b2 = 1, wasabi = 1, scw = CASE WHEN want_scw THEN 1 END`)
	require.NoError(t, err)
	var before string
	require.NoError(t, db.QueryRow(`SELECT jsonb_agg(to_jsonb(object_copies) ORDER BY object_key)::text FROM object_copies`).Scan(&before))

	attackerReq := reqFile
	attackerReq.File.DecryptionHeader = "attacker-header"
	_, err = ctrl.CreateFile(newCtx("guest-a", true), attackerReq, ente.Photos)
	require.ErrorIs(t, err, ente.ErrFileUploadConflict)

	for _, candidate := range []ente.File{reqFile, attackerReq} {
		_, err = ctrl.CreateFile(newCtx("guest-b", true), candidate, ente.Photos)
		var apiErr *ente.ApiError
		require.ErrorAs(t, err, &apiErr)
		require.Equal(t, ente.BadRequest, apiErr.Code)
		require.Equal(t, "staged upload not found", apiErr.Message)
	}

	_, err = db.Exec(`UPDATE public_collection_tokens SET require_approval = FALSE WHERE collection_id = $1`, collectionID)
	require.NoError(t, err)

	toggledOffRetry, err := ctrl.CreateFile(newCtx("guest-a", false), reqFile, ente.Photos)
	require.NoError(t, err)
	require.Equal(t, created.ID, toggledOffRetry.ID)
	require.NotNil(t, toggledOffRetry.ModerationStatus)
	require.Equal(t, ente.ModerationPending, *toggledOffRetry.ModerationStatus)
	require.NotNil(t, toggledOffRetry.AnonUserID)
	require.Equal(t, "guest-a", *toggledOffRetry.AnonUserID)

	for _, candidate := range []ente.File{reqFile, attackerReq} {
		_, err = ctrl.CreateFile(newCtx("", false), candidate, ente.Photos)
		var apiErr *ente.ApiError
		require.ErrorAs(t, err, &apiErr)
		require.Equal(t, ente.BadRequest, apiErr.Code)
		require.Equal(t, "staged upload not found", apiErr.Message)
	}

	_, err = db.Exec(`UPDATE public_collection_tokens SET require_approval = TRUE WHERE collection_id = $1`, collectionID)
	require.NoError(t, err)

	_, err = db.Exec(`UPDATE collection_files SET moderation_status = $1 WHERE collection_id = $2 AND file_id = $3`,
		ente.ModerationApproved, collectionID, created.ID)
	require.NoError(t, err)

	approvedRetry, err := ctrl.CreateFile(newCtx("guest-a", true), reqFile, ente.Photos)
	require.NoError(t, err)
	require.Equal(t, created.ID, approvedRetry.ID)
	require.Nil(t, approvedRetry.ModerationStatus)
	require.Nil(t, approvedRetry.AnonUserID)

	fileCtrl.WaitForRollbacks()
	mutex.Lock()
	require.Empty(t, versionLists)
	mutex.Unlock()
	var after string
	require.NoError(t, db.QueryRow(`SELECT jsonb_agg(to_jsonb(object_copies) ORDER BY object_key)::text FROM object_copies`).Scan(&after))
	require.Equal(t, before, after)
}
