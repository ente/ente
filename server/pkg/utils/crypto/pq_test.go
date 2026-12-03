package crypto_test

import (
	"crypto/hpke"
	"encoding/base64"
	"encoding/json"
	"errors"
	"os"
	"slices"
	"strings"
	"testing"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/internal/testutil"
	"github.com/ente/museum/pkg/utils/crypto"
	"github.com/google/uuid"
	"github.com/stretchr/testify/require"
)

func TestPQVectorsSharedWithRust(t *testing.T) {
	data, err := os.ReadFile("../../../../rust/crates/core/tests/data/pq_vectors.json")
	require.NoError(t, err)
	var vectors []struct {
		Statement string `json:"statement"`
		ID        *int64 `json:"id"`
		UUID      string `json:"uuid"`
		Plaintext string `json:"plaintext"`
		Sealed    string `json:"sealed"`
	}
	require.NoError(t, json.Unmarshal(data, &vectors))
	seed := make([]byte, 32)
	for i := range seed {
		seed[i] = byte(i)
	}
	key, err := hpke.MLKEM768X25519().NewPrivateKey(seed)
	require.NoError(t, err)

	infos := []string{
		crypto.PQInfoCollectionKeyWrapped,
		crypto.PQInfoRecoveryKeyWrapped,
		crypto.PQInfoFileLinkSecretWrapped,
		crypto.PQInfoSessionToken,
		crypto.PQInfoAccountDeletionChallenge,
		crypto.PQInfoLegacyKitChallenge,
	}
	opened := 0
	for _, vector := range vectors {
		if !slices.Contains(infos, vector.Statement) {
			continue
		}
		var aad []byte
		if vector.ID != nil {
			aad = crypto.PQAAD(*vector.ID)
		} else {
			aad = crypto.PQUUIDAAD(uuid.MustParse(vector.UUID))
		}
		plaintext, err := testutil.OpenPQ(key, vector.Sealed, vector.Statement, aad)
		require.NoError(t, err, vector.Statement)
		if !strings.HasSuffix(vector.Statement, "-wrapped") {
			require.Equal(t, vector.Plaintext, base64.StdEncoding.EncodeToString(plaintext))
		}
		opened++
	}
	require.Equal(t, len(infos), opened)
}

func TestSealPQOpensOnlyWithItsInfoAndAAD(t *testing.T) {
	key, publicKey := testutil.PQKeyPair(t)
	plaintext := []byte("0123456789abcdef0123456789abcdef")
	aad := crypto.PQAAD(42)
	require.Equal(t, []byte{0, 0, 0, 0, 0, 0, 0, 42}, aad)

	sealed, err := crypto.SealPQ(publicKey, crypto.PQInfoSessionToken, aad, plaintext)
	require.NoError(t, err)
	decoded, err := base64.StdEncoding.DecodeString(sealed)
	require.NoError(t, err)
	require.Len(t, decoded, ente.PQSealedKeyLength)

	opened, err := testutil.OpenPQ(key, sealed, crypto.PQInfoSessionToken, aad)
	require.NoError(t, err)
	require.Equal(t, plaintext, opened)

	_, err = testutil.OpenPQ(key, sealed, crypto.PQInfoAccountDeletionChallenge, aad)
	require.Error(t, err)
	_, err = testutil.OpenPQ(key, sealed, crypto.PQInfoSessionToken, crypto.PQAAD(43))
	require.Error(t, err)

	require.Error(t, crypto.ValidatePQPublicKey(base64.StdEncoding.EncodeToString(make([]byte, 32))))
	require.NoError(t, crypto.ValidatePQPublicKey(publicKey))
}

func TestSealedCopyForReader(t *testing.T) {
	key, publicKey := testutil.PQKeyPair(t)
	classical := base64.StdEncoding.EncodeToString([]byte("a classical sealed key"))
	const pq = "pq-copy"
	info := crypto.PQInfoCollectionKeyWrapped
	aad := crypto.PQAAD(7)
	reader := func(publicKey string) func() (string, error) {
		return func() (string, error) { return publicKey, nil }
	}
	noLookup := func() (string, error) { return "", errors.New("the reader's key was looked up") }

	tests := []struct {
		name      string
		acceptsPQ bool
		classical string
		pq        string
		reader    func() (string, error)
		want      crypto.SealedCopy
	}{
		{name: "old reader gets the classical copy", classical: classical, pq: pq, reader: noLookup, want: crypto.SealedCopy{Classical: classical}},
		{name: "old reader with nothing stored", reader: noLookup},
		{name: "updated reader gets the PQ copy", acceptsPQ: true, classical: classical, pq: pq, reader: noLookup, want: crypto.SealedCopy{PQ: pq}},
		{name: "updated reader with nothing stored", acceptsPQ: true, reader: noLookup},
		{name: "updated reader without a PQ key gets the classical copy", acceptsPQ: true, classical: classical, reader: reader(""), want: crypto.SealedCopy{Classical: classical}},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			got, err := crypto.SealedCopyForReader(tt.acceptsPQ, tt.classical, tt.pq, tt.reader, info, aad)
			require.NoError(t, err)
			require.Equal(t, tt.want, got)
		})
	}

	_, err := crypto.SealedCopyForReader(false, "", pq, noLookup, info, aad)
	require.ErrorIs(t, err, ente.ErrClientUpdateRequired)

	wrapped, err := crypto.SealedCopyForReader(true, classical, "", reader(publicKey), info, aad)
	require.NoError(t, err)
	require.Empty(t, wrapped.Classical)
	require.Empty(t, wrapped.PQ)
	opened, err := testutil.OpenPQ(key, wrapped.PQWrapped, info, aad)
	require.NoError(t, err)
	require.Equal(t, "a classical sealed key", string(opened))
}
