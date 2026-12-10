package public

import (
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/pkg/repo/public"
	"github.com/gin-gonic/gin"
	"github.com/stretchr/testify/require"
)

func TestDisabledFileLinkCarriesNoKeyForUpdatedApps(t *testing.T) {
	key := "classical copy"
	controller := &FileLinkController{FileLinkRepo: &public.FileLinkRepository{}}
	for _, marker := range []string{"", "?pq=true"} {
		ctx, _ := gin.CreateTestContext(httptest.NewRecorder())
		ctx.Request = httptest.NewRequest(http.MethodGet, "/files/share-urls/"+marker, nil)
		link, err := controller.mapRowToFileUrl(ctx, &ente.FileLinkRow{IsDisabled: true, EncryptedShareKey: &key}, nil)
		require.NoError(t, err)
		require.Equal(t, marker == "", link.EncryptedShareKey != nil)
	}
}
