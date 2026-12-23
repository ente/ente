package middleware

import (
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/pkg/controller/discord"
	"github.com/ente/museum/pkg/utils/auth"
	"github.com/gin-gonic/gin"
	"github.com/prometheus/client_golang/prometheus/testutil"
	"github.com/stretchr/testify/require"
)

func TestRecordRateLimitRejection(t *testing.T) {
	counter := rateLimitRejections.WithLabelValues(
		string(rateLimitScopeIP),
		http.MethodGet,
		"/test/rate-limit",
	)
	before := testutil.ToFloat64(counter)

	recordRateLimitRejection(rateLimitScopeIP, http.MethodGet, "/test/rate-limit")

	after := testutil.ToFloat64(counter)
	if after != before+1 {
		t.Fatalf("rate limit rejection counter = %v, want %v", after, before+1)
	}
}

func TestShouldNotifyPotentialAbuse(t *testing.T) {
	tests := []struct {
		scope rateLimitScope
		path  string
		want  bool
	}{
		{rateLimitScopeIP, "/users/srp/attributes", false},
		{rateLimitScopeIP, "/users/srp/create-session", true},
		{rateLimitScopeRouteGlobal, "/users/srp/attributes", true},
	}
	for _, tt := range tests {
		if got := shouldNotifyPotentialAbuse(tt.scope, tt.path); got != tt.want {
			t.Errorf("shouldNotifyPotentialAbuse(%q, %q) = %t, want %t", tt.scope, tt.path, got, tt.want)
		}
	}
}

func TestRateLimitScopeLabels(t *testing.T) {
	tests := []struct {
		scope rateLimitScope
		want  string
	}{
		{scope: rateLimitScopeIP, want: "ip"},
		{scope: rateLimitScopeCollection, want: "collection"},
		{scope: rateLimitScopeUser, want: "user"},
		{scope: rateLimitScopeRouteGlobal, want: "route_global"},
		{scope: rateLimitScopeProcessGlobal, want: "process_global"},
	}

	for _, tt := range tests {
		if got := string(tt.scope); got != tt.want {
			t.Errorf("rate limit scope label = %q, want %q", got, tt.want)
		}
	}
}

func TestGetRateLimitKeyReturnsScopeForSelectedKey(t *testing.T) {
	gin.SetMode(gin.TestMode)
	rateLimiter := &RateLimitMiddleware{}
	check := func(path string, publicContext any, wantKey string, wantScope rateLimitScope) {
		t.Helper()
		context, _ := gin.CreateTestContext(httptest.NewRecorder())
		context.Request = httptest.NewRequest(http.MethodPost, path, nil)
		context.Request.RemoteAddr = "198.51.100.1:1234"
		if publicContext != nil {
			context.Set(auth.PublicAccessKey, publicContext)
		}
		gotKey, gotScope := rateLimiter.getRateLimitKey(context, path)
		if gotKey != wantKey || gotScope != wantScope {
			t.Errorf("getRateLimitKey(%q) = (%q, %q), want (%q, %q)", path, gotKey, gotScope, wantKey, wantScope)
		}
	}

	check("/users/srp/attributes", nil, "198.51.100.1-/users/srp/attributes", rateLimitScopeIP)
	check("/public-collection/upload-url", ente.PublicAccessContext{CollectionID: 42}, "collection:42-/public-collection/upload-url", rateLimitScopeCollection)
	check("/public-collection/upload-url", nil, "198.51.100.1-/public-collection/upload-url", rateLimitScopeIP)
	check("/public-collection/file", ente.PublicAccessContext{CollectionID: 42}, "collection:42-/public-collection/file", rateLimitScopeCollection)
	check("/public-collection/file", nil, "198.51.100.1-/public-collection/file", rateLimitScopeIP)
}

func TestPublicCollectionFileRateLimitMatchesUploadLimit(t *testing.T) {
	rateLimiter := NewRateLimitMiddleware(nil, 1000, 1000, time.Minute)
	t.Cleanup(rateLimiter.Stop)

	fileLimiter := rateLimiter.getLimiter("/public-collection/file", http.MethodPost)
	if fileLimiter != rateLimiter.limit250ReqPerMin {
		t.Fatalf("getLimiter(/public-collection/file) != limit250ReqPerMin")
	}

	for _, path := range []string{"/public-collection/upload-url", "/public-collection/multipart-upload-url"} {
		uploadLimiter := rateLimiter.getLimiter(path, http.MethodPost)
		if fileLimiter.Rate.Limit != uploadLimiter.Rate.Limit || fileLimiter.Rate.Period != uploadLimiter.Rate.Period {
			t.Fatalf("file limiter (%d/%v) != %s limiter (%d/%v)", fileLimiter.Rate.Limit, fileLimiter.Rate.Period, path, uploadLimiter.Rate.Limit, uploadLimiter.Rate.Period)
		}
	}
}

func TestCollectionShareRequestRateLimits(t *testing.T) {
	gin.SetMode(gin.TestMode)
	rl := NewRateLimitMiddleware(discord.NewDiscordController(nil, "test", "test"), 1000, 1000, time.Minute)
	t.Cleanup(rl.Stop)
	router := gin.New()
	router.Use(rl.APIRateLimitForUserMiddleware((*gin.Context).FullPath))
	for _, path := range []string{"/collections/share-requests/accept", "/collections/share-requests/decline"} {
		router.POST(path, func(c *gin.Context) { c.Status(http.StatusNoContent) })
		post := func(userID string) int {
			req := httptest.NewRequest(http.MethodPost, path, nil)
			req.Header.Set("X-Auth-User-ID", userID)
			w := httptest.NewRecorder()
			router.ServeHTTP(w, req)
			return w.Code
		}
		for range 60 {
			require.Equal(t, http.StatusNoContent, post("1"), path)
		}
		require.Equal(t, http.StatusTooManyRequests, post("1"), path)
		require.Equal(t, http.StatusNoContent, post("2"), path)
	}
}

func TestPhotobookRateLimits(t *testing.T) {
	gin.SetMode(gin.TestMode)
	rl := NewRateLimitMiddleware(discord.NewDiscordController(nil, "test", "test"), 1000, 1000, time.Minute)
	t.Cleanup(rl.Stop)
	router := gin.New()
	ok := func(c *gin.Context) { c.Status(http.StatusNoContent) }
	router.POST("/photobook/import", rl.APIRateLimitForUserMiddleware((*gin.Context).FullPath), ok)
	router.POST("/photobook/redeem", rl.APIRateLimitMiddleware((*gin.Context).FullPath), ok)

	post := func(path, ip, userID string) int {
		req := httptest.NewRequest(http.MethodPost, path, nil)
		req.RemoteAddr = ip + ":1234"
		req.Header.Set("X-Auth-User-ID", userID)
		w := httptest.NewRecorder()
		router.ServeHTTP(w, req)
		return w.Code
	}
	for range 10 {
		require.Equal(t, http.StatusNoContent, post("/photobook/import", "198.51.100.1", "1"))
		require.Equal(t, http.StatusNoContent, post("/photobook/redeem", "198.51.100.1", ""))
	}
	require.Equal(t, http.StatusTooManyRequests, post("/photobook/import", "198.51.100.2", "1"))
	require.Equal(t, http.StatusNoContent, post("/photobook/import", "198.51.100.1", "2"))
	require.Equal(t, http.StatusTooManyRequests, post("/photobook/redeem", "198.51.100.1", ""))
	require.Equal(t, http.StatusNoContent, post("/photobook/redeem", "198.51.100.2", ""))
}

func TestPublicCollectionFileRateLimitEnforcesPerCollection(t *testing.T) {
	gin.SetMode(gin.TestMode)
	rateLimiter := NewRateLimitMiddleware(discord.NewDiscordController(nil, "test", "test"), 1000, 1000, time.Minute)
	t.Cleanup(rateLimiter.Stop)

	router := gin.New()
	router.POST("/public-collection/file", func(c *gin.Context) {
		switch c.GetHeader("X-Test-Collection") {
		case "42":
			c.Set(auth.PublicAccessKey, ente.PublicAccessContext{CollectionID: 42})
		case "43":
			c.Set(auth.PublicAccessKey, ente.PublicAccessContext{CollectionID: 43})
		}
		c.Next()
	}, rateLimiter.APIRateLimitMiddleware(func(c *gin.Context) string {
		return c.FullPath()
	}), func(c *gin.Context) {
		c.Status(http.StatusNoContent)
	})

	send := func(collectionHeader string) int {
		recorder := httptest.NewRecorder()
		req := httptest.NewRequest(http.MethodPost, "/public-collection/file", nil)
		req.RemoteAddr = "198.51.100.1:1234"
		req.Header.Set("X-Test-Collection", collectionHeader)
		router.ServeHTTP(recorder, req)
		return recorder.Code
	}

	for range 250 {
		require.Equal(t, http.StatusNoContent, send("42"))
	}
	require.Equal(t, http.StatusTooManyRequests, send("42"))
	require.Equal(t, http.StatusNoContent, send("43"))
}
