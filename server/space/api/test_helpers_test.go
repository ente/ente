package api

import (
	"context"
	"time"

	"github.com/ente/museum/pkg/middleware"
	baserepo "github.com/ente/museum/pkg/repo"
	spacerepo "github.com/ente/museum/space/repo"
	"github.com/gin-gonic/gin"
	"github.com/patrickmn/go-cache"
)

func testSpaceBytes(value string) []byte {
	return []byte(value)
}

func testCreateSpace(ctx context.Context, module *spacerepo.Module, ownerID int64, spaceSlug string, rootWrappedSpaceKey string, publicKey string, encryptedSecretKey string, _ string, encryptedProfile string) (*spacerepo.SpaceRecord, error) {
	return module.Spaces.CreateSpace(ctx, ownerID, spaceSlug, testSpaceBytes(rootWrappedSpaceKey), testSpaceBytes(publicKey), testSpaceBytes(encryptedSecretKey), nil, nil, testSpaceBytes(encryptedProfile), "")
}

func testTokenAuthMiddleware(repos *spacerepo.Module) gin.HandlerFunc {
	authMiddleware := &middleware.AuthMiddleware{
		UserAuthRepo: &baserepo.UserAuthRepository{DB: repos.Sessions.DB},
		Cache:        cache.New(time.Minute, time.Minute),
	}
	return authMiddleware.TokenAuthMiddleware(nil)
}

func newTestSpaceRouter(handlers *Handlers, repos *spacerepo.Module) *gin.Engine {
	router := gin.New()
	private := router.Group("", handlers.RequireSpaceAuth(testTokenAuthMiddleware(repos)))
	Register(private, router.Group(""), handlers)
	return router
}
