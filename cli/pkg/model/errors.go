package model

import (
	"errors"
	"strings"
)

var ErrDecryption = errors.New("error while decrypting the file")
var ErrLiveZip = errors.New("error: no image or video file found in zip")

func ShouldRetrySync(err error) bool {
	if err == nil {
		return false
	}
	message := err.Error()
	return strings.Contains(message, "read tcp") ||
		strings.Contains(message, "dial tcp") ||
		// HTTP/2 servers close long-lived connections with GOAWAY. A large
		// export can outlive the connection, so retrying resumes from the
		// files that are not yet marked as synced.
		strings.Contains(message, "server sent GOAWAY") ||
		strings.Contains(message, "connection reset by peer") ||
		strings.Contains(message, "broken pipe")
}

func IsBadTimeStampError(err error) bool {
	return strings.Contains(err.Error(), "year outside of range ")
}
