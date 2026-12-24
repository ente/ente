package crypto

import (
	"encoding/base64"
	"testing"

	"github.com/stretchr/testify/require"
)

func TestErrorCases(t *testing.T) {
	validKey := generateTestKey()

	t.Run("invalid_key_length", func(t *testing.T) {
		shortKey := []byte("too-short")

		_, err := Encrypt("test", shortKey)
		require.Error(t, err)

		_, err = Decrypt([]byte("test"), shortKey, []byte("nonce"))
		require.Error(t, err)
	})

	t.Run("invalid_nonce_length", func(t *testing.T) {
		encrypted, err := Encrypt("test", validKey)
		require.NoError(t, err)

		_, err = Decrypt(encrypted.Cipher, validKey, []byte("short"))
		require.Error(t, err)
	})

	t.Run("tampered_ciphertext", func(t *testing.T) {
		encrypted, err := Encrypt("test", validKey)
		require.NoError(t, err)

		cipher := append([]byte(nil), encrypted.Cipher...)
		cipher[0] ^= 0xff

		_, err = Decrypt(cipher, validKey, encrypted.Nonce)
		require.Error(t, err)
	})

	t.Run("wrong_key", func(t *testing.T) {
		wrongKey := generateTestKey()
		wrongKey[0] ^= 0xff

		encrypted, err := Encrypt("test", validKey)
		require.NoError(t, err)

		_, err = Decrypt(encrypted.Cipher, wrongKey, encrypted.Nonce)
		require.Error(t, err)
	})
}

func generateTestKey() []byte {
	key := make([]byte, secretBoxKeyBytes)
	for i := range key {
		key[i] = byte(i)
	}
	return key
}

func TestHasherMatchesGetHashAndAllocatesZero(t *testing.T) {
	key := make([]byte, 64)
	for i := range key {
		key[i] = byte(i + 1)
	}

	hasher, err := NewHasher(key)
	require.NoError(t, err)

	for _, email := range []string{"alice@example.com", "bob@example.com", ""} {
		expected, err := GetHash(email, key)
		require.NoError(t, err)
		got := hasher.SumBytes(email)
		require.Equal(t, expected, base64.StdEncoding.EncodeToString(got[:]))
	}

	allocs := testing.AllocsPerRun(100, func() {
		_ = hasher.SumBytes("alice@example.com")
	})
	require.Zero(t, allocs)
}
