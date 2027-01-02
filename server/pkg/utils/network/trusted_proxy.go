package network

import (
	"strings"

	"github.com/gin-gonic/gin"
)

// ConfigureTrustedProxies controls which proxy headers gin trusts when
// resolving the client IP (c.ClientIP(), see GetClientIP).
//
// When trustedClientIPHeader is non-empty (for example CF-Connecting-IP
// behind Cloudflare), gin takes the client IP from that header.
//
// When it is empty we fail closed and trust no proxies
// (SetTrustedProxies(nil)), so ClientIP() returns the remote address.
// gin's default instead trusts every proxy, which makes ClientIP()
// return the left-most X-Forwarded-For entry -- a value any client can
// set arbitrarily. All of the server's IP-based rate limits (public
// collection/file-link password verification, OTT sends, SRP, paste,
// cast pairing, space-link auth) key off ClientIP(), so a spoofable
// X-Forwarded-For would let a client rotate IPs at will and bypass
// those limits.
func ConfigureTrustedProxies(engine *gin.Engine, trustedClientIPHeader string) error {
	header := strings.TrimSpace(trustedClientIPHeader)
	if header != "" {
		engine.TrustedPlatform = header
		return nil
	}
	return engine.SetTrustedProxies(nil)
}
