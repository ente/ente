package controller

import (
	"database/sql"
	"encoding/base64"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"os/exec"
	"slices"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/aws/aws-sdk-go/aws/client"
	"github.com/ente/museum/ente"
	"github.com/ente/museum/internal/testutil"
	"github.com/ente/museum/pkg/controller/discord"
	"github.com/ente/museum/pkg/repo"
	"github.com/ente/museum/pkg/utils/s3config"
	"github.com/lib/pq"
	"github.com/prometheus/client_golang/prometheus"
	"github.com/spf13/viper"
	"github.com/stretchr/testify/require"
)

var replicationTestDCs = map[string]string{
	"b2": "b2-eu-cen", "wasabi": "wasabi-eu-central-2-v3", "scw": "scw-eu-fr-v3",
}

func TestReplicationHotCopies(t *testing.T) {
	for _, tc := range []struct {
		name                string
		primary             string
		copies              []string
		thumbnail           bool
		failure             string
		extraFailure        string
		badDownload         bool
		badUpload           bool
		compliance          bool
		interrupted         bool
		deleted             bool
		deletedUser         bool
		prunedSource        string
		wantError           bool
		wantScalewayOnlyErr bool
		wantCopies          []string
		wantRequests        []string
	}{
		{name: "wasabi file", primary: "wasabi", copies: []string{"wasabi"}, wantCopies: []string{"b2", "wasabi", "scw"},
			wantRequests: []string{"GET wasabi", "PUT b2", "HEAD b2", "PUT scw", "HEAD scw"}},
		{name: "wasabi thumbnail", primary: "wasabi", copies: []string{"wasabi"}, thumbnail: true, wantCopies: []string{"b2", "wasabi"},
			wantRequests: []string{"GET wasabi", "PUT b2", "HEAD b2"}},
		{name: "b2 file", primary: "b2", copies: []string{"b2"}, wantCopies: []string{"b2", "wasabi", "scw"},
			wantRequests: []string{"GET b2", "PUT wasabi", "HEAD wasabi", "PUT scw", "HEAD scw"}},
		{name: "recover pruned b2 file", primary: "wasabi", prunedSource: "b2", copies: []string{"b2", "wasabi", "scw"}, wantCopies: []string{"b2", "wasabi", "scw"},
			wantRequests: []string{"GET b2", "PUT wasabi", "HEAD wasabi", "PUT scw", "HEAD scw"}},
		{name: "recover pruned wasabi file", primary: "b2", prunedSource: "wasabi", copies: []string{"wasabi", "b2", "scw"}, wantCopies: []string{"b2", "wasabi", "scw"},
			wantRequests: []string{"GET wasabi", "PUT b2", "HEAD b2", "PUT scw", "HEAD scw"}},
		{name: "recover pruned b2 thumbnail", primary: "wasabi", prunedSource: "b2", copies: []string{"b2", "wasabi"}, thumbnail: true, wantCopies: []string{"b2", "wasabi"},
			wantRequests: []string{"GET b2", "PUT wasabi", "HEAD wasabi"}},
		{name: "recover pruned wasabi thumbnail", primary: "b2", prunedSource: "wasabi", copies: []string{"wasabi", "b2"}, thumbnail: true, wantCopies: []string{"b2", "wasabi"},
			wantRequests: []string{"GET wasabi", "PUT b2", "HEAD b2"}},
		{name: "primary missing", primary: "wasabi", copies: []string{"b2"}, thumbnail: true, wantCopies: []string{"b2", "wasabi"},
			wantRequests: []string{"GET b2", "PUT wasabi", "HEAD wasabi"}},
		{name: "backfill after switching to b2", primary: "b2", copies: []string{"wasabi", "scw"}, wantCopies: []string{"b2", "wasabi", "scw"},
			wantRequests: []string{"GET wasabi", "PUT b2", "HEAD b2"}},
		{name: "prefer wasabi", primary: "wasabi", copies: []string{"b2", "wasabi"}, wantCopies: []string{"b2", "wasabi", "scw"},
			wantRequests: []string{"GET wasabi", "PUT scw", "HEAD scw"}},
		{name: "prefer b2", primary: "b2", copies: []string{"b2", "wasabi"}, wantCopies: []string{"b2", "wasabi", "scw"},
			wantRequests: []string{"GET b2", "PUT scw", "HEAD scw"}},
		{name: "b2 destination unavailable", primary: "wasabi", copies: []string{"wasabi"}, failure: "PUT b2", wantError: true, wantCopies: []string{"wasabi", "scw"},
			wantRequests: []string{"GET wasabi", "PUT b2", "PUT scw", "HEAD scw"}},
		{name: "scaleway destination unavailable", primary: "wasabi", copies: []string{"wasabi"}, failure: "PUT scw", wantError: true, wantScalewayOnlyErr: true, wantCopies: []string{"b2", "wasabi"},
			wantRequests: []string{"GET wasabi", "PUT b2", "HEAD b2", "PUT scw"}},
		{name: "wasabi destination unavailable", primary: "b2", copies: []string{"b2"}, failure: "PUT wasabi", wantError: true, wantCopies: []string{"b2", "scw"},
			wantRequests: []string{"GET b2", "PUT wasabi", "PUT scw", "HEAD scw"}},
		{name: "b2 verification unavailable", primary: "wasabi", copies: []string{"wasabi"}, failure: "HEAD b2", wantError: true, wantCopies: []string{"wasabi", "scw"},
			wantRequests: []string{"GET wasabi", "PUT b2", "HEAD b2", "PUT scw", "HEAD scw"}},
		{name: "scaleway verification unavailable", primary: "wasabi", copies: []string{"wasabi"}, failure: "HEAD scw", wantError: true, wantScalewayOnlyErr: true, wantCopies: []string{"b2", "wasabi"},
			wantRequests: []string{"GET wasabi", "PUT b2", "HEAD b2", "PUT scw", "HEAD scw"}},
		{name: "scaleway only copy unavailable", primary: "wasabi", copies: []string{"b2", "wasabi"}, failure: "PUT scw", wantError: true, wantScalewayOnlyErr: true, wantCopies: []string{"b2", "wasabi"},
			wantRequests: []string{"GET wasabi", "PUT scw"}},
		{name: "b2 and scaleway destinations unavailable", primary: "wasabi", copies: []string{"wasabi"}, failure: "PUT b2", extraFailure: "PUT scw", wantError: true, wantCopies: []string{"wasabi"},
			wantRequests: []string{"GET wasabi", "PUT b2", "PUT scw"}},
		{name: "preferred source unavailable", primary: "b2", copies: []string{"b2", "wasabi"}, failure: "GET b2", wantCopies: []string{"b2", "wasabi", "scw"},
			wantRequests: []string{"GET b2", "GET wasabi", "PUT scw", "HEAD scw"}},
		{name: "sole source unavailable", primary: "wasabi", copies: []string{"wasabi"}, failure: "GET wasabi", wantError: true, wantCopies: []string{"wasabi"},
			wantRequests: []string{"GET wasabi"}},
		{name: "cold copy is not a source", primary: "wasabi", copies: []string{"scw"}, wantError: true, wantCopies: []string{"scw"}},
		{name: "download size mismatch", primary: "wasabi", copies: []string{"wasabi"}, badDownload: true, wantError: true, wantCopies: []string{"wasabi"},
			wantRequests: []string{"GET wasabi"}},
		{name: "discard invalid download before retry", primary: "wasabi", copies: []string{"b2", "wasabi"}, badDownload: true, wantCopies: []string{"b2", "wasabi", "scw"},
			wantRequests: []string{"GET wasabi", "GET b2", "PUT scw", "HEAD scw"}},
		{name: "b2 upload size mismatch", primary: "wasabi", copies: []string{"wasabi"}, badUpload: true, wantError: true, wantCopies: []string{"wasabi", "scw"},
			wantRequests: []string{"GET wasabi", "PUT b2", "HEAD b2", "PUT scw", "HEAD scw"}},
		{name: "interrupted compliance upload", primary: "b2", copies: []string{"b2"}, compliance: true, interrupted: true, wantCopies: []string{"b2", "wasabi", "scw"},
			wantRequests: []string{"GET b2", "PUT wasabi", "HEAD wasabi", "PUT scw", "HEAD scw"}},
		{name: "interrupted b2 upload", primary: "wasabi", copies: []string{"wasabi"}, interrupted: true, wantCopies: []string{"b2", "wasabi", "scw"},
			wantRequests: []string{"GET wasabi", "PUT b2", "HEAD b2", "PUT scw", "HEAD scw"}},
		{name: "deleted file", primary: "wasabi", copies: []string{"wasabi"}, deleted: true, wantCopies: []string{"wasabi"}},
		{name: "deleted user", primary: "wasabi", copies: []string{"wasabi"}, deletedUser: true, wantCopies: []string{"wasabi"}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			const content = "encrypted object"
			var mu sync.Mutex
			var requests []string
			failure := tc.failure
			storage := make(map[string]string)
			for _, provider := range tc.copies {
				storage[provider] = content
			}
			if tc.compliance {
				storage["wasabi"] = content
			}
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				mu.Lock()
				defer mu.Unlock()
				provider, _, _ := strings.Cut(strings.TrimPrefix(r.URL.Path, "/"), "/")
				request := r.Method + " " + provider
				requests = append(requests, request)
				if request == failure || (tc.extraFailure != "" && request == tc.extraFailure) || tc.compliance && request == "PUT wasabi" {
					w.WriteHeader(http.StatusForbidden)
					_, _ = io.WriteString(w, `<Error><Code>AccessDenied</Code></Error>`)
					return
				}
				switch r.Method {
				case http.MethodGet:
					body, ok := storage[provider]
					if !ok {
						w.WriteHeader(http.StatusNotFound)
						return
					}
					if tc.badDownload && provider == tc.primary {
						body += "invalid trailing bytes"
					}
					_, _ = io.WriteString(w, body)
				case http.MethodPut:
					body, err := io.ReadAll(r.Body)
					if err != nil {
						t.Error(err)
						w.WriteHeader(http.StatusBadRequest)
						return
					}
					if string(body) != content {
						t.Errorf("%s received %q, expected %q", provider, body, content)
					}
					wantClass := ""
					if provider == "scw" {
						wantClass = "GLACIER"
					}
					if got := r.Header.Get("X-Amz-Storage-Class"); got != wantClass {
						t.Errorf("%s storage class = %q, expected %q", provider, got, wantClass)
					}
					storage[provider] = string(body)
				case http.MethodHead:
					size := len(storage[provider])
					if tc.badUpload && provider == "b2" {
						size++
					}
					w.Header().Set("Content-Length", strconv.Itoa(size))
				default:
					t.Errorf("unexpected storage request %s", request)
					w.WriteHeader(http.StatusBadRequest)
				}
			}))
			t.Cleanup(server.Close)
			c := newReplicationTestController(t, server.URL, tc.primary, false, tc.compliance)
			db := testutil.RequireTestDB(t)
			testutil.ResetTables(t, db)
			t.Cleanup(func() { testutil.ResetTables(t, db) })
			c.ObjectRepo = &repo.ObjectRepository{DB: db}
			c.ObjectCopiesRepo = &repo.ObjectCopiesRepository{DB: db}
			ownerID := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 1, Email: "replication@example.com", CreationTime: 1})
			var fileID int64
			require.NoError(t, db.QueryRow(`INSERT INTO files (owner_id, file_decryption_header,
				thumbnail_decryption_header, metadata_decryption_header, encrypted_metadata, updation_time)
				VALUES ($1, 'file', 'thumbnail', 'metadata', 'encrypted', 1) RETURNING file_id`, ownerID).Scan(&fileID))
			objectType := "file"
			if tc.thumbnail {
				objectType = "thumbnail"
			}
			objectKey := "1/replication-" + objectType
			locations := make([]string, 0, 3)
			for _, provider := range tc.copies {
				locations = append(locations, replicationTestDCs[provider])
			}
			if tc.interrupted {
				provider := "b2"
				if tc.compliance {
					provider = "wasabi"
				}
				locations = append(locations, replicationTestDCs[provider])
			}
			_, err := db.Exec(`INSERT INTO object_keys (file_id, o_type, object_key, size, datacenters, is_deleted)
				VALUES ($1, $2, $3, $4, $5, $6)`, fileID, objectType, objectKey, len(content), pq.Array(locations), tc.deleted)
			require.NoError(t, err)
			_, err = db.Exec(`INSERT INTO object_copies (object_key, b2, wasabi, scw, want_b2, want_wasabi, want_scw)
				VALUES ($1, CASE WHEN $2 THEN 1 END, CASE WHEN $3 THEN 1 END, CASE WHEN $4 THEN 1 END, true, true, $5)`,
				objectKey, slices.Contains(tc.copies, "b2"), slices.Contains(tc.copies, "wasabi"), slices.Contains(tc.copies, "scw"), !tc.thumbnail)
			require.NoError(t, err)
			if tc.prunedSource != "" {
				_, err = db.Exec(`DELETE FROM object_copies WHERE object_key = $1`, objectKey)
				require.NoError(t, err)
				fileRepo := &repo.FileRepository{S3Config: c.S3Config, ObjectCopiesRepo: c.ObjectCopiesRepo}
				require.NoError(t, fileRepo.ResetObjectReplication(objectKey, replicationTestDCs[tc.prunedSource], ente.ObjectType(objectType)))
			}
			if tc.deletedUser {
				_, err = db.Exec(`UPDATE users SET encrypted_email = NULL WHERE user_id = $1`, ownerID)
				require.NoError(t, err)
			}

			err = c.tryReplicate()
			if tc.wantError {
				require.Error(t, err)
				var scwOnlyErr *scalewayOnlyError
				require.Equal(t, tc.wantScalewayOnlyErr, errors.As(err, &scwOnlyErr))
				require.Equal(t, tc.wantScalewayOnlyErr, !shouldSleepAfterReplicationError(err))
			} else {
				require.NoError(t, err)
			}
			var b2, wasabi, scw sql.NullInt64
			var wantB2, wantWasabi, wantSCW bool
			err = db.QueryRow(`SELECT b2, wasabi, scw, want_b2, want_wasabi, want_scw
				FROM object_copies WHERE object_key = $1`, objectKey).Scan(&b2, &wasabi, &scw, &wantB2, &wantWasabi, &wantSCW)
			if !tc.wantError && !tc.deleted && !tc.deletedUser {
				require.ErrorIs(t, err, sql.ErrNoRows)
			} else {
				require.NoError(t, err)
				for provider, timestamp := range map[string]sql.NullInt64{"b2": b2, "wasabi": wasabi, "scw": scw} {
					require.Equal(t, slices.Contains(tc.wantCopies, provider), timestamp.Valid, provider)
				}
				if tc.deleted || tc.deletedUser {
					require.False(t, wantB2 || wantWasabi || wantSCW)
				}
			}
			locations, err = c.ObjectRepo.GetDataCentersForObject(objectKey)
			require.NoError(t, err)
			expectedLocations := make([]string, 0, len(tc.wantCopies))
			for _, provider := range tc.wantCopies {
				expectedLocations = append(expectedLocations, replicationTestDCs[provider])
			}
			require.ElementsMatch(t, expectedLocations, locations)
			if !tc.wantError {
				_, err = db.Exec(`UPDATE object_copies SET last_attempt = 0 WHERE object_key = $1`, objectKey)
				require.NoError(t, err)
			}
			require.ErrorIs(t, c.tryReplicate(), sql.ErrNoRows)
			mu.Lock()
			actualRequests := slices.Clone(requests)
			mu.Unlock()
			require.Equal(t, tc.wantRequests, actualRequests)
			if tc.failure == "PUT b2" && tc.extraFailure == "" {
				mu.Lock()
				failure = ""
				requests = nil
				mu.Unlock()
				_, err = db.Exec(`UPDATE object_copies SET last_attempt = 0 WHERE object_key = $1`, objectKey)
				require.NoError(t, err)
				require.NoError(t, c.tryReplicate())
				require.ErrorIs(t, db.QueryRow(`SELECT b2 FROM object_copies WHERE object_key = $1`, objectKey).Scan(&b2), sql.ErrNoRows)
				locations, err = c.ObjectRepo.GetDataCentersForObject(objectKey)
				require.NoError(t, err)
				require.ElementsMatch(t, []string{replicationTestDCs["b2"], replicationTestDCs["wasabi"], replicationTestDCs["scw"]}, locations)
				mu.Lock()
				actualRequests = slices.Clone(requests)
				mu.Unlock()
				require.Equal(t, []string{"GET wasabi", "PUT b2", "HEAD b2"}, actualRequests)
			}
			files, err := os.ReadDir(c.tempStorage)
			require.NoError(t, err)
			require.Empty(t, files)
		})
	}
}

func TestReplicationWorkerContinuesAfterScalewayFailure(t *testing.T) {
	db := testutil.RequireTestDB(t)
	// The worker loops forever. Run it in a child process so cleanup can stop it.
	if endpoint := os.Getenv("ENTE_TEST_REPLICATION_ENDPOINT"); endpoint != "" {
		c := newReplicationTestController(t, endpoint, "b2", true, false)
		c.ObjectRepo = &repo.ObjectRepository{DB: db}
		c.ObjectCopiesRepo = &repo.ObjectCopiesRepository{DB: db}
		c.replicate(0)
		return
	}

	testutil.ResetTables(t, db)
	t.Cleanup(func() { testutil.ResetTables(t, db) })
	ownerID := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 1, Email: "worker@example.com", CreationTime: 1})
	var fileID int64
	require.NoError(t, db.QueryRow(`INSERT INTO files (owner_id, file_decryption_header,
		thumbnail_decryption_header, metadata_decryption_header, encrypted_metadata, updation_time)
		VALUES ($1, 'file', 'thumbnail', 'metadata', 'encrypted', 1) RETURNING file_id`, ownerID).Scan(&fileID))

	const body = "encrypted object"
	const coldKey = "1/file"
	const hotKey = "1/thumbnail"
	_, err := db.Exec(`INSERT INTO object_keys (file_id, o_type, object_key, size, datacenters, is_deleted)
		VALUES ($1, 'file', $2, $4, $5, false), ($1, 'thumbnail', $3, $4, $6, false)`,
		fileID, coldKey, hotKey, len(body), pq.Array([]string{replicationTestDCs["b2"], replicationTestDCs["wasabi"]}),
		pq.Array([]string{replicationTestDCs["b2"]}))
	require.NoError(t, err)
	_, err = db.Exec(`INSERT INTO object_copies (object_key, b2, wasabi, want_b2, want_wasabi, want_scw)
		VALUES ($1, 1, 1, true, true, true)`, coldKey)
	require.NoError(t, err)

	scalewayPut := make(chan struct{})
	failScalewayPut := make(chan struct{})
	wasabiPut := make(chan struct{})
	storage := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.Method + " " + r.URL.Path {
		case "GET /b2/" + coldKey, "GET /b2/" + hotKey:
			_, _ = io.WriteString(w, body)
		case "PUT /scw/" + coldKey:
			close(scalewayPut)
			select {
			case <-failScalewayPut:
			case <-t.Context().Done():
				return
			}
			w.WriteHeader(http.StatusForbidden)
			_, _ = io.WriteString(w, "<Error><Code>AccessDenied</Code></Error>")
		case "PUT /wasabi/" + hotKey:
			contents, err := io.ReadAll(r.Body)
			if err != nil || string(contents) != body {
				t.Errorf("unexpected hot upload %q, err %v", contents, err)
			}
			close(wasabiPut)
		case "HEAD /wasabi/" + hotKey:
			w.Header().Set("Content-Length", strconv.Itoa(len(body)))
		default:
			t.Errorf("unexpected request %s %s", r.Method, r.URL.Path)
			w.WriteHeader(http.StatusBadRequest)
		}
	}))
	t.Cleanup(storage.Close)

	exe, err := os.Executable()
	require.NoError(t, err)
	cmd := exec.Command(exe, "-test.run=^"+t.Name()+"$", "-test.timeout=1m")
	cmd.Env = append(os.Environ(), "ENTE_TEST_REPLICATION_ENDPOINT="+storage.URL, "TMPDIR="+t.TempDir())
	cmd.Stdout, cmd.Stderr = os.Stdout, os.Stderr
	require.NoError(t, cmd.Start())
	t.Cleanup(func() {
		_ = cmd.Process.Kill()
		_ = cmd.Wait()
	})
	select {
	case <-scalewayPut:
	case <-time.After(10 * time.Second):
		t.Fatal("worker never attempted the Scaleway upload")
	}
	// Queue the hot copy while the first request is in flight to fix the processing order.
	_, err = db.Exec(`INSERT INTO object_copies (object_key, b2, want_b2, want_wasabi, want_scw)
		VALUES ($1, 1, true, true, false)`, hotKey)
	require.NoError(t, err)
	close(failScalewayPut)
	select {
	case <-wasabiPut:
	case <-time.After(5 * time.Second):
		t.Fatal("worker did not upload the queued hot object within 5s of the Scaleway failure")
	}
	require.Eventually(t, func() bool {
		var done bool
		return db.QueryRowContext(t.Context(), `SELECT $2 = ANY(datacenters) AND NOT EXISTS
			(SELECT 1 FROM object_copies WHERE object_key = $1)
			FROM object_keys WHERE object_key = $1`, hotKey, replicationTestDCs["wasabi"]).Scan(&done) == nil && done
	}, 5*time.Second, 10*time.Millisecond)
}

func TestReplicationWorkerRouting(t *testing.T) {
	for _, tc := range []struct {
		provider string
		local    bool
	}{
		{provider: "b2"}, {provider: "wasabi"}, {provider: "b2", local: true},
	} {
		t.Run(fmt.Sprintf("%s/local=%v", tc.provider, tc.local), func(t *testing.T) {
			var directCalls, workerCalls atomic.Int32
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				directCalls.Add(1)
				_, _ = io.WriteString(w, "encrypted")
			}))
			t.Cleanup(server.Close)
			worker := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				workerCalls.Add(1)
				decoded, err := base64.StdEncoding.DecodeString(r.URL.Query().Get("src"))
				if err != nil {
					t.Error(err)
				}
				source, err := url.Parse(string(decoded))
				if err != nil || source.Path != "/b2/1/object" {
					t.Errorf("unexpected worker source %q: %v", decoded, err)
				}
				_, _ = io.WriteString(w, "encrypted")
			}))
			t.Cleanup(worker.Close)
			c := newReplicationTestController(t, server.URL, "wasabi", tc.local, false)
			c.workerURL = worker.URL
			source := c.b2Dest
			if tc.provider == "wasabi" {
				source = c.wasabiDest
			}
			file, err := os.CreateTemp(c.tempStorage, "download")
			require.NoError(t, err)
			t.Cleanup(func() { _ = file.Close() })
			n, err := c.downloadFromSource("1/object", file, source)
			require.NoError(t, err)
			require.EqualValues(t, len("encrypted"), n)
			if tc.provider == "b2" && !tc.local {
				require.EqualValues(t, 1, workerCalls.Load())
				require.Zero(t, directCalls.Load())
			} else {
				require.Zero(t, workerCalls.Load())
				require.EqualValues(t, 1, directCalls.Load())
			}
			require.Equal(t, !tc.local, c.scwDest.IsGlacier)
		})
	}
}

func newReplicationTestController(t *testing.T, endpoint, primary string, local, compliance bool) *ReplicationController3 {
	return newReplicationTestControllerWithScaleway(t, endpoint, primary, local, compliance, true)
}

func newReplicationTestControllerWithScaleway(t *testing.T, endpoint, primary string, local, compliance, includeScaleway bool) *ReplicationController3 {
	t.Helper()
	viper.Reset()
	t.Cleanup(viper.Reset)
	viper.Set("s3.hot_storage.primary", replicationTestDCs[primary])
	secondary := "wasabi"
	if primary == "wasabi" {
		secondary = "b2"
	}
	viper.Set("s3.hot_storage.secondary", replicationTestDCs[secondary])
	viper.Set("s3.use_path_style_urls", true)
	viper.Set("s3.are_local_buckets", local)
	viper.Set("s3.wasabi-eu-central-2-v3.compliance", compliance)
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
	}
	c := &ReplicationController3{
		S3Config: s3config.NewS3Config(), DiscordController: &discord.DiscordController{}, tempStorage: t.TempDir(),
		mUploadSuccess: prometheus.NewCounterVec(prometheus.CounterOpts{Name: "replication_test_success"}, []string{"destination"}),
		mUploadFailure: prometheus.NewCounterVec(prometheus.CounterOpts{Name: "replication_test_failure"}, []string{"destination"}),
	}
	c.createDestinations()
	for _, dest := range []*UploadDestination{c.b2Dest, c.wasabiDest, c.scwDest} {
		if dest != nil {
			dest.Client.Retryer = client.DefaultRetryer{NumMaxRetries: 0}
		}
	}
	return c
}

func TestReplicationWithoutScaleway(t *testing.T) {
	for _, tc := range []struct {
		name         string
		primary      string
		copies       []string
		wantSCW      bool
		wantErr      error
		wantPruned   bool
		wantCopies   []string
		wantRequests []string
	}{
		{
			name:         "new b2 file replicates only to wasabi and prunes",
			primary:      "b2",
			copies:       []string{"b2"},
			wantSCW:      false,
			wantPruned:   true,
			wantCopies:   []string{"b2", "wasabi"},
			wantRequests: []string{"GET b2", "PUT wasabi", "HEAD wasabi"},
		},
		{
			name:         "new wasabi file replicates only to b2 and prunes",
			primary:      "wasabi",
			copies:       []string{"wasabi"},
			wantSCW:      false,
			wantPruned:   true,
			wantCopies:   []string{"wasabi", "b2"},
			wantRequests: []string{"GET wasabi", "PUT b2", "HEAD b2"},
		},
		{
			name:         "pre-existing row missing only scw is skipped with zero requests",
			primary:      "b2",
			copies:       []string{"b2", "wasabi"},
			wantSCW:      true,
			wantErr:      sql.ErrNoRows,
			wantPruned:   false,
			wantCopies:   []string{"b2", "wasabi"},
			wantRequests: nil,
		},
		{
			name:         "pre-existing row missing wasabi and scw replicates only wasabi and preserves want_scw",
			primary:      "b2",
			copies:       []string{"b2"},
			wantSCW:      true,
			wantPruned:   false,
			wantCopies:   []string{"b2", "wasabi"},
			wantRequests: []string{"GET b2", "PUT wasabi", "HEAD wasabi"},
		},
	} {
		t.Run(tc.name, func(t *testing.T) {
			const content = "encrypted object"
			var mu sync.Mutex
			var requests []string
			storage := make(map[string]string)
			for _, provider := range tc.copies {
				storage[provider] = content
			}
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				mu.Lock()
				defer mu.Unlock()
				provider, _, _ := strings.Cut(strings.TrimPrefix(r.URL.Path, "/"), "/")
				request := r.Method + " " + provider
				requests = append(requests, request)
				if provider == "scw" {
					t.Errorf("unexpected Scaleway request %s", request)
					w.WriteHeader(http.StatusInternalServerError)
					return
				}
				switch r.Method {
				case http.MethodGet:
					body, ok := storage[provider]
					if !ok {
						w.WriteHeader(http.StatusNotFound)
						return
					}
					_, _ = io.WriteString(w, body)
				case http.MethodPut:
					body, err := io.ReadAll(r.Body)
					if err != nil {
						t.Error(err)
						w.WriteHeader(http.StatusBadRequest)
						return
					}
					storage[provider] = string(body)
				case http.MethodHead:
					w.Header().Set("Content-Length", strconv.Itoa(len(storage[provider])))
				default:
					t.Errorf("unexpected storage request %s", request)
					w.WriteHeader(http.StatusBadRequest)
				}
			}))
			t.Cleanup(server.Close)

			c := newReplicationTestControllerWithScaleway(t, server.URL, tc.primary, false, false, false)
			require.Nil(t, c.scwDest)
			db := testutil.RequireTestDB(t)
			testutil.ResetTables(t, db)
			t.Cleanup(func() { testutil.ResetTables(t, db) })
			c.ObjectRepo = &repo.ObjectRepository{DB: db}
			c.ObjectCopiesRepo = &repo.ObjectCopiesRepository{DB: db}

			ownerID := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 1, Email: "no-scw-rep@example.com", CreationTime: 1})
			var fileID int64
			require.NoError(t, db.QueryRow(`INSERT INTO files (owner_id, file_decryption_header,
				thumbnail_decryption_header, metadata_decryption_header, encrypted_metadata, updation_time)
				VALUES ($1, 'file', 'thumbnail', 'metadata', 'encrypted', 1) RETURNING file_id`, ownerID).Scan(&fileID))
			const objectKey = "1/no-scw-replication"
			locations := make([]string, 0, len(tc.copies))
			for _, provider := range tc.copies {
				locations = append(locations, replicationTestDCs[provider])
			}
			_, err := db.Exec(`INSERT INTO object_keys (file_id, o_type, object_key, size, datacenters, is_deleted)
				VALUES ($1, 'file', $2, $3, $4, false)`, fileID, objectKey, len(content), pq.Array(locations))
			require.NoError(t, err)
			_, err = db.Exec(`INSERT INTO object_copies (object_key, b2, wasabi, scw, want_b2, want_wasabi, want_scw)
				VALUES ($1, CASE WHEN $2 THEN 1 END, CASE WHEN $3 THEN 1 END, NULL, true, true, $4)`,
				objectKey, slices.Contains(tc.copies, "b2"), slices.Contains(tc.copies, "wasabi"), tc.wantSCW)
			require.NoError(t, err)

			err = c.tryReplicate()
			if tc.wantErr != nil {
				require.ErrorIs(t, err, tc.wantErr)
			} else {
				require.NoError(t, err)
			}

			var b2, wasabi, scw sql.NullInt64
			var wantB2, wantWasabi, wantSCW bool
			err = db.QueryRow(`SELECT b2, wasabi, scw, want_b2, want_wasabi, want_scw
				FROM object_copies WHERE object_key = $1`, objectKey).Scan(&b2, &wasabi, &scw, &wantB2, &wantWasabi, &wantSCW)
			if tc.wantPruned {
				require.ErrorIs(t, err, sql.ErrNoRows)
			} else {
				require.NoError(t, err)
				require.True(t, b2.Valid)
				require.True(t, wasabi.Valid)
				require.False(t, scw.Valid)
				require.Equal(t, tc.wantSCW, wantSCW)

				_, err = db.Exec(`UPDATE object_copies SET last_attempt = 0 WHERE object_key = $1`, objectKey)
				require.NoError(t, err)
			}
			require.ErrorIs(t, c.tryReplicate(), sql.ErrNoRows)

			actualLocations, err := c.ObjectRepo.GetDataCentersForObject(objectKey)
			require.NoError(t, err)
			expectedLocations := make([]string, 0, len(tc.wantCopies))
			for _, provider := range tc.wantCopies {
				expectedLocations = append(expectedLocations, replicationTestDCs[provider])
			}
			require.ElementsMatch(t, expectedLocations, actualLocations)

			mu.Lock()
			actualRequests := slices.Clone(requests)
			mu.Unlock()
			require.Equal(t, tc.wantRequests, actualRequests)

			files, err := os.ReadDir(c.tempStorage)
			require.NoError(t, err)
			require.Empty(t, files)
		})
	}
}

type countingRoundTripper struct {
	base  http.RoundTripper
	calls *atomic.Int32
}

func (c countingRoundTripper) RoundTrip(r *http.Request) (*http.Response, error) {
	c.calls.Add(1)
	return c.base.RoundTrip(r)
}

func TestReplicationDownloadUsesConfiguredClient(t *testing.T) {
	var newConns atomic.Int32
	var reqCount atomic.Int32
	server := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		n := reqCount.Add(1)
		if n == 1 {
			w.WriteHeader(http.StatusInternalServerError)
			_, _ = io.WriteString(w, "temporary failure")
			return
		}
		_, _ = io.WriteString(w, "encrypted")
	}))
	server.Config.ConnState = func(_ net.Conn, state http.ConnState) {
		if state == http.StateNew {
			newConns.Add(1)
		}
	}
	server.Start()
	t.Cleanup(server.Close)

	c := newReplicationTestController(t, server.URL, "wasabi", true, false)
	httpClient := c.S3Config.HTTPClient()
	require.NotNil(t, httpClient)

	var roundTripCalls atomic.Int32
	origTransport := httpClient.Transport
	httpClient.Transport = countingRoundTripper{
		base:  origTransport,
		calls: &roundTripCalls,
	}
	t.Cleanup(func() {
		httpClient.Transport = origTransport
	})

	file, err := os.CreateTemp(c.tempStorage, "download")
	require.NoError(t, err)
	t.Cleanup(func() { _ = file.Close() })

	_, err = c.downloadFromSource("1/object", file, c.wasabiDest)
	require.Error(t, err)

	require.NoError(t, file.Truncate(0))
	_, err = file.Seek(0, io.SeekStart)
	require.NoError(t, err)

	n, err := c.downloadFromSource("1/object", file, c.wasabiDest)
	require.NoError(t, err)
	require.EqualValues(t, len("encrypted"), n)
	require.EqualValues(t, 2, roundTripCalls.Load())
	require.EqualValues(t, 1, newConns.Load())
}

func TestReplicationDownloadBoundsStalledErrorDrain(t *testing.T) {
	origTimeout := replicationErrorDrainTimeout
	replicationErrorDrainTimeout = 50 * time.Millisecond
	t.Cleanup(func() {
		replicationErrorDrainTimeout = origTimeout
	})

	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusInternalServerError)
		if f, ok := w.(http.Flusher); ok {
			f.Flush()
		}
		<-r.Context().Done()
	}))
	t.Cleanup(server.Close)

	c := newReplicationTestController(t, server.URL, "wasabi", true, false)
	file, err := os.CreateTemp(c.tempStorage, "download-stalled-error")
	require.NoError(t, err)
	t.Cleanup(func() { _ = file.Close() })

	start := time.Now()
	_, err = c.downloadFromSource("1/object", file, c.wasabiDest)
	elapsed := time.Since(start)

	require.ErrorContains(t, err, "500")
	require.Less(t, elapsed, time.Second)
}

func TestShouldSleepAfterReplicationError(t *testing.T) {
	scwErr := &scalewayOnlyError{err: errors.New("scaleway 500")}
	require.False(t, shouldSleepAfterReplicationError(nil))
	require.False(t, shouldSleepAfterReplicationError(scwErr))
	require.False(t, shouldSleepAfterReplicationError(fmt.Errorf("wrapped: %w", scwErr)))
	require.True(t, shouldSleepAfterReplicationError(sql.ErrNoRows))
	require.True(t, shouldSleepAfterReplicationError(errors.New("b2 error")))
	require.True(t, shouldSleepAfterReplicationError(errors.Join(errors.New("b2 error"), errors.New("scaleway 500"))))
	require.Equal(t, "size of the uploaded file", (&scalewayOnlyError{err: errors.New("size of the uploaded file")}).Error())
}
