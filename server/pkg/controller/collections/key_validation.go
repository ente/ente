package collections

import (
	"encoding/base64"

	"github.com/ente/museum/ente"
)

const (
	collectionKeyBytes        = 32
	secretboxMACBytes         = 16
	secretboxNonceBytes       = 24
	encryptedCollectionKeyLen = collectionKeyBytes + secretboxMACBytes
)

func validateOwnedCollectionKey(encryptedKey string, keyDecryptionNonce string) error {
	if err := ente.ValidateBase64Length(encryptedKey, encryptedCollectionKeyLen); err != nil {
		return err
	}
	return ente.ValidateBase64Length(keyDecryptionNonce, secretboxNonceBytes)
}

func validateCollectionName(name, encryptedName, nameDecryptionNonce string) error {
	if name != "" {
		return ente.NewBadRequestWithMessage("name must be empty")
	}
	decoded, err := base64.StdEncoding.Strict().DecodeString(encryptedName)
	if err != nil || len(decoded) < secretboxMACBytes || len(encryptedName) != base64.StdEncoding.EncodedLen(len(decoded)) {
		return ente.NewBadRequestWithMessage("invalid encrypted name")
	}
	return ente.ValidateBase64Length(nameDecryptionNonce, secretboxNonceBytes)
}

func validateKEKCollectionKey(encryptedKey string, keyDecryptionNonce string) error {
	if encryptedKey == "" && keyDecryptionNonce == "" {
		return nil
	}
	return validateOwnedCollectionKey(encryptedKey, keyDecryptionNonce)
}

func validateCollectionFileItems(files []ente.CollectionFileItem) error {
	for _, file := range files {
		if file.ID == 0 {
			return ente.NewBadRequestWithMessage("file ID is required")
		}
		if err := validateOwnedCollectionKey(file.EncryptedKey, file.KeyDecryptionNonce); err != nil {
			return err
		}
	}
	return nil
}
