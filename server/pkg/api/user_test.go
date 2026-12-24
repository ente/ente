package api

import (
	"database/sql"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/ente/cache"
	"github.com/ente/museum/internal/testutil"
	museumcontroller "github.com/ente/museum/pkg/controller"
	"github.com/ente/museum/pkg/controller/family"
	usercontroller "github.com/ente/museum/pkg/controller/user"
	"github.com/ente/museum/pkg/controller/usercache"
	"github.com/ente/museum/pkg/repo"
	"github.com/ente/museum/pkg/repo/passkey"
	"github.com/ente/museum/pkg/repo/storagebonus"
	"github.com/gin-gonic/gin"
	"github.com/stretchr/testify/require"
)

func setupDetailsRouter(t *testing.T) (*gin.Engine, *sql.DB) {
	t.Helper()
	handler, db := setupUserHandlerTest(t)
	controller := handler.UserController
	controller.UserAuthRepo = &repo.UserAuthRepository{DB: db}
	controller.PasskeyRepo = &passkey.Repository{DB: db}
	controller.UsageRepo = &repo.UsageRepository{DB: db}
	controller.BillingController = &museumcontroller.BillingController{BillingRepo: &repo.BillingRepository{DB: db}}
	controller.UserCacheController = &usercache.Controller{
		StoreBonusRepo: &storagebonus.Repository{DB: db},
		UserCache:      cache.NewUserCache(),
		UsageRepo:      controller.UsageRepo,
	}
	controller.FamilyController = &family.Controller{
		UserRepo:      controller.UserRepo,
		FamilyRepo:    &repo.FamilyRepository{DB: db},
		UserCacheCtrl: controller.UserCacheController,
	}
	router := gin.New()
	router.GET("/users/details/v2", handler.GetDetailsV2)
	return router, db
}

func fetchUserDetails(t *testing.T, router http.Handler, userID int64, app ente.App, query string) map[string]json.RawMessage {
	t.Helper()
	request := httptest.NewRequest(http.MethodGet, "/users/details/v2"+query, nil)
	request.Header.Set("X-Auth-User-ID", strconv.FormatInt(userID, 10))
	request.Header.Set("X-Client-Package", "io.ente."+string(app))
	response := httptest.NewRecorder()
	router.ServeHTTP(response, request)
	require.Equal(t, http.StatusOK, response.Code, response.Body.String())
	var fields map[string]json.RawMessage
	require.NoError(t, json.Unmarshal(response.Body.Bytes(), &fields))
	return fields
}

func TestGetDetailsV2FileCount(t *testing.T) {
	router, db := setupDetailsRouter(t)
	insertFreeFamilyTestUser(t, db, 1, "user@ente.com")
	testutil.InsertUsageWithFileCounts(t, db, 1, 123, 9, 0)

	photos := fetchUserDetails(t, router, 1, ente.Photos, "?memoryCount=false")
	require.Equal(t, "123", string(photos["usage"]))
	require.Equal(t, "9", string(photos["fileCount"]))
	locker := fetchUserDetails(t, router, 1, ente.Locker, "")
	require.Equal(t, "0", string(locker["fileCount"]))
	auth := fetchUserDetails(t, router, 1, ente.Auth, "")
	require.Equal(t, "123", string(auth["usage"]))
	require.NotContains(t, auth, "fileCount")
}

func TestGetDetailsV2ReferralStorageCap(t *testing.T) {
	router, db := setupDetailsRouter(t)
	familyRepo := &repo.FamilyRepository{DB: db}
	check := func(userID, capBytes, bonusBytes int64) {
		t.Helper()
		fields := fetchUserDetails(t, router, userID, ente.Photos, "")
		require.Equal(t, strconv.FormatInt(capBytes, 10), string(fields["referralStorageCap"]))
		require.Equal(t, strconv.FormatInt(bonusBytes, 10), string(fields["storageBonus"]))
	}

	const adminID, memberID, addon = 1, 2, 5 << 30
	insertFreeFamilyTestUser(t, db, adminID, "admin@ente.com")
	insertFreeFamilyTestUser(t, db, memberID, "member@ente.com")
	testutil.InsertUsageWithFileCounts(t, db, memberID, 0, 0, 0)
	_, err := db.Exec(`INSERT INTO storage_bonus (bonus_id, type, user_id, storage) VALUES
		('addon', 'ADD_ON_SUPPORT', $1, $2), ('referral', 'REFERRAL', $1, $3)`,
		adminID, addon, 2*(ente.FreePlanStorage+addon))
	require.NoError(t, err)
	check(memberID, ente.FreePlanStorage, 0)
	_, err = db.Exec(`UPDATE subscriptions SET expiry_time = 0, payment_provider = $2 WHERE user_id = $1`, memberID, ente.AppStore)
	require.NoError(t, err)
	check(memberID, 0, 0)

	require.NoError(t, familyRepo.CreateFamily(t.Context(), adminID))
	_, err = familyRepo.AddMemberInvite(t.Context(), adminID, memberID, "invite", nil)
	require.NoError(t, err)
	require.NoError(t, familyRepo.AcceptInvite(t.Context(), adminID, memberID, "invite"))
	check(memberID, ente.FreePlanStorage+addon, ente.FreePlanStorage+2*addon)
	_, err = db.Exec(`UPDATE subscriptions SET expiry_time = $2 WHERE user_id = $1`, adminID, time.Now().AddDate(0, 0, -7).UnixMicro())
	require.NoError(t, err)
	check(memberID, ente.FreePlanStorage+addon, ente.FreePlanStorage+2*addon)
	_, err = db.Exec(`UPDATE subscriptions SET expiry_time = 0 WHERE user_id = $1`, adminID)
	require.NoError(t, err)
	check(memberID, addon, 2*addon)
	_, err = db.Exec(`UPDATE subscriptions SET expiry_time = $2 WHERE user_id = $1`, memberID, time.Now().AddDate(0, 0, 1).UnixMicro())
	require.NoError(t, err)
	check(memberID, addon, 2*addon)
}

func TestUserKeyHandlersRejectInvalidAttributes(t *testing.T) {
	gin.SetMode(gin.TestMode)
	handler := &UserHandler{UserController: &usercontroller.UserController{}}
	for _, test := range []struct {
		name   string
		body   string
		handle gin.HandlerFunc
	}{
		{"recovery key", `{}`, handler.SetRecoveryKey},
		{"password keys", `{
			"setupID":"00000000-0000-0000-0000-000000000001",
			"srpM1":"proof",
			"updatedKeyAttr":{
				"kekSalt":"AAAAAAAAAAAAAAAAAAAAAA==",
				"encryptedKey":"invalid",
				"keyDecryptionNonce":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA",
				"memLimit":134217728,"opsLimit":32
			}
		}`, handler.UpdateSrpAndKeyAttributes},
	} {
		t.Run(test.name, func(t *testing.T) {
			recorder := httptest.NewRecorder()
			ctx, _ := gin.CreateTestContext(recorder)
			ctx.Request = httptest.NewRequest(http.MethodPut, "/", strings.NewReader(test.body))
			ctx.Request.Header.Set("Content-Type", "application/json")
			test.handle(ctx)
			require.Equal(t, http.StatusBadRequest, recorder.Code)
			var response ente.ApiError
			require.NoError(t, json.Unmarshal(recorder.Body.Bytes(), &response))
			require.Equal(t, ente.BadRequest, response.Code)
			require.Equal(t, "invalid length", response.Message)
		})
	}
}

func TestGetPublicKeyHandlerUsesEmailLookup(t *testing.T) {
	handler, db := setupUserHandlerTest(t)
	requesterUserID := testutil.InsertUser(t, db, testutil.UserFixture{
		UserID:       102,
		Email:        "public-key-requester@ente.com",
		CreationTime: 1,
	})

	targetUserID := testutil.InsertUser(t, db, testutil.UserFixture{
		UserID:       103,
		Email:        "public-key-target@ente.com",
		CreationTime: 1,
	})
	keyAttributes := setPublicKeyTestAttributes(t, handler, targetUserID)

	router := gin.New()
	router.GET("/users/public-key", handler.GetPublicKey)

	recorder := httptest.NewRecorder()
	req := httptest.NewRequest(
		http.MethodGet,
		"/users/public-key?email=public-key-target%40ente.com",
		nil,
	)
	req.Header.Set("X-Auth-User-ID", strconv.FormatInt(requesterUserID, 10))
	router.ServeHTTP(recorder, req)

	if recorder.Code != http.StatusOK {
		t.Fatalf("unexpected status code: got %d want %d; body=%s", recorder.Code, http.StatusOK, recorder.Body.String())
	}
	var response struct {
		PublicKey string `json:"publicKey"`
	}
	if err := json.Unmarshal(recorder.Body.Bytes(), &response); err != nil {
		t.Fatalf("failed to decode response body: %v", err)
	}
	if response.PublicKey != keyAttributes.PublicKey {
		t.Fatalf("unexpected public key: got %q want %q", response.PublicKey, keyAttributes.PublicKey)
	}
}

func TestGetPublicKeysHandler(t *testing.T) {
	handler, db := setupUserHandlerTest(t)
	requesterUserID := testutil.InsertUser(t, db, testutil.UserFixture{
		UserID:       101,
		Email:        "requester@ente.com",
		CreationTime: 1,
	})
	targetUserID := testutil.InsertUser(t, db, testutil.UserFixture{
		UserID:       102,
		Email:        "target@ente.com",
		CreationTime: 1,
	})
	keyAttributes := setPublicKeyTestAttributes(t, handler, targetUserID)
	router := gin.New()
	router.POST("/users/public-keys", handler.GetPublicKeys)
	request := func(t *testing.T, emails []string) *httptest.ResponseRecorder {
		t.Helper()
		body, err := json.Marshal(map[string][]string{"emails": emails})
		if err != nil {
			t.Fatal(err)
		}
		recorder := httptest.NewRecorder()
		req := httptest.NewRequest(
			http.MethodPost,
			"/users/public-keys",
			strings.NewReader(string(body)),
		)
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set("X-Auth-User-ID", strconv.FormatInt(requesterUserID, 10))
		router.ServeHTTP(recorder, req)
		return recorder
	}

	t.Run("returns keys", func(t *testing.T) {
		recorder := request(t, []string{" TARGET@ente.com "})
		if recorder.Code != http.StatusOK {
			t.Fatalf("status = %d, want %d", recorder.Code, http.StatusOK)
		}
		var response struct {
			PublicKeys []string `json:"publicKeys"`
		}
		if err := json.Unmarshal(recorder.Body.Bytes(), &response); err != nil {
			t.Fatal(err)
		}
		if len(response.PublicKeys) != 1 || response.PublicKeys[0] != keyAttributes.PublicKey {
			t.Fatalf("public keys = %+v", response.PublicKeys)
		}
	})

	t.Run("returns not found for a missing user", func(t *testing.T) {
		recorder := request(t, []string{"missing@ente.com"})
		if recorder.Code != http.StatusNotFound {
			t.Fatalf("status = %d, want %d", recorder.Code, http.StatusNotFound)
		}
	})

	t.Run("rejects normalized duplicates", func(t *testing.T) {
		recorder := request(t, []string{"target@ente.com", " TARGET@ENTE.COM "})
		if recorder.Code != http.StatusBadRequest {
			t.Fatalf("status = %d, want %d", recorder.Code, http.StatusBadRequest)
		}
	})

	t.Run("rejects oversized batches", func(t *testing.T) {
		emails := make([]string, ente.MaxPublicKeyBatchSize+1)
		for index := range emails {
			emails[index] = "target" + strconv.Itoa(index) + "@ente.com"
		}
		recorder := request(t, emails)
		if recorder.Code != http.StatusRequestEntityTooLarge {
			t.Fatalf("status = %d, want %d", recorder.Code, http.StatusRequestEntityTooLarge)
		}
	})
}

func setPublicKeyTestAttributes(t *testing.T, handler *UserHandler, userID int64) ente.KeyAttributes {
	t.Helper()
	keyAttributes := ente.KeyAttributes{
		KEKSalt:                  "kek-salt",
		EncryptedKey:             "encrypted-key",
		KeyDecryptionNonce:       "key-decryption-nonce",
		PublicKey:                "target-public-key",
		EncryptedSecretKey:       "encrypted-secret-key",
		SecretKeyDecryptionNonce: "secret-key-decryption-nonce",
		MemLimit:                 128 * 1024 * 1024,
		OpsLimit:                 32,
	}
	if err := handler.UserController.UserRepo.SetKeyAttributes(userID, keyAttributes); err != nil {
		t.Fatalf("failed to set key attributes: %v", err)
	}
	return keyAttributes
}

func setupUserHandlerTest(t *testing.T) (*UserHandler, *sql.DB) {
	t.Helper()

	testutil.WithServerRoot(t)

	db := testutil.RequireTestDB(t)
	testutil.ResetTables(t, db)
	t.Cleanup(func() {
		testutil.ResetTables(t, db)
	})

	userRepo := &repo.UserRepository{
		DB:                  db,
		SecretEncryptionKey: testutil.SecretEncryptionKey(),
		HashingKey:          testutil.HashingKey(),
	}

	return &UserHandler{
		UserController: &usercontroller.UserController{
			UserRepo:   userRepo,
			UserLookup: museumcontroller.NewUserLookupController(userRepo, nil),
		},
	}, db
}
