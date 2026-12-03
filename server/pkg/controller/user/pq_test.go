package user

import (
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/internal/testutil"
	"github.com/ente/museum/pkg/repo"
	"github.com/ente/museum/pkg/utils/crypto"
	"github.com/gin-gonic/gin"
	"github.com/stretchr/testify/require"
)

func TestPQKeyIsSetOnceAndSealsForARequestWithTheMarker(t *testing.T) {
	controller, ctx, publicKey, privateKey := setupAuthPayloadTest(t)
	key, pqPublicKey := testutil.PQKeyPair(t)
	_, otherPQPublicKey := testutil.PQKeyPair(t)
	first := ente.PQKeyAttributes{PublicKey: pqPublicKey, EncryptedSecretKey: "pq-secret-key", SecretKeyDecryptionNonce: "pq-secret-nonce"}

	stored, err := controller.SetPQKey(12345, first)
	require.NoError(t, err)
	require.Equal(t, first, stored)
	stored, err = controller.SetPQKey(12345, ente.PQKeyAttributes{PublicKey: otherPQPublicKey, EncryptedSecretKey: "other", SecretKeyDecryptionNonce: "other"})
	require.NoError(t, err)
	require.Equal(t, first, stored)

	_, err = controller.SetPQKey(12345, ente.PQKeyAttributes{PublicKey: "not a key", EncryptedSecretKey: "other", SecretKeyDecryptionNonce: "other"})
	requireBadRequest(t, err)
	_, err = controller.SetPQKey(999, first)
	requireBadRequest(t, err)

	keys, err := controller.UserRepo.GetPublicKeys(12345)
	require.NoError(t, err)
	require.Equal(t, pqPublicKey, keys.PQPublicKey)

	login, err := controller.onVerificationSuccess(ctx, "payload@example.com", nil, nil)
	require.NoError(t, err)
	require.Empty(t, login.PQEncryptedToken)
	require.Len(t, openAuthPayload(t, login.EncryptedToken, publicKey, privateKey), 42)
	require.Equal(t, first, *login.KeyAttributes.PQKeyAttributes)

	polled, err := controller.GetKeyAttributeAndToken(ctx, 12345, "", repo.NoPendingLogin, false, true)
	require.NoError(t, err)
	classicalToken := openAuthPayload(t, polled.EncryptedToken, publicKey, privateKey)
	pqToken, err := testutil.OpenPQ(key, polled.PQEncryptedToken, crypto.PQInfoSessionToken, crypto.PQAAD(12345))
	require.NoError(t, err)
	require.Equal(t, classicalToken, pqToken)

	ctx, _ = gin.CreateTestContext(httptest.NewRecorder())
	ctx.Request = httptest.NewRequest(http.MethodPost, "/users/verify-email?pq=true", nil)
	ctx.Request.Header.Set("X-Auth-User-ID", "12345")

	login, err = controller.onVerificationSuccess(ctx, "payload@example.com", nil, nil)
	require.NoError(t, err)
	require.Empty(t, login.EncryptedToken)
	token, err := testutil.OpenPQ(key, login.PQEncryptedToken, crypto.PQInfoSessionToken, crypto.PQAAD(12345))
	require.NoError(t, err)
	require.Len(t, token, 42)
	_, err = testutil.OpenPQ(key, login.PQEncryptedToken, crypto.PQInfoSessionToken, crypto.PQAAD(12346))
	require.Error(t, err)

	challenge, err := controller.GetDeleteChallengeToken(ctx)
	require.NoError(t, err)
	require.Nil(t, challenge.EncryptedChallenge)
	payload, err := testutil.OpenPQ(key, *challenge.PQEncryptedChallenge, crypto.PQInfoAccountDeletionChallenge, crypto.PQAAD(12345))
	require.NoError(t, err)
	require.Equal(t, "delete-jwt", string(payload[:10]))
}

func requireBadRequest(t *testing.T, err error) {
	t.Helper()
	var apiErr *ente.ApiError
	require.ErrorAs(t, err, &apiErr)
	require.Equal(t, http.StatusBadRequest, apiErr.HttpStatusCode)
}
