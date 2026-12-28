package model

import (
	"errors"
	"fmt"
	"testing"
)

func TestShouldRetrySync(t *testing.T) {
	tests := []struct {
		name string
		err  error
		want bool
	}{
		{"nil", nil, false},
		{"read tcp", errors.New("read tcp 10.0.0.1:443: connection reset by peer"), true},
		{"dial tcp", errors.New("dial tcp 10.0.0.1:443: connect: connection refused"), true},
		{"http2 goaway", fmt.Errorf("error downloading file 834231964: %w", errors.New("http2: server sent GOAWAY and closed the connection; LastStreamID=19999, ErrCode=NO_ERROR")), true},
		{"connection reset", errors.New("read: connection reset by peer"), true},
		{"broken pipe", errors.New("write: broken pipe"), true},
		{"decryption", ErrDecryption, false},
		{"not found", errors.New("status code: 404"), false},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			if got := ShouldRetrySync(tt.err); got != tt.want {
				t.Fatalf("ShouldRetrySync(%v) = %v, want %v", tt.err, got, tt.want)
			}
		})
	}
}
