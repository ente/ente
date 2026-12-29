package public

import (
	"errors"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/internal/testutil"
	"github.com/ente/museum/pkg/repo"
	"github.com/gin-gonic/gin"
	"github.com/stretchr/testify/require"
)

func TestPublicActorAndModeratorEnforceStorageAppScope(t *testing.T) {
	testutil.WithServerRoot(t)
	db := testutil.RequireTestDB(t)
	testutil.ResetTables(t, db)
	t.Cleanup(func() { testutil.ResetTables(t, db) })
	gin.SetMode(gin.TestMode)

	userID := testutil.InsertUser(t, db, testutil.UserFixture{
		Email:        "public-actor-scope@example.com",
		CreationTime: 1,
	})
	userAuthRepo := &repo.UserAuthRepository{DB: db}
	photosToken := "public-actor-photos-token"
	lockerToken := "public-actor-locker-token"
	spaceToken := "public-actor-space-token"
	authToken := "public-actor-auth-token"
	require.NoError(t, userAuthRepo.AddToken(userID, ente.Photos, photosToken, "127.0.0.1", "test"))
	require.NoError(t, userAuthRepo.AddToken(userID, ente.Locker, lockerToken, "127.0.0.1", "test"))
	require.NoError(t, userAuthRepo.AddToken(userID, ente.Space, spaceToken, "127.0.0.1", "test"))
	require.NoError(t, userAuthRepo.AddToken(userID, ente.Auth, authToken, "127.0.0.1", "test"))

	commentsCtrl := &CommentsController{UserAuthRepo: userAuthRepo}
	cases := []struct {
		name          string
		token         string
		clientPackage string
		wantErr       error
	}{
		{name: "photos", token: photosToken, clientPackage: "io.ente.photos"},
		{name: "locker", token: lockerToken, clientPackage: "io.ente.locker"},
		{name: "space", token: spaceToken, clientPackage: "io.ente.space", wantErr: ente.ErrPermissionDenied},
		{name: "space web", token: spaceToken, clientPackage: "io.ente.space.web", wantErr: ente.ErrPermissionDenied},
		{name: "auth", token: authToken, clientPackage: "io.ente.auth", wantErr: ente.ErrPermissionDenied},
		{name: "space token as photos", token: spaceToken, clientPackage: "io.ente.photos", wantErr: ente.ErrAuthenticationRequired},
		{name: "space token without client package", token: spaceToken, wantErr: ente.ErrAuthenticationRequired},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			ctx, _ := gin.CreateTestContext(httptest.NewRecorder())
			ctx.Request = httptest.NewRequest(http.MethodPost, "/public-collection/comments", nil)
			ctx.Request.Header.Set("X-Auth-Token", tc.token)
			if tc.clientPackage != "" {
				ctx.Request.Header.Set("X-Client-Package", tc.clientPackage)
			}

			actor, err := resolvePublicActor(ctx, userAuthRepo, nil, nil, "", true)
			moderator, modErr := commentsCtrl.resolveModeratorActor(ctx)
			if tc.wantErr != nil {
				require.True(t, errors.Is(err, tc.wantErr), "resolvePublicActor err = %v, want %v", err, tc.wantErr)
				require.True(t, errors.Is(modErr, tc.wantErr), "resolveModeratorActor err = %v, want %v", modErr, tc.wantErr)
				require.Nil(t, moderator)
				return
			}
			require.NoError(t, err)
			require.NotNil(t, actor.UserID)
			require.Equal(t, userID, *actor.UserID)
			require.NoError(t, modErr)
			require.NotNil(t, moderator)
			require.NotNil(t, moderator.UserID)
			require.Equal(t, userID, *moderator.UserID)
		})
	}
}
