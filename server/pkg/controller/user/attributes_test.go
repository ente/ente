package user

import (
	"crypto/rand"
	"encoding/base64"
	"testing"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/internal/testutil"
	"github.com/ente/museum/pkg/repo"
	"github.com/ente/museum/pkg/repo/passkey"
	"github.com/stretchr/testify/require"
	"golang.org/x/crypto/nacl/box"
)

func TestSetAttributesRejectsLowOrderPublicKey(t *testing.T) {
	db := testutil.RequireTestDB(t)
	testutil.ResetTables(t, db)
	t.Cleanup(func() { testutil.ResetTables(t, db) })

	testutil.InsertUser(t, db, testutil.UserFixture{UserID: 12345, Email: "attrs@example.com", CreationTime: 1})
	userRepo := &repo.UserRepository{DB: db, SecretEncryptionKey: testutil.SecretEncryptionKey(), HashingKey: testutil.HashingKey()}
	userRepo.PasskeysRepository = &passkey.Repository{DB: db}
	controller := &UserController{UserRepo: userRepo}

	lowOrderRequest := ente.SetUserAttributesRequest{
		KeyAttributes: ente.KeyAttributes{
			KEKSalt:                  "salt",
			EncryptedKey:             "key",
			KeyDecryptionNonce:       "nonce",
			PublicKey:                base64.StdEncoding.EncodeToString(make([]byte, 32)),
			EncryptedSecretKey:       "secret-key",
			SecretKeyDecryptionNonce: "secret-nonce",
			MemLimit:                 1,
			OpsLimit:                 1,
		},
	}
	err := controller.SetAttributes(12345, lowOrderRequest)
	requireBadRequest(t, err)

	publicKey, _, err := box.GenerateKey(rand.Reader)
	require.NoError(t, err)
	validRequest := lowOrderRequest
	validRequest.KeyAttributes.PublicKey = base64.StdEncoding.EncodeToString(publicKey[:])
	require.NoError(t, controller.SetAttributes(12345, validRequest))
}
