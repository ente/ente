package network

import (
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/gin-gonic/gin"
	"github.com/stretchr/testify/require"
)

func newClientIPEngine(t *testing.T, trustedClientIPHeader string) *gin.Engine {
	t.Helper()
	gin.SetMode(gin.TestMode)
	engine := gin.New()
	require.NoError(t, ConfigureTrustedProxies(engine, trustedClientIPHeader))
	engine.GET("/whoami", func(c *gin.Context) {
		c.String(http.StatusOK, c.ClientIP())
	})
	return engine
}

func clientIPFrom(engine *gin.Engine, remoteAddr string, headers map[string]string) string {
	req := httptest.NewRequest(http.MethodGet, "/whoami", nil)
	req.RemoteAddr = remoteAddr
	for name, value := range headers {
		req.Header.Set(name, value)
	}
	rec := httptest.NewRecorder()
	engine.ServeHTTP(rec, req)
	return rec.Body.String()
}

// Without an explicitly trusted header the server must not believe
// client-supplied proxy headers: gin's default (trust all proxies)
// returns the left-most, attacker-chosen X-Forwarded-For entry, which
// would let clients rotate IPs to bypass IP-based rate limits.
func TestConfigureTrustedProxiesDefaultsToRemoteAddr(t *testing.T) {
	engine := newClientIPEngine(t, "")

	// Direct client spoofing X-Forwarded-For / X-Real-IP.
	got := clientIPFrom(engine, "198.51.100.23:44321", map[string]string{
		"X-Forwarded-For": "203.0.113.99",
		"X-Real-IP":       "203.0.113.7",
	})
	require.Equal(t, "198.51.100.23", got)

	// Proxy that appends the real IP: the spoofed left-most entry must
	// still be ignored.
	got = clientIPFrom(engine, "203.0.113.1:443", map[string]string{
		"X-Forwarded-For": "203.0.113.99, 198.51.100.23",
	})
	require.Equal(t, "203.0.113.1", got)
}

func TestConfigureTrustedProxiesHonorsTrustedPlatformHeader(t *testing.T) {
	engine := newClientIPEngine(t, "CF-Connecting-IP")

	got := clientIPFrom(engine, "203.0.113.1:443", map[string]string{
		"CF-Connecting-IP": "198.51.100.23",
		"X-Forwarded-For":  "203.0.113.99",
	})
	require.Equal(t, "198.51.100.23", got)
}
