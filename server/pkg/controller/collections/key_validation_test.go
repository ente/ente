package collections

import (
	"encoding/base64"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/ente/museum/ente"
	"github.com/gin-gonic/gin"
)

func b64OfLen(length int) string {
	return base64.StdEncoding.EncodeToString(make([]byte, length))
}

func TestValidateOwnedCollectionKey(t *testing.T) {
	tests := []struct {
		name                  string
		encryptedKeyLen       int
		keyDecryptionNonceLen int
		wantErr               bool
	}{
		{
			name:                  "accepts secretbox encrypted collection key",
			encryptedKeyLen:       encryptedCollectionKeyLen,
			keyDecryptionNonceLen: secretboxNonceBytes,
		},
		{
			name:                  "rejects short encrypted key",
			encryptedKeyLen:       encryptedCollectionKeyLen - 1,
			keyDecryptionNonceLen: secretboxNonceBytes,
			wantErr:               true,
		},
		{
			name:                  "rejects long encrypted key",
			encryptedKeyLen:       encryptedCollectionKeyLen + 1,
			keyDecryptionNonceLen: secretboxNonceBytes,
			wantErr:               true,
		},
		{
			name:                  "rejects short nonce",
			encryptedKeyLen:       encryptedCollectionKeyLen,
			keyDecryptionNonceLen: secretboxNonceBytes - 1,
			wantErr:               true,
		},
		{
			name:                  "rejects long nonce",
			encryptedKeyLen:       encryptedCollectionKeyLen,
			keyDecryptionNonceLen: secretboxNonceBytes + 1,
			wantErr:               true,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			err := validateOwnedCollectionKey(
				b64OfLen(tt.encryptedKeyLen),
				b64OfLen(tt.keyDecryptionNonceLen),
			)
			if (err != nil) != tt.wantErr {
				t.Fatalf("validateOwnedCollectionKey() error = %v, wantErr %v", err, tt.wantErr)
			}
		})
	}
}

func TestValidateCollectionName(t *testing.T) {
	name := b64OfLen(secretboxMACBytes)
	nonce := b64OfLen(secretboxNonceBytes)
	urlSafe := strings.Repeat("_", len(nonce))
	for _, tt := range []struct {
		label         string
		encryptedName string
		nonce         string
		wantErr       bool
	}{
		{"empty plaintext", name, nonce, false},
		{"longer name", b64OfLen(3 * 1024), nonce, false},
		{"missing encrypted name", "", nonce, true},
		{"missing nonce", name, "", true},
		{"short encrypted name", b64OfLen(secretboxMACBytes - 1), nonce, true},
		{"short nonce", name, b64OfLen(secretboxNonceBytes - 1), true},
		{"long nonce", name, b64OfLen(secretboxNonceBytes + 1), true},
		{"invalid base64 name", strings.Repeat("!", len(name)), nonce, true},
		{"invalid base64 nonce", name, strings.Repeat("!", len(nonce)), true},
		{"unpadded name", strings.TrimRight(name, "="), nonce, true},
		{"URL-safe name", urlSafe, nonce, true},
		{"URL-safe nonce", name, urlSafe, true},
		{"line break in name", name[:4] + "\r\n" + name[4:], nonce, true},
	} {
		t.Run(tt.label, func(t *testing.T) {
			err := validateCollectionName("", tt.encryptedName, tt.nonce)
			if tt.wantErr {
				requireBadRequestError(t, err)
			} else if err != nil {
				t.Fatal(err)
			}
		})
	}
	t.Run("non-empty plaintext name", func(t *testing.T) {
		requireBadRequestError(t, validateCollectionName("Album", name, nonce))
	})
}

func TestValidateSealedCollectionKey(t *testing.T) {
	classical := b64OfLen(ente.ClassicalSealedKeyLength)
	pq := b64OfLen(ente.PQSealedKeyLength)
	tests := []struct {
		name      string
		classical string
		pq        string
		wantErr   bool
	}{
		{name: "accepts classical alone", classical: classical},
		{name: "accepts PQ alone", pq: pq},
		{name: "accepts both", classical: classical, pq: pq},
		{name: "rejects neither", wantErr: true},
		{name: "rejects sealed box for 33 byte plaintext key", classical: b64OfLen(ente.ClassicalSealedKeyLength + 1), wantErr: true},
		{name: "rejects short sealed key", classical: b64OfLen(ente.ClassicalSealedKeyLength - 1), wantErr: true},
		{name: "rejects long PQ key", pq: b64OfLen(ente.PQSealedKeyLength + 1), wantErr: true},
		{name: "rejects classical key in the PQ field", pq: classical, wantErr: true},
		{name: "rejects bad classical beside good PQ", classical: "!", pq: pq, wantErr: true},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			err := ente.ValidateSealedKeys(tt.classical, tt.pq)
			if (err != nil) != tt.wantErr {
				t.Fatalf("ValidateSealedKeys() error = %v, wantErr %v", err, tt.wantErr)
			}
		})
	}
}

func TestValidateCollectionKeyRejectsInvalidBase64(t *testing.T) {
	if err := ente.ValidateSealedKeys(strings.Repeat("!", len(b64OfLen(ente.ClassicalSealedKeyLength))), ""); err == nil {
		t.Fatal("ValidateSealedKeys() error = nil, want error")
	}
	if err := validateOwnedCollectionKey(strings.Repeat("!", len(b64OfLen(encryptedCollectionKeyLen))), b64OfLen(secretboxNonceBytes)); err == nil {
		t.Fatal("validateOwnedCollectionKey() encryptedKey error = nil, want error")
	}
	if err := validateOwnedCollectionKey(b64OfLen(encryptedCollectionKeyLen), strings.Repeat("!", len(b64OfLen(secretboxNonceBytes)))); err == nil {
		t.Fatal("validateOwnedCollectionKey() keyDecryptionNonce error = nil, want error")
	}
}

func TestValidateCollectionKeyRejectsLineBreaks(t *testing.T) {
	key := b64OfLen(encryptedCollectionKeyLen)
	err := validateOwnedCollectionKey(key[:4]+"\r\n"+key[4:], b64OfLen(secretboxNonceBytes))
	requireBadRequestError(t, err)
}

func TestCollectionControllerRejectsInvalidCollectionKeysBeforeRepoAccess(t *testing.T) {
	controller := CollectionController{}
	ctx := testGinContext()

	if _, err := controller.Create(ente.Collection{
		EncryptedKey:        b64OfLen(encryptedCollectionKeyLen + 1),
		KeyDecryptionNonce:  b64OfLen(secretboxNonceBytes),
		EncryptedName:       b64OfLen(secretboxMACBytes),
		NameDecryptionNonce: b64OfLen(secretboxNonceBytes),
		Type:                "album",
	}, 1); err == nil {
		t.Fatal("Create() error = nil, want invalid key error")
	}

	if _, err := controller.Share(ctx, ente.AlterShareRequest{
		CollectionID: 1,
		Email:        "sharee@example.com",
		EncryptedKey: b64OfLen(ente.ClassicalSealedKeyLength + 1),
	}); err == nil {
		t.Fatal("Share() error = nil, want invalid key error")
	}

	if err := controller.JoinViaLink(ctx, ente.JoinCollectionViaLinkRequest{
		CollectionID: 1,
		EncryptedKey: b64OfLen(ente.ClassicalSealedKeyLength + 1),
	}); err == nil {
		t.Fatal("JoinViaLink() error = nil, want invalid key error")
	}
}

func TestCollectionControllerRejectsMissingEncryptedNameBeforeRepoAccess(t *testing.T) {
	controller := CollectionController{}
	_, err := controller.Create(ente.Collection{
		EncryptedKey:       b64OfLen(encryptedCollectionKeyLen),
		KeyDecryptionNonce: b64OfLen(secretboxNonceBytes),
		Type:               "album",
	}, 1)
	requireBadRequestError(t, err)
}

func testGinContext() *gin.Context {
	recorder := httptest.NewRecorder()
	ctx, _ := gin.CreateTestContext(recorder)
	ctx.Request = httptest.NewRequest("POST", "/", nil)
	return ctx
}
