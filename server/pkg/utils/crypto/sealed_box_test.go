package crypto

import (
	"crypto/rand"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"testing"

	"github.com/stretchr/testify/require"
	"golang.org/x/crypto/blake2b"
	"golang.org/x/crypto/nacl/box"
)

func TestSealedBoxRoundTrip(t *testing.T) {
	publicKey, privateKey, err := box.GenerateKey(rand.Reader)
	require.NoError(t, err)

	message := []byte("test-token-12345")
	sealedBase64, err := GetEncryptedToken(
		base64.URLEncoding.EncodeToString(message),
		base64.StdEncoding.EncodeToString(publicKey[:]),
	)
	require.NoError(t, err)

	sealed, err := base64.StdEncoding.DecodeString(sealedBase64)
	require.NoError(t, err)
	require.Len(t, sealed, boxPublicKeyBytes+box.Overhead+len(message))

	decrypted, err := openSealedBox(sealed, publicKey, privateKey)
	require.NoError(t, err)
	require.Equal(t, message, decrypted)
}

func openSealedBox(sealed []byte, publicKey, privateKey *[boxPublicKeyBytes]byte) ([]byte, error) {
	if len(sealed) < boxPublicKeyBytes+box.Overhead {
		return nil, errors.New("invalid sealed box length")
	}

	var ephemeralPublicKey [boxPublicKeyBytes]byte
	copy(ephemeralPublicKey[:], sealed[:boxPublicKeyBytes])

	nonceInput := make([]byte, boxPublicKeyBytes*2)
	copy(nonceInput[:boxPublicKeyBytes], ephemeralPublicKey[:])
	copy(nonceInput[boxPublicKeyBytes:], publicKey[:])

	hash, err := blake2b.New(boxNonceBytes, nil)
	if err != nil {
		return nil, err
	}
	hash.Write(nonceInput)

	var nonce [boxNonceBytes]byte
	copy(nonce[:], hash.Sum(nil))

	decrypted, ok := box.Open(nil, sealed[boxPublicKeyBytes:], &nonce, &ephemeralPublicKey, privateKey)
	if !ok {
		return nil, errors.New("failed to open sealed box")
	}
	return decrypted, nil
}

func TestGetEncryptedTokenRejectsLowOrderPublicKeys(t *testing.T) {
	lowOrderHexKeys := []string{
		"0000000000000000000000000000000000000000000000000000000000000000",
		"0000000000000000000000000000000000000000000000000000000000000080",
		"0100000000000000000000000000000000000000000000000000000000000000",
		"e0eb7a7c3b41b8ae1656e3faf19fc46ada098deb9c32b1fd866205165f49b800",
		"5f9c95bca3508c24b1d0b1559c83ef5b04445cc4581c8e86d8224eddd09f1157",
		"ecffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f",
		"edffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f",
		"eeffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f",
	}

	token := base64.URLEncoding.EncodeToString([]byte("test-token-12345"))
	for _, rawHex := range lowOrderHexKeys {
		rawKey, err := hex.DecodeString(rawHex)
		require.NoError(t, err)
		encodedKey := base64.StdEncoding.EncodeToString(rawKey)

		require.Error(t, ValidateSealedBoxPublicKey(encodedKey))

		var sealErr error
		require.NotPanics(t, func() {
			_, sealErr = GetEncryptedToken(token, encodedKey)
		})
		require.Error(t, sealErr)
	}
}
