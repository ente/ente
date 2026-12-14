package controller

import (
	"context"
	"net/http"
	"net/http/httptest"
	"net/url"
	"sync/atomic"
	"testing"
	"time"

	"github.com/aws/aws-sdk-go/aws/awserr"
	"github.com/aws/aws-sdk-go/aws/request"
	"github.com/ente/museum/ente"
	"github.com/ente/museum/internal/testutil"
	"github.com/ente/museum/pkg/repo"
	"github.com/ente/museum/pkg/utils/s3config"
	"github.com/spf13/viper"
	"github.com/stretchr/testify/require"
)

func TestMultipartUploadDuringHotStorageFailover(t *testing.T) {
	for _, primary := range []string{fileBucketB2, fileBucketWasabi} {
		for _, legacy := range []bool{false, true} {
			name := primary + "/metadata"
			if legacy {
				name = primary + "/legacy"
			}
			t.Run(name, func(t *testing.T) {
				var currentConfig atomic.Pointer[s3config.S3Config]
				storage := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
					if r.Method != http.MethodPost || !r.URL.Query().Has("uploads") {
						t.Errorf("unexpected storage request: %s %s", r.Method, r.URL)
						w.WriteHeader(http.StatusBadRequest)
						return
					}
					if !currentConfig.Load().FailoverHotStorage() {
						t.Error("expected failover during multipart initiation")
					}
					_, _ = w.Write([]byte(`<InitiateMultipartUploadResult><UploadId>upload-id</UploadId></InitiateMultipartUploadResult>`))
				}))
				t.Cleanup(storage.Close)
				cleanup, _, db := setupObjectCleanupRaceTest(t, storage.URL)
				secondary := fileBucketWasabi
				if primary == secondary {
					secondary = fileBucketB2
				}
				viper.Set("s3.hot_storage.primary", primary)
				viper.Set("s3.hot_storage.secondary", secondary)
				viper.Set("s3.hot_storage.auto_failover", true)
				for _, dc := range []string{primary, secondary} {
					for field, value := range map[string]string{
						"key": "test-key", "secret": "test-secret", "endpoint": storage.URL,
						"region": "us-east-1", "bucket": dc,
					} {
						viper.Set("s3."+dc+"."+field, value)
					}
				}
				config := s3config.NewS3Config()
				currentConfig.Store(config)
				cleanup.S3Config = config
				userID := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 1, Email: "upload-failover@ente.com", CreationTime: 1})
				testutil.InsertSubscription(t, db, testutil.SubscriptionFixture{
					UserID: userID, Storage: 1 << 30, ExpiryTime: time.Now().Add(time.Hour).UnixMicro(),
				})
				users := &repo.UserRepository{DB: db}
				controller := &FileController{
					S3Config: config, ObjectCleanupCtrl: cleanup,
					UsageCtrl: &UsageController{
						UserRepo: users, UsageRepo: &repo.UsageRepository{DB: db},
						UploadURLRepo: &repo.UploadURLRepository{DB: db},
						BillingCtrl:   &BillingController{UserRepo: users, BillingRepo: &repo.BillingRepository{DB: db}},
					},
				}
				var upload ente.MultipartUploadURLs
				var err error
				if legacy {
					upload, err = controller.GetMultipartUploadURLs(t.Context(), userID, 2, ente.Locker, "test")
				} else {
					upload, err = controller.GetMultipartUploadURLWithMetadata(t.Context(), userID, ente.MultipartUploadURLRequest{
						ContentLength: ente.MinMultipartUploadSize, PartLength: 8 << 20,
					}, ente.Locker, "test")
				}
				require.NoError(t, err)
				require.Equal(t, secondary, config.GetHotDataCenter())
				require.Len(t, upload.PartURLs, 2)
				for _, signedURL := range append(upload.PartURLs, upload.CompleteURL) {
					parsed, err := url.Parse(signedURL)
					require.NoError(t, err)
					require.Equal(t, "/"+primary+"/"+upload.ObjectKey, parsed.Path)
					require.Equal(t, "upload-id", parsed.Query().Get("uploadId"))
				}
				bucket, err := cleanup.Repo.GetFileUploadBucket(t.Context(), upload.ObjectKey, userID, ente.Locker)
				require.NoError(t, err)
				require.Equal(t, primary, bucket)

				next, err := controller.GetUploadURLWithMetadata(t.Context(), userID, ente.UploadURLRequest{
					ContentLength: 5, ContentMD5: "XUFAKrxLKna5cZ2REBfFkg==",
				}, ente.Locker, "test")
				require.NoError(t, err)
				parsed, err := url.Parse(next.URL)
				require.NoError(t, err)
				require.Equal(t, "/"+secondary+"/"+next.ObjectKey, parsed.Path)
				bucket, err = cleanup.Repo.GetFileUploadBucket(t.Context(), next.ObjectKey, userID, ente.Locker)
				require.NoError(t, err)
				require.Equal(t, secondary, bucket)
			})
		}
	}
}

func TestUploadFailoverRegistrationProgress(t *testing.T) {
	for _, primary := range []string{fileBucketB2, fileBucketWasabi} {
		for _, bucket := range []string{fileBucketB2, fileBucketWasabi} {
			for _, operation := range []string{"create", "replace", "replace thumbnail", "thumbnail endpoint"} {
				t.Run(primary+"/"+bucket+"/"+operation, func(t *testing.T) {
					test := newFileBucketTest(t)
					initialBucket := primary
					if operation == "create" {
						initialBucket = bucket
					}
					file := test.newFile(t, initialBucket, initialBucket)
					if operation != "create" {
						var err error
						file, err = test.controller.Create(fileBucketContext(http.MethodPost), file.OwnerID, file, "test", ente.Photos)
						require.NoError(t, err)
						if operation == "replace" {
							file.File.ObjectKey = test.upload(t, bucket, 100)
						}
						file.Thumbnail.ObjectKey = test.upload(t, bucket, 10)
					}
					test.switchBucket(primary)
					config := test.controller.S3Config
					start := time.Now()
					for i := range 50 {
						config.RecordUploadActivity(start.Add(time.Duration(i)*2*time.Second), int64(i+1))
					}
					var err error
					switch operation {
					case "create":
						_, err = test.controller.Create(fileBucketContext(http.MethodPost), file.OwnerID, file, "test", ente.Photos)
					case "thumbnail endpoint":
						err = test.controller.UpdateThumbnail(fileBucketContext(http.MethodPut), file.ID, file.Thumbnail, ente.Photos)
					default:
						_, err = test.controller.Update(t.Context(), file.OwnerID, file, ente.Photos)
					}
					require.NoError(t, err)
					config.RecordUploadActivity(start.Add(2*time.Minute), 51)
					require.Equal(t, bucket != primary, config.HasHotStorageFailedOver())
				})
			}
		}
	}
}

func TestFailedRegistrationDoesNotReportProgress(t *testing.T) {
	t.Run("partial HEAD failure", func(t *testing.T) {
		test := newFileBucketTest(t)
		file := test.newFile(t, fileBucketB2, fileBucketB2)
		storage := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if r.Method == http.MethodHead && r.URL.Path == "/"+fileBucketB2+"/"+file.Thumbnail.ObjectKey {
				w.Header().Set("Content-Length", "10")
				return
			}
			w.WriteHeader(http.StatusNotFound)
		}))
		t.Cleanup(storage.Close)
		viper.Set("s3."+fileBucketB2+".endpoint", storage.URL)
		test.switchBucket(fileBucketB2)
		config := test.controller.S3Config
		primeUploadStall(config)
		_, err := test.controller.Create(fileBucketContext(http.MethodPost), file.OwnerID, file, "test", ente.Photos)
		require.ErrorIs(t, err, ente.ErrObjSizeFetchFailed)
		config.RecordUploadActivity(time.Now(), 1)
		require.True(t, config.HasHotStorageFailedOver())
	})

	t.Run("size mismatch", func(t *testing.T) {
		test := newFileBucketTest(t)
		file := test.newFile(t, fileBucketB2, fileBucketB2)
		file.File.Size = 999
		config := test.controller.S3Config
		config.RecordUploadProgress(fileBucketB2)
		primeUploadStall(config)
		_, err := test.controller.Create(fileBucketContext(http.MethodPost), file.OwnerID, file, "test", ente.Photos)
		require.ErrorIs(t, err, ente.ErrBadRequest)
		config.RecordUploadActivity(time.Now(), 1)
		require.True(t, config.HasHotStorageFailedOver())
	})
}

func TestMultipartUploadFailureClassification(t *testing.T) {
	test := newFileBucketTest(t)
	var cancelDuringInitiation atomic.Bool
	initiationStarted := make(chan struct{})
	storage := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost || !r.URL.Query().Has("uploads") {
			t.Errorf("unexpected storage request: %s %s", r.Method, r.URL)
		}
		if cancelDuringInitiation.Swap(false) {
			close(initiationStarted)
			<-r.Context().Done()
			return
		}
		w.WriteHeader(http.StatusServiceUnavailable)
		_, _ = w.Write([]byte(`<Error><Code>ServiceUnavailable</Code><Message>storage unavailable</Message></Error>`))
	}))
	t.Cleanup(storage.Close)
	viper.Set("s3."+fileBucketB2+".endpoint", storage.URL)
	test.switchBucket(fileBucketB2)
	req := ente.MultipartUploadURLRequest{ContentLength: ente.MinMultipartUploadSize, PartLength: ente.MinMultipartUploadSize}
	for _, tc := range []struct {
		name      string
		invalid   bool
		cancelled bool
	}{
		{name: "provider failure"},
		{name: "validation", invalid: true},
		{name: "cancelled", cancelled: true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			ctx := t.Context()
			if tc.cancelled {
				var cancel context.CancelFunc
				ctx, cancel = context.WithCancel(ctx)
				defer cancel()
				cancelDuringInitiation.Store(true)
				go func() {
					select {
					case <-initiationStarted:
						cancel()
					case <-ctx.Done():
					}
				}()
			}
			input := req
			if tc.invalid {
				input.ContentLength = 0
			}
			test.switchBucket(fileBucketB2)
			config := test.controller.S3Config
			primeUploadStall(config)
			_, err := test.controller.GetMultipartUploadURLWithMetadata(ctx, 1, input, ente.Photos, "test")
			require.Error(t, err)
			require.Equal(t, !tc.invalid && !tc.cancelled, config.HasHotStorageFailedOver())
			if tc.invalid {
				require.ErrorIs(t, err, ente.ErrBadRequest)
			} else if tc.cancelled {
				var storageErr awserr.Error
				require.ErrorAs(t, err, &storageErr)
				require.Equal(t, request.CanceledErrorCode, storageErr.Code())
			} else {
				var storageErr awserr.RequestFailure
				require.ErrorAs(t, err, &storageErr)
				require.Equal(t, http.StatusServiceUnavailable, storageErr.StatusCode())
			}
		})
	}
}

func TestUploadFailoverURLIssuance(t *testing.T) {
	for _, primary := range []string{fileBucketB2, fileBucketWasabi} {
		for _, tc := range []struct {
			name                                            string
			multipart, legacy, missingCredentials, disabled bool
		}{
			{name: "single"},
			{name: "multipart", multipart: true},
			{name: "legacy single", legacy: true},
			{name: "legacy multipart", legacy: true, multipart: true},
			{name: "missing secondary credentials", missingCredentials: true},
			{name: "auto failover disabled", disabled: true},
		} {
			t.Run(primary+"/"+tc.name, func(t *testing.T) {
				test := newFileBucketTest(t)
				storage := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
					if r.Method != http.MethodPost || !r.URL.Query().Has("uploads") {
						t.Errorf("unexpected storage request: %s %s", r.Method, r.URL)
						w.WriteHeader(http.StatusBadRequest)
						return
					}
					_, _ = w.Write([]byte(`<InitiateMultipartUploadResult><UploadId>upload-id</UploadId></InitiateMultipartUploadResult>`))
				}))
				t.Cleanup(storage.Close)
				viper.Set("s3."+primary+".endpoint", storage.URL)
				if tc.missingCredentials {
					secondary := fileBucketWasabi
					if primary == secondary {
						secondary = fileBucketB2
					}
					viper.Set("s3."+secondary+".secret", "")
				}
				if tc.disabled {
					viper.Set("s3.hot_storage.auto_failover", false)
				}
				test.switchBucket(primary)
				config := test.controller.S3Config
				primeUploadStall(config)
				var err error
				switch {
				case tc.multipart && tc.legacy:
					_, err = test.controller.GetMultipartUploadURLs(t.Context(), 1, 1, ente.Photos, "test")
				case tc.multipart:
					_, err = test.controller.GetMultipartUploadURLWithMetadata(t.Context(), 1, ente.MultipartUploadURLRequest{
						ContentLength: ente.MinMultipartUploadSize, PartLength: ente.MinMultipartUploadSize,
					}, ente.Photos, "test")
				case tc.legacy:
					_, err = test.controller.GetUploadURLs(t.Context(), 1, 1, ente.Photos, false, "test")
				default:
					_, err = test.controller.GetUploadURLWithMetadata(t.Context(), 1, ente.UploadURLRequest{
						ContentLength: 5, ContentMD5: "XUFAKrxLKna5cZ2REBfFkg==",
					}, ente.Photos, "test")
				}
				require.NoError(t, err)
				require.Equal(t, !tc.legacy && !tc.missingCredentials && !tc.disabled, config.HasHotStorageFailedOver())
			})
		}
	}
}

func primeUploadStall(config *s3config.S3Config) {
	start := time.Now().Add(-2 * time.Minute)
	for i := range 50 {
		config.RecordUploadActivity(start.Add(time.Duration(i)*2300*time.Millisecond), int64(i+1))
	}
}
