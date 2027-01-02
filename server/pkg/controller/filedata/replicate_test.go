package filedata

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/aws/aws-sdk-go/service/s3/s3manager"
	"github.com/ente/museum/ente"
	enteFileData "github.com/ente/museum/ente/filedata"
	"github.com/ente/museum/internal/testutil"
	fileDataRepo "github.com/ente/museum/pkg/repo/filedata"
	"github.com/ente/museum/pkg/utils/s3config"
	"github.com/lib/pq"
	"github.com/spf13/viper"
	"github.com/stretchr/testify/require"
)

func TestTryReplicateAllTargetBuckets(t *testing.T) {
	testutil.WithServerRoot(t)
	db := testutil.RequireTestDB(t)
	reset := func() { _, err := db.Exec(`DELETE FROM file_data`); require.NoError(t, err) }
	reset()
	t.Cleanup(reset)

	metaBytes, err := json.Marshal(enteFileData.S3FileMetadata{})
	require.NoError(t, err)

	var mu sync.Mutex
	uploaded := make(map[string]int)
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.Method {
		case http.MethodGet:
			_, _ = w.Write(metaBytes)
		case http.MethodPut:
			mu.Lock()
			uploaded[strings.Split(strings.TrimPrefix(r.URL.Path, "/"), "/")[0]]++
			mu.Unlock()
			w.Header().Set("ETag", `"ok"`)
		}
	}))
	defer srv.Close()

	viper.Reset()
	t.Cleanup(viper.Reset)
	viper.Set("s3.use_path_style_urls", true)
	for _, b := range []string{"b2-eu-cen", "wasabi-eu-central-2-v3", "scw-eu-fr-v3"} {
		for k, v := range map[string]string{"key": "k", "secret": "s", "endpoint": srv.URL, "region": "us-east-1", "bucket": b} {
			viper.Set("s3."+b+"."+k, v)
		}
	}
	viper.Set("s3.file-data-config.mldata.primaryBucket", "wasabi-eu-central-2-v3")
	viper.Set("s3.file-data-config.mldata.replicaBuckets", []string{"scw-eu-fr-v3"})

	s3Cfg := s3config.NewS3Config()
	srcClient := s3Cfg.GetS3Client("b2-eu-cen")
	ctrl := &Controller{
		Repo:                 &fileDataRepo.Repository{DB: db},
		S3Config:             s3Cfg,
		downloadManagerCache: map[string]*s3manager.Downloader{"b2-eu-cen": s3manager.NewDownloaderWithClient(&srcClient)},
	}

	_, err = db.Exec(`INSERT INTO file_data (file_id, user_id, data_type, size, latest_bucket, pending_sync, is_deleted, sync_locked_till)
		VALUES (101, 7, $1, $2, 'b2-eu-cen', true, false, 0)`, string(ente.MlData), len(metaBytes))
	require.NoError(t, err)

	require.NoError(t, ctrl.tryReplicate())

	mu.Lock()
	require.Equal(t, map[string]int{"wasabi-eu-central-2-v3": 1, "scw-eu-fr-v3": 1}, uploaded)
	mu.Unlock()

	var replicated, inflight []string
	var pendingSync bool
	var syncLockedTill int64
	require.NoError(t, db.QueryRow(`SELECT replicated_buckets, inflight_rep_buckets, pending_sync, sync_locked_till
		FROM file_data WHERE file_id = 101 AND data_type = $1`, string(ente.MlData)).
		Scan(pq.Array(&replicated), pq.Array(&inflight), &pendingSync, &syncLockedTill))
	require.ElementsMatch(t, []string{"wasabi-eu-central-2-v3", "scw-eu-fr-v3"}, replicated)
	require.Empty(t, inflight)
	require.False(t, pendingSync)
	require.Less(t, syncLockedTill, time.Now().Add(time.Minute).UnixMicro())
}
