package controller

import (
	"database/sql"
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"testing"

	"github.com/ente/museum/internal/testutil"
	"github.com/ente/museum/pkg/repo"
	"github.com/ente/museum/pkg/utils/s3config"
	"github.com/lib/pq"
	"github.com/spf13/viper"
	"github.com/stretchr/testify/require"
)

func TestCleanupDeletedFileOptionalScaleway(t *testing.T) {
	for _, tc := range []struct {
		name               string
		scalewayConfigured bool
		isDeleted          bool
		wantRequests       []string
	}{
		{
			name:               "omitted scaleway skips scw delete and cleans up object",
			scalewayConfigured: false,
			isDeleted:          true,
			wantRequests:       []string{"DELETE b2", "HEAD b2", "DELETE wasabi", "HEAD wasabi"},
		},
		{
			name:               "omitted scaleway removes scw from object_keys datacenters",
			scalewayConfigured: false,
			isDeleted:          false,
			wantRequests:       []string{"DELETE b2", "HEAD b2", "DELETE wasabi", "HEAD wasabi"},
		},
		{
			name:               "configured scaleway deletes from scw too",
			scalewayConfigured: true,
			isDeleted:          true,
			wantRequests:       []string{"DELETE b2", "HEAD b2", "DELETE wasabi", "HEAD wasabi", "DELETE scw", "HEAD scw"},
		},
	} {
		t.Run(tc.name, func(t *testing.T) {
			var mu sync.Mutex
			var requests []string
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				mu.Lock()
				defer mu.Unlock()
				provider := strings.Split(strings.TrimPrefix(r.URL.Path, "/"), "/")[0]
				requests = append(requests, r.Method+" "+provider)
				if provider == "scw" && !tc.scalewayConfigured {
					t.Errorf("unexpected Scaleway request %s %s", r.Method, r.URL.Path)
					w.WriteHeader(http.StatusInternalServerError)
					return
				}
				switch r.Method {
				case http.MethodDelete:
					w.WriteHeader(http.StatusNoContent)
				case http.MethodHead:
					w.WriteHeader(http.StatusNotFound)
				default:
					t.Errorf("unexpected request %s %s", r.Method, r.URL.Path)
					w.WriteHeader(http.StatusBadRequest)
				}
			}))
			t.Cleanup(server.Close)

			c, db := setupFileDeletionTest(t, server.URL, tc.scalewayConfigured)
			ownerID := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 1, Email: "delete-scw@example.com", CreationTime: 1})
			var fileID int64
			require.NoError(t, db.QueryRow(`INSERT INTO files (owner_id, file_decryption_header,
				thumbnail_decryption_header, metadata_decryption_header, encrypted_metadata, updation_time)
				VALUES ($1, 'file', 'thumb', 'meta', 'enc', 1) RETURNING file_id`, ownerID).Scan(&fileID))

			const objectKey = "1/deleted-object"
			_, err := db.Exec(`INSERT INTO object_keys (file_id, o_type, object_key, size, datacenters, is_deleted)
				VALUES ($1, 'file', $2, 100, $3, $4)`,
				fileID, objectKey, pq.Array([]string{"b2-eu-cen", "wasabi-eu-central-2-v3", "scw-eu-fr-v3"}), tc.isDeleted)
			require.NoError(t, err)

			tx, err := db.Begin()
			require.NoError(t, err)
			require.NoError(t, c.QueueRepo.AddItems(t.Context(), tx, repo.DeleteObjectQueue, []string{objectKey}))
			require.NoError(t, tx.Commit())
			_, err = db.Exec(`UPDATE queue SET created_at = 0 WHERE queue_name = $1 AND item = $2`,
				repo.DeleteObjectQueue, objectKey)
			require.NoError(t, err)

			items, err := c.QueueRepo.GetItemsReadyForDeletion(repo.DeleteObjectQueue, 10)
			require.NoError(t, err)
			require.Len(t, items, 1)

			c.cleanupDeletedFile(items[0])

			mu.Lock()
			actualRequests := slices.Clone(requests)
			mu.Unlock()
			require.Equal(t, tc.wantRequests, actualRequests)

			var queueCount int
			require.NoError(t, db.QueryRow(`SELECT COUNT(*) FROM queue WHERE queue_name = $1 AND item = $2`,
				repo.DeleteObjectQueue, objectKey).Scan(&queueCount))
			require.Zero(t, queueCount)

			if tc.isDeleted {
				var keyCount int
				require.NoError(t, db.QueryRow(`SELECT COUNT(*) FROM object_keys WHERE object_key = $1`, objectKey).Scan(&keyCount))
				require.Zero(t, keyCount)
			} else {
				dcs, err := c.ObjectRepo.GetDataCentersForObject(objectKey)
				require.NoError(t, err)
				require.Empty(t, dcs)
			}
		})
	}
}

func TestPrepareOutdatedObjectForDeletionWasabi(t *testing.T) {
	for _, tc := range []struct {
		name      string
		bucket    string
		status    int
		wantQueue string
	}{
		{"unconfigured bucket", "", http.StatusOK, repo.DeleteOutdatedObjectQueue},
		{"hold released", "wasabi", http.StatusOK, repo.DeleteOutdatedObjectQueue},
		{"hold release failed", "wasabi", http.StatusForbidden, repo.OutdatedObjectsQueue},
	} {
		t.Run(tc.name, func(t *testing.T) {
			const key = "1/outdated-hold"
			var calls atomic.Int32
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				calls.Add(1)
				if r.Method != http.MethodPut || r.URL.Path != "/wasabi/"+key || !r.URL.Query().Has("compliance") {
					t.Errorf("unexpected request: %s %s", r.Method, r.URL)
				}
				w.WriteHeader(tc.status)
			}))
			t.Cleanup(server.Close)

			c, db := setupFileDeletionTest(t, server.URL, false)
			viper.Set("s3."+cleanupWasabiDC+".compliance", true)
			viper.Set("s3."+cleanupWasabiDC+".bucket", tc.bucket)
			c.S3Config = s3config.NewS3Config()
			c.ObjectCleanupCtrl.S3Config = c.S3Config

			item := repo.QueueItem{Item: key}
			require.NoError(t, db.QueryRow(`INSERT INTO queue(queue_name, item) VALUES ($1, $2) RETURNING queue_id`,
				repo.OutdatedObjectsQueue, key).Scan(&item.Id))
			t.Cleanup(func() {
				_, err := db.Exec(`DELETE FROM queue WHERE item = $1`, key)
				require.NoError(t, err)
			})

			c.prepareOutdatedObjectForDeletion(item)

			if tc.bucket == "" {
				require.Zero(t, calls.Load())
			} else {
				require.EqualValues(t, 1, calls.Load())
			}
			var queues pq.StringArray
			require.NoError(t, db.QueryRow(`SELECT array_agg(queue_name) FROM queue WHERE item = $1`, key).Scan(&queues))
			require.Equal(t, pq.StringArray{tc.wantQueue}, queues)
		})
	}
}

func TestOutdatedObjectCleanupDataCentersOptionalScaleway(t *testing.T) {
	for _, tc := range []struct {
		name               string
		scalewayConfigured bool
		wantDCs            []string
		wantRequests       []string
	}{
		{
			name:               "omitted scaleway excludes scw-eu-fr-v3",
			scalewayConfigured: false,
			wantDCs:            []string{"b2-eu-cen", "wasabi-eu-central-2-v3"},
			wantRequests:       []string{"DELETE b2", "HEAD b2", "DELETE wasabi", "HEAD wasabi"},
		},
		{
			name:               "configured scaleway includes scw-eu-fr-v3",
			scalewayConfigured: true,
			wantDCs:            []string{"b2-eu-cen", "wasabi-eu-central-2-v3", "scw-eu-fr-v3"},
			wantRequests:       []string{"DELETE b2", "HEAD b2", "DELETE wasabi", "HEAD wasabi", "DELETE scw", "HEAD scw"},
		},
	} {
		t.Run(tc.name, func(t *testing.T) {
			var mu sync.Mutex
			var requests []string
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				mu.Lock()
				defer mu.Unlock()
				provider := strings.Split(strings.TrimPrefix(r.URL.Path, "/"), "/")[0]
				requests = append(requests, r.Method+" "+provider)
				if provider == "scw" && !tc.scalewayConfigured {
					t.Errorf("unexpected Scaleway request %s %s", r.Method, r.URL.Path)
					w.WriteHeader(http.StatusInternalServerError)
					return
				}
				switch r.Method {
				case http.MethodDelete:
					w.WriteHeader(http.StatusNoContent)
				case http.MethodHead:
					w.WriteHeader(http.StatusNotFound)
				default:
					t.Errorf("unexpected request %s %s", r.Method, r.URL.Path)
					w.WriteHeader(http.StatusBadRequest)
				}
			}))
			t.Cleanup(server.Close)

			c, db := setupFileDeletionTest(t, server.URL, tc.scalewayConfigured)
			require.Equal(t, tc.wantDCs, c.outdatedObjectCleanupDataCenters())

			const objectKey = "1/outdated-object"
			tx, err := db.Begin()
			require.NoError(t, err)
			require.NoError(t, c.QueueRepo.AddItems(t.Context(), tx, repo.DeleteOutdatedObjectQueue, []string{objectKey}))
			require.NoError(t, tx.Commit())
			_, err = db.Exec(`UPDATE queue SET created_at = 0 WHERE queue_name = $1 AND item = $2`,
				repo.DeleteOutdatedObjectQueue, objectKey)
			require.NoError(t, err)

			items, err := c.QueueRepo.GetItemsReadyForDeletion(repo.DeleteOutdatedObjectQueue, 10)
			require.NoError(t, err)
			require.Len(t, items, 1)

			c.deleteReadyOutdatedObject(items[0])

			mu.Lock()
			actualRequests := slices.Clone(requests)
			mu.Unlock()
			require.Equal(t, tc.wantRequests, actualRequests)

			var queueCount int
			require.NoError(t, db.QueryRow(`SELECT COUNT(*) FROM queue WHERE queue_name = $1 AND item = $2`,
				repo.DeleteOutdatedObjectQueue, objectKey).Scan(&queueCount))
			require.Zero(t, queueCount)
		})
	}
}

func setupFileDeletionTest(t *testing.T, endpoint string, includeScaleway bool) (*FileController, *sql.DB) {
	t.Helper()
	viper.Reset()
	t.Cleanup(viper.Reset)

	viper.Set("s3.use_path_style_urls", true)
	viper.Set("s3.are_local_buckets", true)
	viper.Set("s3.hot_storage.primary", "b2-eu-cen")
	viper.Set("s3.hot_storage.secondary", "wasabi-eu-central-2-v3")

	for provider, dc := range replicationTestDCs {
		if provider == "scw" && !includeScaleway {
			continue
		}
		prefix := "s3." + dc + "."
		viper.Set(prefix+"key", "test-key")
		viper.Set(prefix+"secret", "test-secret")
		viper.Set(prefix+"endpoint", endpoint)
		viper.Set(prefix+"region", "us-east-1")
		viper.Set(prefix+"bucket", provider)
		viper.Set(prefix+"disable_ssl", true)
	}

	db := testutil.RequireTestDB(t)
	testutil.ResetTables(t, db)
	t.Cleanup(func() { testutil.ResetTables(t, db) })

	s3Cfg := s3config.NewS3Config()
	objectRepo := &repo.ObjectRepository{DB: db}
	objectCleanupRepo := &repo.ObjectCleanupRepository{DB: db}
	return &FileController{
		S3Config:          s3Cfg,
		ObjectRepo:        objectRepo,
		ObjectCleanupRepo: objectCleanupRepo,
		ObjectCleanupCtrl: NewObjectCleanupController(objectCleanupRepo, objectRepo, s3Cfg),
		QueueRepo:         &repo.QueueRepository{DB: db},
		TaskLockingRepo:   &repo.TaskLockRepository{DB: db},
		HostName:          "test-host",
	}, db
}
