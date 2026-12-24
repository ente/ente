package controller

import (
	"encoding/base64"
	"strings"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/pkg/utils/crypto"
	"github.com/ente/museum/space/repo"
)

const (
	maxSpaceEncryptedProfileEncodedBytes = 32 * 1024
	maxSpaceEncryptedProfileDecodedBytes = 24 * 1024
	maxSpaceEncryptedKeyEncodedBytes     = 4 * 1024
	maxSpaceEncryptedKeyDecodedBytes     = 3 * 1024
	maxSpaceCaptionCipherEncodedBytes    = 16 * 1024
	maxSpaceCaptionCipherDecodedBytes    = 12 * 1024
	maxSpaceAssetMetadataEncodedBytes    = 8 * 1024
	maxSpaceAssetMetadataDecodedBytes    = 6 * 1024
	maxSpacePostObjects                  = repo.MaxPostObjects
	maxSpaceFriendSharesPerRefresh       = 500
	maxSpaceKeyVersions                  = 10
	maxSpaceObjectKeyBytes               = 512
	maxSpaceLinkKDFSaltEncodedBytes      = 128
	maxSpaceLinkKDFSaltDecodedBytes      = 64
)

func validateSpaceSlug(input string) (string, error) {
	return repo.ValidateSpaceSlug(input)
}

func decodeEncodedSpaceField(field string, value string, maxEncodedBytes int, maxDecodedBytes int) ([]byte, error) {
	trimmed := strings.TrimSpace(value)
	if trimmed == "" {
		return nil, ente.NewBadRequestWithMessage(field + " is required")
	}
	return decodeOptionalEncodedSpaceField(field, trimmed, maxEncodedBytes, maxDecodedBytes)
}

func decodeOptionalEncodedSpaceField(field string, value string, maxEncodedBytes int, maxDecodedBytes int) ([]byte, error) {
	trimmed := strings.TrimSpace(value)
	if trimmed == "" {
		return nil, nil
	}
	if len(trimmed) > maxEncodedBytes {
		return nil, ente.NewBadRequestWithMessage(field + " is too large")
	}
	decoded, err := base64.StdEncoding.DecodeString(trimmed)
	if err != nil || len(decoded) == 0 {
		return nil, ente.NewBadRequestWithMessage(field + " must be valid base64")
	}
	if len(decoded) > maxDecodedBytes {
		return nil, ente.NewBadRequestWithMessage(field + " is too large")
	}
	return decoded, nil
}

func decodeSpacePQKeyPair(public, encryptedSecret string) ([]byte, []byte, error) {
	key, err := decodeEncodedSpaceField("pqPublicKey", public, maxSpaceEncryptedKeyEncodedBytes, ente.PQPublicKeyLength)
	if err != nil {
		return nil, nil, err
	}
	if crypto.ValidatePQPublicKey(strings.TrimSpace(public)) != nil {
		return nil, nil, ente.NewBadRequestWithMessage("invalid pqPublicKey")
	}
	const encryptedSecretSize = 24 + 32 + 16
	secret, err := decodeEncodedSpaceField("pqEncryptedSecretKey", encryptedSecret, maxSpaceEncryptedKeyEncodedBytes, encryptedSecretSize)
	if err != nil {
		return nil, nil, err
	}
	if len(secret) != encryptedSecretSize {
		return nil, nil, ente.NewBadRequestWithMessage("invalid pqEncryptedSecretKey length")
	}
	return key, secret, nil
}

func decodeOptionalEncodedSpacePointerField(field string, value *string, maxEncodedBytes int, maxDecodedBytes int) ([]byte, error) {
	if value == nil {
		return nil, nil
	}
	return decodeOptionalEncodedSpaceField(field, *value, maxEncodedBytes, maxDecodedBytes)
}

func encodeSpaceField(value []byte) string {
	if len(value) == 0 {
		return ""
	}
	return base64.StdEncoding.EncodeToString(value)
}

func validateSpaceTextFieldBytes(field string, value string, maxBytes int) error {
	if len(strings.TrimSpace(value)) > maxBytes {
		return ente.NewBadRequestWithMessage(field + " is too large")
	}
	return nil
}
