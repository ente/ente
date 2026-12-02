package api

import (
	"bytes"
	"testing"
)

func TestValidateAuthToken(t *testing.T) {
	for _, test := range []struct {
		token  []byte
		tagged bool
	}{
		{append([]byte("auth-token"), bytes.Repeat([]byte{1}, 32)...), true},
		{bytes.Repeat([]byte{1}, 32), false},
		{append([]byte("auth-token"), bytes.Repeat([]byte{1}, 31)...), false},
		{append([]byte("auth-token"), bytes.Repeat([]byte{1}, 33)...), false},
		{[]byte("delete-jwtheader.payload.signature"), false},
	} {
		if (ValidateAuthToken(test.token) == nil) != test.tagged {
			t.Errorf("unexpected validation result for length %d", len(test.token))
		}
	}
}
