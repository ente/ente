package s3config

import (
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/aws/aws-sdk-go/aws"
	"github.com/aws/aws-sdk-go/service/s3"
	"github.com/ente/museum/internal/testutil"
	"github.com/ente/museum/pkg/utils/config"
	"github.com/spf13/viper"
	"github.com/stretchr/testify/require"
)

type wrappedRoundTripper struct {
	base  http.RoundTripper
	calls *atomic.Int32
}

func (w wrappedRoundTripper) RoundTrip(r *http.Request) (*http.Response, error) {
	w.calls.Add(1)
	return w.base.RoundTrip(r)
}

func TestNewS3ConfigHTTPClient(t *testing.T) {
	viper.Reset()
	t.Cleanup(viper.Reset)
	viper.Set("s3.use_path_style_urls", false)

	cfg := NewS3Config()
	b2Client := cfg.GetS3Client(cfg.GetHotBackblazeDC()).Config.HTTPClient
	wasabiClient := cfg.GetS3Client(cfg.GetHotWasabiDC()).Config.HTTPClient

	require.NotNil(t, b2Client)
	require.NotNil(t, wasabiClient)
	require.Same(t, b2Client, wasabiClient)
	require.Same(t, b2Client, cfg.HTTPClient())
	require.Zero(t, b2Client.Timeout)

	transport, ok := b2Client.Transport.(*http.Transport)
	require.True(t, ok)
	require.Equal(t, 512, transport.MaxIdleConns)
	require.Equal(t, 128, transport.MaxIdleConnsPerHost)
}

func TestNewS3ConfigHTTPClientReusesWrappedDefaultTransport(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Length", "0")
	}))
	t.Cleanup(server.Close)

	var calls atomic.Int32
	oldTransport := http.DefaultTransport
	wrapped := wrappedRoundTripper{
		base:  oldTransport,
		calls: &calls,
	}
	http.DefaultTransport = wrapped
	t.Cleanup(func() {
		http.DefaultTransport = oldTransport
	})

	t.Setenv("AWS_CA_BUNDLE", "")
	viper.Reset()
	t.Cleanup(viper.Reset)
	viper.Set("s3.use_path_style_urls", true)
	viper.Set("s3.b2-eu-cen.key", "test-key")
	viper.Set("s3.b2-eu-cen.secret", "test-secret")
	viper.Set("s3.b2-eu-cen.endpoint", server.URL)
	viper.Set("s3.b2-eu-cen.region", "us-east-1")
	viper.Set("s3.b2-eu-cen.bucket", "test-bucket")

	cfg := NewS3Config()
	require.Nil(t, cfg.HTTPClient().Transport)

	client := cfg.GetS3Client(cfg.GetHotBackblazeDC())
	_, err := client.HeadObject(&s3.HeadObjectInput{
		Bucket: cfg.GetBucket(cfg.GetHotBackblazeDC()),
		Key:    aws.String("test-key"),
	})
	require.NoError(t, err)
	require.EqualValues(t, 1, calls.Load())
}

func TestNewS3ConfigHTTPClientPoolsMoreThanTwoConnsPerHost(t *testing.T) {
	const concurrency = 4

	var newConns atomic.Int32
	var reqCount atomic.Int32
	done := make(chan struct{})
	wave1Arrived := make(chan struct{}, concurrency)
	wave1Release := make(chan struct{})
	wave2Arrived := make(chan struct{}, concurrency)
	wave2Release := make(chan struct{})

	server := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		arrived, release := wave2Arrived, wave2Release
		if reqCount.Add(1) <= concurrency {
			arrived, release = wave1Arrived, wave1Release
		}
		select {
		case arrived <- struct{}{}:
		case <-done:
			return
		case <-r.Context().Done():
			return
		}
		select {
		case <-release:
		case <-done:
			return
		case <-r.Context().Done():
			return
		}
		w.Header().Set("Content-Length", "0")
	}))
	server.Config.ConnState = func(_ net.Conn, state http.ConnState) {
		if state == http.StateNew {
			newConns.Add(1)
		}
	}
	server.Start()
	t.Cleanup(server.Close)
	t.Cleanup(func() {
		close(done)
	})

	viper.Reset()
	t.Cleanup(viper.Reset)
	viper.Set("s3.use_path_style_urls", true)
	viper.Set("s3.b2-eu-cen.key", "test-key")
	viper.Set("s3.b2-eu-cen.secret", "test-secret")
	viper.Set("s3.b2-eu-cen.endpoint", server.URL)
	viper.Set("s3.b2-eu-cen.region", "us-east-1")
	viper.Set("s3.b2-eu-cen.bucket", "test-bucket")

	cfg := NewS3Config()
	client := cfg.GetS3Client(cfg.GetHotBackblazeDC())
	bucket := cfg.GetBucket(cfg.GetHotBackblazeDC())

	runWave := func(arrived <-chan struct{}, release chan struct{}) {
		var wg sync.WaitGroup
		defer wg.Wait()

		var releaseOnce sync.Once
		releaseWave := func() {
			releaseOnce.Do(func() {
				close(release)
			})
		}
		defer releaseWave()

		errs := make(chan error, concurrency)
		for range concurrency {
			wg.Add(1)
			go func() {
				defer wg.Done()
				_, err := client.HeadObject(&s3.HeadObjectInput{
					Bucket: bucket,
					Key:    aws.String("test-key"),
				})
				errs <- err
			}()
		}

		waitTimeout := time.NewTimer(5 * time.Second)
		defer waitTimeout.Stop()

		completed := 0
		for range concurrency {
			select {
			case <-arrived:
			case err := <-errs:
				completed++
				require.NoError(t, err)
				require.FailNow(t, "request completed before reaching server barrier")
			case <-waitTimeout.C:
				require.FailNow(t, "timed out waiting for concurrent requests to reach server")
			}
		}

		releaseWave()
		wg.Wait()
		close(errs)
		for err := range errs {
			require.NoError(t, err)
		}
		require.Zero(t, completed)
	}

	runWave(wave1Arrived, wave1Release)
	runWave(wave2Arrived, wave2Release)

	require.EqualValues(t, concurrency, newConns.Load())
}

func loadIsolatedLocalConfig(t *testing.T) {
	t.Helper()
	testutil.WithServerRoot(t)
	localYAML, err := os.ReadFile(filepath.Join("configurations", "local.yaml"))
	require.NoError(t, err)

	tmpDir := t.TempDir()
	require.NoError(t, os.MkdirAll(filepath.Join(tmpDir, "configurations"), 0o755))
	require.NoError(t, os.WriteFile(filepath.Join(tmpDir, "configurations", "local.yaml"), localYAML, 0o600))

	t.Chdir(tmpDir)
	t.Setenv("ENTE_CREDENTIALS_FILE", "")
	viper.Reset()
	t.Cleanup(viper.Reset)
	require.NoError(t, config.ConfigureViper("local"))
}

func TestColdScalewayConfig(t *testing.T) {
	t.Run("omitted in local config", func(t *testing.T) {
		t.Setenv("ENTE_S3_SCW_EU_FR_V3_BUCKET", "")
		loadIsolatedLocalConfig(t)

		cfg := NewS3Config()
		scwDC := cfg.GetColdScalewayDC()
		require.False(t, cfg.IsColdScalewayActive())
		require.False(t, cfg.IsBucketActive(scwDC))
		require.Equal(t, "", aws.StringValue(cfg.GetBucket(scwDC)))
		require.Nil(t, cfg.GetS3Config(scwDC))
		require.Nil(t, cfg.GetS3Client(scwDC).Client)
		require.False(t, cfg.ShouldDeleteFromDataCenter(scwDC))
		require.True(t, cfg.ShouldDeleteFromDataCenter(cfg.GetHotBackblazeDC()))
		require.True(t, cfg.ShouldDeleteFromDataCenter(cfg.GetHotWasabiDC()))
		require.False(t, cfg.ShouldDeleteFromDataCenter(dcSCWEuropeFranceDeprecated))
		require.False(t, cfg.ShouldDeleteFromDataCenter(dcSCWEuropeFranceLockedDeprecated))
		require.False(t, cfg.ShouldDeleteFromDataCenter(dcWasabiEuropeCentralDeprecated))
	})

	t.Run("empty or whitespace bucket", func(t *testing.T) {
		for _, bucket := range []string{"", "   ", "\t\n"} {
			viper.Reset()
			t.Cleanup(viper.Reset)
			viper.Set("s3.scw-eu-fr-v3.key", "test-key")
			viper.Set("s3.scw-eu-fr-v3.secret", "test-secret")
			viper.Set("s3.scw-eu-fr-v3.endpoint", "https://s3.fr-par.scw.cloud")
			viper.Set("s3.scw-eu-fr-v3.region", "fr-par")
			viper.Set("s3.scw-eu-fr-v3.bucket", bucket)

			cfg := NewS3Config()
			scwDC := cfg.GetColdScalewayDC()
			require.False(t, cfg.IsColdScalewayActive())
			require.False(t, cfg.IsBucketActive(scwDC))
			require.Nil(t, cfg.GetS3Config(scwDC))
			require.Nil(t, cfg.GetS3Client(scwDC).Client)
			require.False(t, cfg.ShouldDeleteFromDataCenter(scwDC))
		}
	})

	t.Run("configured via YAML", func(t *testing.T) {
		viper.Reset()
		t.Cleanup(viper.Reset)
		viper.Set("s3.scw-eu-fr-v3.key", "test-key")
		viper.Set("s3.scw-eu-fr-v3.secret", "test-secret")
		viper.Set("s3.scw-eu-fr-v3.endpoint", "https://s3.fr-par.scw.cloud")
		viper.Set("s3.scw-eu-fr-v3.region", "fr-par")
		viper.Set("s3.scw-eu-fr-v3.bucket", "scw-bucket")

		cfg := NewS3Config()
		scwDC := cfg.GetColdScalewayDC()
		require.True(t, cfg.IsColdScalewayActive())
		require.True(t, cfg.IsBucketActive(scwDC))
		require.Equal(t, "scw-bucket", aws.StringValue(cfg.GetBucket(scwDC)))
		require.NotNil(t, cfg.GetS3Config(scwDC))
		require.NotNil(t, cfg.GetS3Client(scwDC).Client)
		require.True(t, cfg.ShouldDeleteFromDataCenter(scwDC))
	})

	t.Run("configured via env var", func(t *testing.T) {
		t.Setenv("ENTE_S3_SCW_EU_FR_V3_BUCKET", "env-scw-bucket")
		t.Setenv("ENTE_S3_SCW_EU_FR_V3_KEY", "env-key")
		t.Setenv("ENTE_S3_SCW_EU_FR_V3_SECRET", "env-secret")
		t.Setenv("ENTE_S3_SCW_EU_FR_V3_ENDPOINT", "https://s3.fr-par.scw.cloud")
		t.Setenv("ENTE_S3_SCW_EU_FR_V3_REGION", "fr-par")
		loadIsolatedLocalConfig(t)

		cfg := NewS3Config()
		scwDC := cfg.GetColdScalewayDC()
		require.True(t, cfg.IsColdScalewayActive())
		require.True(t, cfg.IsBucketActive(scwDC))
		require.Equal(t, "env-scw-bucket", aws.StringValue(cfg.GetBucket(scwDC)))
		require.NotNil(t, cfg.GetS3Config(scwDC))
		require.NotNil(t, cfg.GetS3Client(scwDC).Client)
		require.True(t, cfg.ShouldDeleteFromDataCenter(scwDC))
	})
}
