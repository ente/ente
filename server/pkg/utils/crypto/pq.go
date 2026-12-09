package crypto

import (
	"crypto/hpke"
	"encoding/base64"
	"encoding/binary"

	"github.com/ente/museum/ente"
	"github.com/ente/stacktrace"
	"github.com/google/uuid"
)

const (
	PQInfoCollectionKeyWrapped     = "ente-collection-key-wrapped"
	PQInfoRecoveryKeyWrapped       = "ente-recovery-key-wrapped"
	PQInfoFileLinkSecretWrapped    = "ente-file-link-secret-wrapped"
	PQInfoSessionToken             = "ente-session-token"
	PQInfoAccountDeletionChallenge = "ente-account-deletion-challenge"
	PQInfoLegacyKitChallenge       = "ente-legacy-kit-challenge"
)

func pqPublicKey(publicKey string) (hpke.PublicKey, error) {
	publicKeyBytes, err := base64.StdEncoding.DecodeString(publicKey)
	if err != nil {
		return nil, stacktrace.Propagate(err, "failed to decode PQ public key")
	}
	key, err := hpke.MLKEM768X25519().NewPublicKey(publicKeyBytes)
	return key, stacktrace.Propagate(err, "invalid PQ public key")
}

func ValidatePQPublicKey(publicKey string) error {
	_, err := pqPublicKey(publicKey)
	return err
}

func SealPQ(publicKey string, info string, aad []byte, plaintext []byte) (string, error) {
	key, err := pqPublicKey(publicKey)
	if err != nil {
		return "", err
	}
	enc, sender, err := hpke.NewSender(key, hpke.HKDFSHA256(), hpke.ChaCha20Poly1305(), []byte(info))
	if err != nil {
		return "", stacktrace.Propagate(err, "")
	}
	ciphertext, err := sender.Seal(aad, plaintext)
	if err != nil {
		return "", stacktrace.Propagate(err, "")
	}
	return base64.StdEncoding.EncodeToString(append(enc, ciphertext...)), nil
}

func SealPQToken(token string, publicKey string, info string, aad []byte) (string, error) {
	tokenBytes, err := base64.URLEncoding.DecodeString(token)
	if err != nil {
		return "", stacktrace.Propagate(err, "")
	}
	return SealPQ(publicKey, info, aad, tokenBytes)
}

func PQAAD(id int64) []byte {
	return binary.BigEndian.AppendUint64(nil, uint64(id))
}

func PQUUIDAAD(id uuid.UUID) []byte {
	return id[:]
}

type SealedCopy struct {
	Classical string
	PQ        string
	PQWrapped string
}

func SealedCopyForReader(
	acceptsPQ bool,
	classical string,
	pq string,
	readerPQPublicKey func() (string, error),
	info string,
	aad []byte,
) (SealedCopy, error) {
	if !acceptsPQ {
		if classical == "" && pq != "" {
			return SealedCopy{}, stacktrace.Propagate(ente.ErrClientUpdateRequired, "")
		}
		return SealedCopy{Classical: classical}, nil
	}
	if pq != "" || classical == "" {
		return SealedCopy{PQ: pq}, nil
	}
	publicKey, err := readerPQPublicKey()
	if err != nil {
		return SealedCopy{}, err
	}
	if publicKey == "" {
		return SealedCopy{Classical: classical}, nil
	}
	classicalBytes, err := base64.StdEncoding.DecodeString(classical)
	if err != nil {
		return SealedCopy{}, stacktrace.Propagate(err, "")
	}
	wrapped, err := SealPQ(publicKey, info, aad, classicalBytes)
	if err != nil {
		return SealedCopy{}, err
	}
	return SealedCopy{PQWrapped: wrapped}, nil
}
