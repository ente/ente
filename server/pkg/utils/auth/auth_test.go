package auth

import (
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/ente/museum/ente"
	"github.com/gin-gonic/gin"
)

func TestGetApp(t *testing.T) {
	gin.SetMode(gin.TestMode)

	tests := []struct {
		name          string
		clientPackage string
		want          ente.App
	}{
		{name: "auth", clientPackage: "io.ente.auth", want: ente.Auth},
		{name: "auth web", clientPackage: "io.ente.auth.web", want: ente.Auth},
		{name: "locker", clientPackage: "io.ente.locker", want: ente.Locker},
		{name: "space io", clientPackage: "io.ente.space", want: ente.Space},
		{name: "space io web", clientPackage: "io.ente.space.web", want: ente.Space},
		{name: "space com", clientPackage: "com.ente.space", want: ente.Space},
		{name: "space com web", clientPackage: "com.ente.space.web", want: ente.Space},
		{name: "photos", clientPackage: "io.ente.photos", want: ente.Photos},
		{name: "empty", clientPackage: "", want: ente.Photos},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			ctx, _ := gin.CreateTestContext(httptest.NewRecorder())
			ctx.Request = httptest.NewRequest(http.MethodGet, "/", nil)
			if tt.clientPackage != "" {
				ctx.Request.Header.Set("X-Client-Package", tt.clientPackage)
			}

			if got := GetApp(ctx); got != tt.want {
				t.Fatalf("GetApp(%q) = %q, want %q", tt.clientPackage, got, tt.want)
			}
		})
	}
}
