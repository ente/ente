package api

import (
	"database/sql"
	"errors"
	"net/http"
	"strings"
	"time"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/pkg/controller/authsession"
	"github.com/ente/museum/pkg/controller/user"
	"github.com/ente/museum/pkg/utils/auth"
	"github.com/ente/museum/pkg/utils/crypto"
	"github.com/ente/museum/pkg/utils/handler"
	"github.com/gin-gonic/gin"
	"github.com/golang-jwt/jwt/v4"
)

const (
	photobookImport = "photobook-import"
	photobookRead   = "photobook-read"
)

type PhotobookHandler struct {
	UserController *user.UserController
}

type photobookClaims struct {
	jwt.RegisteredClaims
	SessionTokenHash   []byte                 `json:"sessionTokenHash"`
	CollectionID       int64                  `json:"collectionID"`
	SharedAt           int64                  `json:"sharedAt,omitempty"`
	WrappedKey         *ente.EncryptionResult `json:"wrappedKey,omitempty"`
	KeyDecryptionNonce string                 `json:"keyDecryptionNonce,omitempty"`
}

func (h *PhotobookHandler) sign(claims *photobookClaims, audience string, lifetime time.Duration) (string, error) {
	claims.Audience = jwt.ClaimStrings{audience}
	claims.ExpiresAt = jwt.NewNumericDate(time.Now().Add(lifetime))
	return jwt.NewWithClaims(jwt.SigningMethodHS256, claims).SignedString(h.UserController.JwtSecret)
}

func (h *PhotobookHandler) CreateImport(c *gin.Context) {
	var request ente.PhotobookImport
	if err := handler.BindJSON(c, &request); err != nil {
		handler.Error(c, err)
		return
	}
	app, _ := auth.GetAuthenticatedApp(c)
	if app != ente.Photos {
		handler.Error(c, ente.ErrPermissionDenied)
		return
	}
	userID := auth.GetUserID(c.Request.Header)
	sharedAt, err := h.UserController.CollectionRepo.PhotobookShareTime(c, request.CollectionID, userID)
	if err != nil {
		handler.Error(c, err)
		return
	}
	wrapped, err := crypto.Encrypt(request.EncryptedKey, h.UserController.SecretEncryptionKey)
	if err != nil {
		handler.Error(c, err)
		return
	}
	sessionHash := auth.HashToken(auth.GetToken(c))
	code, err := h.sign(&photobookClaims{
		SessionTokenHash:   sessionHash[:],
		CollectionID:       request.CollectionID,
		SharedAt:           sharedAt,
		WrappedKey:         &wrapped,
		KeyDecryptionNonce: request.KeyDecryptionNonce,
	}, photobookImport, 2*time.Minute)
	if err != nil {
		handler.Error(c, err)
		return
	}
	c.Header("Cache-Control", "no-store")
	c.JSON(http.StatusOK, gin.H{"code": code})
}

func (h *PhotobookHandler) RedeemImport(c *gin.Context) {
	var request struct {
		Code string `json:"code" binding:"required"`
	}
	if err := handler.BindJSON(c, &request); err != nil {
		handler.Error(c, err)
		return
	}
	claims := h.authenticate(c, request.Code, photobookImport, http.StatusGone)
	if claims == nil {
		return
	}
	wrapped := claims.WrappedKey
	encryptedKey, err := crypto.Decrypt(wrapped.Cipher, h.UserController.SecretEncryptionKey, wrapped.Nonce)
	if err != nil {
		handler.Error(c, err)
		return
	}
	access := &photobookClaims{
		SessionTokenHash: claims.SessionTokenHash,
		CollectionID:     claims.CollectionID,
		SharedAt:         claims.SharedAt,
	}
	token, err := h.sign(access, photobookRead, 7*24*time.Hour)
	if err != nil {
		handler.Error(c, err)
		return
	}
	c.Header("Cache-Control", "no-store")
	c.JSON(http.StatusOK, ente.PhotobookAccess{
		AccessToken:        ente.PhotobookTokenPrefix + token,
		ExpiresAt:          access.ExpiresAt.UnixMicro(),
		EncryptedKey:       encryptedKey,
		KeyDecryptionNonce: claims.KeyDecryptionNonce,
	})
}

func (h *PhotobookHandler) authenticate(c *gin.Context, raw, audience string, invalidStatus int) *photobookClaims {
	var claims photobookClaims
	_, err := jwt.ParseWithClaims(raw, &claims, func(*jwt.Token) (any, error) {
		return h.UserController.JwtSecret, nil
	}, jwt.WithValidMethods([]string{jwt.SigningMethodHS256.Alg()}))
	if err != nil || !claims.VerifyAudience(audience, true) || claims.ExpiresAt == nil ||
		(audience == photobookImport && claims.WrappedKey == nil) {
		c.AbortWithStatus(invalidStatus)
		return nil
	}
	userID, expired, _, err := authsession.Authenticate(h.UserController.UserAuthRepo, h.UserController.Cache, claims.SessionTokenHash, ente.Photos)
	if errors.Is(err, sql.ErrNoRows) || expired {
		c.AbortWithStatus(invalidStatus)
		return nil
	}
	if err != nil {
		handler.Error(c, err)
		return nil
	}
	sharedAt, err := h.UserController.CollectionRepo.PhotobookShareTime(c, claims.CollectionID, userID)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		handler.Error(c, err)
		return nil
	}
	if err != nil || sharedAt != claims.SharedAt {
		c.AbortWithStatus(invalidStatus)
		return nil
	}
	return &claims
}

func (h *PhotobookHandler) AuthenticateAlbumRead(c *gin.Context) {
	token, ok := strings.CutPrefix(c.GetHeader("X-Auth-Access-Token"), ente.PhotobookTokenPrefix)
	if !ok {
		c.AbortWithStatus(http.StatusUnauthorized)
		return
	}
	claims := h.authenticate(c, token, photobookRead, http.StatusUnauthorized)
	if claims == nil {
		return
	}
	c.Set(auth.PublicAccessKey, ente.PublicAccessContext{CollectionID: claims.CollectionID})
	c.Header("Cache-Control", "no-store")
	c.Next()
}
