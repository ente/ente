package middleware

import (
	"fmt"
	"net/http"
	"strings"
	"sync/atomic"
	"time"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/pkg/controller/discord"
	util "github.com/ente/museum/pkg/utils"
	"github.com/ente/museum/pkg/utils/auth"
	"github.com/ente/museum/pkg/utils/config"
	"github.com/ente/museum/pkg/utils/network"

	"github.com/gin-contrib/requestid"
	"github.com/gin-gonic/gin"
	"github.com/prometheus/client_golang/prometheus"
	"github.com/prometheus/client_golang/prometheus/promauto"
	log "github.com/sirupsen/logrus"
	"github.com/ulule/limiter/v3"
)

type rateLimitScope string

const (
	rateLimitScopeIP             rateLimitScope = "ip"
	rateLimitScopeCollection     rateLimitScope = "collection"
	rateLimitScopeUser           rateLimitScope = "user"
	rateLimitScopeAdmin          rateLimitScope = "admin"
	rateLimitScopeRouteGlobal    rateLimitScope = "route_global"
	rateLimitScopeProcessGlobal  rateLimitScope = "process_global"
	processGlobalRateLimitURL                   = "all"
	processThumbnailRateLimitURL                = "thumbnails"
)

var rateLimitRejections = promauto.NewCounterVec(prometheus.CounterOpts{
	Name: "museum_rate_limit_rejections_total",
	Help: "The number of requests rejected by Museum rate limiters",
}, []string{"scope", "method", "url"})

type RateLimitMiddleware struct {
	count              int64
	thumbnailCount     int64
	limit              int64
	thumbnailLimit     int64
	reset              time.Duration
	ticker             *time.Ticker
	limit10ReqPerMin   *limiter.Limiter
	limit20ReqPerMin   *limiter.Limiter
	limit60ReqPerMin   *limiter.Limiter
	limit120ReqPerHour *limiter.Limiter
	limit200ReqPerMin  *limiter.Limiter
	limit250ReqPerMin  *limiter.Limiter
	limit300ReqPerMin  *limiter.Limiter
	limit500ReqPerMin  *limiter.Limiter
	limit800ReqPerMin  *limiter.Limiter
	limit700ReqPerSec  *limiter.Limiter
	limit10ReqPerHour  *limiter.Limiter
	limit60ReqPerHour  *limiter.Limiter
	discordCtrl        *discord.DiscordController
	disabled           bool
}

func NewRateLimitMiddleware(discordCtrl *discord.DiscordController, limit, thumbnailLimit int64, reset time.Duration) *RateLimitMiddleware {
	rl := &RateLimitMiddleware{
		limit10ReqPerMin:   util.NewRateLimiter("10-M"),
		limit20ReqPerMin:   util.NewRateLimiter("20-M"),
		limit60ReqPerMin:   util.NewRateLimiter("60-M"),
		limit120ReqPerHour: util.NewRateLimiter("120-H"),
		limit200ReqPerMin:  util.NewRateLimiter("200-M"),
		limit250ReqPerMin:  util.NewRateLimiter("250-M"),
		limit300ReqPerMin:  util.NewRateLimiter("300-M"),
		limit500ReqPerMin:  util.NewRateLimiter("500-M"),
		limit800ReqPerMin:  util.NewRateLimiter("800-M"),
		limit700ReqPerSec:  util.NewRateLimiter("700-S"),
		limit10ReqPerHour:  util.NewRateLimiter("10-H"),
		limit60ReqPerHour:  util.NewRateLimiter("60-H"),
		discordCtrl:        discordCtrl,
		disabled:           config.IsRateLimitDisabled(),
		limit:              limit,
		thumbnailLimit:     thumbnailLimit,
		reset:              reset,
		ticker:             time.NewTicker(reset),
	}
	go func() {
		for range rl.ticker.C {
			atomic.StoreInt64(&rl.count, 0)
			atomic.StoreInt64(&rl.thumbnailCount, 0)
		}
	}()
	return rl
}

func (r *RateLimitMiddleware) Stop() {
	r.ticker.Stop()
}

func (r *RateLimitMiddleware) GlobalRateLimiter() gin.HandlerFunc {
	return func(c *gin.Context) {
		if r.disabled {
			c.Next()
			return
		}
		counter, limit := &r.count, r.limit
		metricURL, name := processGlobalRateLimitURL, "Global"
		if c.Request.Method == http.MethodGet && isThumbnailReadURLPath(c.FullPath()) {
			counter, limit = &r.thumbnailCount, r.thumbnailLimit
			metricURL, name = processThumbnailRateLimitURL, "Thumbnail"
		}
		count := atomic.AddInt64(counter, 1)
		if count > limit {
			recordRateLimitRejection(rateLimitScopeProcessGlobal, c.Request.Method, metricURL)
			if count%100 == 0 {
				go r.discordCtrl.NotifyPotentialAbuse(fmt.Sprintf("%s ratelimit (%d) breached %d", name, limit, count))
			}
			c.AbortWithStatusJSON(http.StatusTooManyRequests, gin.H{"error": "Rate limit breached, try later"})
			return
		}
		c.Next()
	}
}

func isThumbnailReadURLPath(reqPath string) bool {
	switch reqPath {
	case "/files/preview/:fileID", "/files/preview/v2/:fileID", "/files/thumbnail/v3/:fileID",
		"/public-collection/files/preview/:fileID", "/public-collection/files/thumbnail/v3/:fileID",
		"/public-memory/files/preview/:fileID", "/public-memory/files/thumbnail/v3/:fileID",
		"/cast/files/preview/:fileID", "/cast/files/thumbnail/v3/:fileID",
		"/photobook/files/thumbnail/v3/:fileID",
		"/file-link/thumbnail", "/file-link/thumbnail/v3":
		return true
	default:
		return false
	}
}

func (r *RateLimitMiddleware) APIRateLimitMiddleware(urlSanitizer func(_ *gin.Context) string) gin.HandlerFunc {
	return func(c *gin.Context) {
		requestPath := urlSanitizer(c)

		if globalRateLimiter := r.getGlobalLimiter(requestPath, c.Request.Method); globalRateLimiter != nil {
			if r.isRateLimited(c, globalRateLimiter, globalRateLimitKey(requestPath), requestPath, rateLimitScopeRouteGlobal, fmt.Sprintf("🌍 Global rate limit: %s", requestPath)) {
				return
			}
		}

		rateLimiter := r.getLimiter(requestPath, c.Request.Method)
		if rateLimiter != nil {
			key, scope := r.getRateLimitKey(c, requestPath)
			if r.isRateLimited(c, rateLimiter, key, requestPath, scope, fmt.Sprintf("🌐 IP rate limit: %s", requestPath)) {
				return
			}
		}
		c.Next()
	}
}

func (r *RateLimitMiddleware) APIRateLimitForUserMiddleware(urlSanitizer func(_ *gin.Context) string) gin.HandlerFunc {
	return func(c *gin.Context) {
		requestPath := urlSanitizer(c)
		if globalRateLimiter := r.getGlobalLimiter(requestPath, c.Request.Method); globalRateLimiter != nil {
			if r.isRateLimited(c, globalRateLimiter, globalRateLimitKey(requestPath), requestPath, rateLimitScopeRouteGlobal, fmt.Sprintf("🌍 Global rate limit: %s", requestPath)) {
				return
			}
		}

		rateLimiter := r.getLimiter(requestPath, c.Request.Method)
		if rateLimiter != nil {
			userID := auth.GetUserID(c.Request.Header)
			if userID == 0 {
				log.Error("userID must be present in request header for applying rate-limit")
				return
			}
			if r.isRateLimited(c, rateLimiter, fmt.Sprintf("%d-%s", userID, requestPath), requestPath, rateLimitScopeUser, fmt.Sprintf("👤 User rate limit: %s user=%d", requestPath, userID)) {
				return
			}
		}
		c.Next()
	}
}

func (r *RateLimitMiddleware) isRateLimited(c *gin.Context, rateLimiter *limiter.Limiter, key string, requestPath string, scope rateLimitScope, message string) bool {
	if r.disabled {
		return false
	}
	limitContext, err := rateLimiter.Get(c, key)
	if err != nil {
		log.Error("Failed to check rate limit", err)
		return false
	}
	if !limitContext.Reached {
		return false
	}
	recordRateLimitRejection(scope, c.Request.Method, requestPath)
	if shouldNotifyPotentialAbuse(scope, requestPath) {
		go r.discordCtrl.NotifyPotentialAbuse(message)
	}
	log.WithFields(log.Fields{
		"rate_limit_scope": scope,
		"req_id":           requestid.Get(c),
		"req_method":       c.Request.Method,
		"req_uri":          requestPath,
	}).Error("Rate limit breached")
	c.AbortWithStatusJSON(http.StatusTooManyRequests, gin.H{"error": "Rate limit breached, try later"})
	return true
}

func shouldNotifyPotentialAbuse(scope rateLimitScope, requestPath string) bool {
	return scope != rateLimitScopeIP || requestPath != "/users/srp/attributes"
}

func recordRateLimitRejection(scope rateLimitScope, method string, requestPath string) {
	rateLimitRejections.WithLabelValues(string(scope), method, requestPath).Inc()
}

func (r *RateLimitMiddleware) getGlobalLimiter(reqPath string, reqMethod string) *limiter.Limiter {
	if isEventURLPath(reqPath) {
		return r.limit120ReqPerHour
	}
	if reqPath == "/paste/create" || reqPath == "/paste/guard" || reqPath == "/paste/consume" {
		return r.limit300ReqPerMin
	}
	return nil
}

func globalRateLimitKey(reqPath string) string {
	if isEventURLPath(reqPath) {
		return "/events"
	}
	return reqPath
}

func (r *RateLimitMiddleware) getRateLimitKey(c *gin.Context, reqPath string) (string, rateLimitScope) {
	if !isPublicCollectionUploadPath(reqPath) {
		return fmt.Sprintf("%s-%s", network.GetClientIP(c), reqPath), rateLimitScopeIP
	}
	value, ok := c.Get(auth.PublicAccessKey)
	if !ok {
		log.WithField("path", reqPath).Warn("public access context missing for collection scoped rate limit")
		return fmt.Sprintf("%s-%s", network.GetClientIP(c), reqPath), rateLimitScopeIP
	}
	accessContext, ok := value.(ente.PublicAccessContext)
	if !ok {
		log.WithField("path", reqPath).Warn("invalid public access context for collection scoped rate limit")
		return fmt.Sprintf("%s-%s", network.GetClientIP(c), reqPath), rateLimitScopeIP
	}
	return fmt.Sprintf("collection:%d-%s", accessContext.CollectionID, reqPath), rateLimitScopeCollection
}

func isPublicCollectionUploadPath(reqPath string) bool {
	return reqPath == "/public-collection/upload-url" ||
		reqPath == "/public-collection/multipart-upload-url" ||
		reqPath == "/public-collection/file"
}

func isAuthenticatedUploadURLPath(reqPath string) bool {
	return reqPath == "/files/upload-urls" ||
		reqPath == "/files/upload-url" ||
		reqPath == "/files/multipart-upload-urls" ||
		reqPath == "/files/multipart-upload-url"
}

func isEventURLPath(reqPath string) bool {
	return reqPath == "/events" ||
		reqPath == "/events/user"
}

func isSpaceViewerReadURLPath(reqPath string) bool {
	return reqPath == "/spaces/:spaceID/profile" ||
		reqPath == "/spaces/:spaceID/posts" ||
		reqPath == "/spaces/:spaceID/posts/:postID" ||
		reqPath == "/spaces/:spaceID/versions"
}

func (r *RateLimitMiddleware) getLimiter(reqPath string, reqMethod string) *limiter.Limiter {
	if strings.HasPrefix(reqPath, "/files/preview/") ||
		strings.HasPrefix(reqPath, "/files/thumbnail/") {
		return r.limit700ReqPerSec
	}
	if reqPath == "/space/public/by-slug/:spaceSlug" ||
		reqPath == "/space/public/slug-availability/:spaceSlug" ||
		reqPath == "/space/public/by-slug/:spaceSlug/link/bootstrap" ||
		reqPath == "/space/public/by-slug/:spaceSlug/link/profile" ||
		reqPath == "/space/public/by-slug/:spaceSlug/link/posts" ||
		reqPath == "/space/public/by-slug/:spaceSlug/link/versions" {
		return r.limit200ReqPerMin
	}
	if reqPath == "/space/public/by-slug/:spaceSlug/link/assets/redirect" {
		return r.limit500ReqPerMin
	}
	if reqPath == "/space/public/by-slug/:spaceSlug/link/push/subscription" &&
		reqMethod == http.MethodPut {
		return r.limit10ReqPerMin
	}
	if reqPath == "/spaces/:spaceID/uploads/presign" && reqMethod == http.MethodPost {
		return r.limit60ReqPerMin
	}
	if reqPath == "/spaces/:spaceID/assets/redirect" && reqMethod == http.MethodGet {
		return r.limit500ReqPerMin
	}
	if reqPath == "/spaces/:spaceID/conversations" && reqMethod == http.MethodGet {
		return r.limit60ReqPerMin
	}
	if reqPath == "/spaces/:spaceID/feed" && reqMethod == http.MethodGet {
		return r.limit60ReqPerMin
	}
	if reqMethod == http.MethodGet && isSpaceViewerReadURLPath(reqPath) {
		return r.limit200ReqPerMin
	}
	if strings.HasPrefix(reqPath, "/spaces/") &&
		(reqMethod == http.MethodPost || reqMethod == http.MethodPut || reqMethod == http.MethodPatch || reqMethod == http.MethodDelete) {
		return r.limit200ReqPerMin
	}
	if (reqPath == "/account/space" && reqMethod == http.MethodPost) ||
		(reqPath == "/account/space/sessions" && reqMethod == http.MethodPost) ||
		(reqPath == "/account/space/sessions/bootstrap" && reqMethod == http.MethodPost) ||
		(reqPath == "/account/space/sessions/current" && reqMethod == http.MethodDelete) {
		return r.limit10ReqPerMin
	}
	if isAuthenticatedUploadURLPath(reqPath) {
		return r.limit800ReqPerMin
	}
	if reqPath == "/files/data/preview-upload-url" {
		return r.limit20ReqPerMin
	}
	if reqPath == "/files/data/multipart-preview-upload-url" {
		return r.limit10ReqPerMin
	}
	if isPublicCollectionUploadPath(reqPath) {
		return r.limit250ReqPerMin
	}
	if reqPath == "/collections/share/bulk" ||
		reqPath == "/collections/share/batch" ||
		reqPath == "/collections/unshare/bulk" ||
		reqPath == "/collections/share-requests/accept" ||
		reqPath == "/collections/share-requests/decline" {
		return r.limit60ReqPerMin
	}
	if reqPath == "/users/public-key" || reqPath == "/users/public-keys" {
		return r.limit60ReqPerMin
	}
	if reqPath == "/paste/guard" || reqPath == "/paste/consume" {
		return r.limit200ReqPerMin
	}
	if reqPath == "/custom-domain" {
		return r.limit500ReqPerMin
	}
	if reqPath == "/users/ott" ||
		reqPath == "/users/verify-email" ||
		reqPath == "/users/change-email" ||
		reqPath == "/paste/create" ||
		(reqPath == "/photobook/import" && reqMethod == http.MethodPost) ||
		(reqPath == "/photobook/redeem" && reqMethod == http.MethodPost) ||
		reqPath == "/discount/claim" ||
		reqPath == "/public-collection/verify-password" ||
		reqPath == "/file-link/verify-password" ||
		reqPath == "/family/accept-invite" ||
		reqPath == "/users/recover-account/validate" ||
		(reqPath == "/users/recover-account" && reqMethod == http.MethodPost) ||
		reqPath == "/users/srp/attributes" ||
		(reqPath == "/cast/device-info" && reqMethod == "POST") ||
		(reqPath == "/cast/device-info/" && reqMethod == "POST") ||
		reqPath == "/users/srp/create-session" ||
		reqPath == "/users/srp/verify-session" ||
		reqPath == "/family/invite-info/:token" ||
		reqPath == "/family/add-member" ||
		strings.HasPrefix(reqPath, "/users/srp/") ||
		strings.HasPrefix(reqPath, "/users/two-factor/") {
		return r.limit10ReqPerMin
	}
	if reqPath == "/public-collection/anon-identity" {
		return r.limit10ReqPerMin
	}
	if (strings.HasPrefix(reqPath, "/public-collection/comments") ||
		strings.HasPrefix(reqPath, "/public-collection/reactions")) &&
		(reqMethod == http.MethodPost || reqMethod == http.MethodPut || reqMethod == http.MethodDelete) {
		return r.limit200ReqPerMin
	}
	return nil
}
