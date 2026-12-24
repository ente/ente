package api

import (
	"bytes"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"net/http"
	"net/http/httptest"

	"github.com/fxamacker/cbor/v2"
)

const passkeyTestRPID = "focused-passkey.invalid"
const passkeyTestOrigin = "https://focused-passkey.invalid"

func passkeyTestKey() *ecdsa.PrivateKey {
	var d [32]byte
	d[31] = 1
	k, err := ecdsa.ParseRawPrivateKey(elliptic.P256(), d[:])
	if err != nil {
		panic(err)
	}
	return k
}
func passkeyTestEncode(b []byte) string { return base64.RawURLEncoding.EncodeToString(b) }
func passkeyTestRequest(v any) (*http.Request, error) {
	b, err := json.Marshal(v)
	if err != nil {
		return nil, err
	}
	r := httptest.NewRequest(http.MethodPost, passkeyTestOrigin+"/synthetic", bytes.NewReader(b))
	r.Header.Set("Content-Type", "application/json")
	return r, nil
}
func passkeyTestClientData(kind, challenge, origin string) ([]byte, error) {
	return json.Marshal(map[string]any{"type": kind, "challenge": challenge, "origin": origin, "crossOrigin": false})
}
func passkeyTestAuthData(rpID string, flags byte) []byte {
	h := sha256.Sum256([]byte(rpID))
	b := append([]byte{}, h[:]...)
	return append(b, flags, 0, 0, 0, 1)
}

func passkeyTestRegistration(challenge string, id []byte, origin, rpID string, flags byte) (*http.Request, error) {
	k := passkeyTestKey()
	rawPub, err := k.PublicKey.Bytes()
	if err != nil {
		return nil, err
	}
	pub, err := cbor.Marshal(map[int]any{1: 2, 3: -7, -1: 1, -2: rawPub[1:33], -3: rawPub[33:65]})
	if err != nil {
		return nil, err
	}
	a := append(passkeyTestAuthData(rpID, flags|0x40), make([]byte, 16)...)
	a = binary.BigEndian.AppendUint16(a, uint16(len(id)))
	a = append(a, id...)
	a = append(a, pub...)
	att, err := cbor.Marshal(map[string]any{"fmt": "none", "attStmt": map[string]any{}, "authData": a})
	if err != nil {
		return nil, err
	}
	cd, err := passkeyTestClientData("webauthn.create", challenge, origin)
	if err != nil {
		return nil, err
	}
	return passkeyTestRequest(map[string]any{"id": passkeyTestEncode(id), "rawId": passkeyTestEncode(id), "type": "public-key", "response": map[string]any{"clientDataJSON": passkeyTestEncode(cd), "attestationObject": passkeyTestEncode(att), "transports": []string{"internal"}}})
}

func passkeyTestAssertion(challenge string, id []byte, userID []byte, origin, rpID string) (*http.Request, error) {
	cd, err := passkeyTestClientData("webauthn.get", challenge, origin)
	if err != nil {
		return nil, err
	}
	a := passkeyTestAuthData(rpID, 0x05)
	h := sha256.Sum256(cd)
	signed := append(append([]byte{}, a...), h[:]...)
	digest := sha256.Sum256(signed)
	sig, err := ecdsa.SignASN1(rand.Reader, passkeyTestKey(), digest[:])
	if err != nil {
		return nil, err
	}
	return passkeyTestRequest(map[string]any{"id": passkeyTestEncode(id), "rawId": passkeyTestEncode(id), "type": "public-key", "response": map[string]any{"clientDataJSON": passkeyTestEncode(cd), "authenticatorData": passkeyTestEncode(a), "signature": passkeyTestEncode(sig), "userHandle": passkeyTestEncode(userID)}})
}
