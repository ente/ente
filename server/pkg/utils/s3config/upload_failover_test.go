package s3config

import (
	"testing"
	"time"

	"github.com/stretchr/testify/require"
)

func TestHotStorageFailoverRequiresSustainedActivity(t *testing.T) {
	for _, tc := range []struct {
		name     string
		interval time.Duration
		requests int
		users    int
	}{
		{"brief burst", time.Second, 100, 100},
		{"too few users", 3 * time.Second, 50, 49},
		{"single user", 6 * time.Second, 60, 1},
		{"idle gaps", 31 * time.Second, 60, 60},
	} {
		t.Run(tc.name, func(t *testing.T) {
			config := failoverTestConfig(t, dcB2EuropeCentral)
			start := time.Now()
			for i := range tc.requests {
				config.RecordUploadActivity(start.Add(time.Duration(i)*tc.interval), int64(i%tc.users+1))
			}
			require.False(t, config.HasHotStorageFailedOver())
		})
	}
}

func TestHotStorageFailoverProgressResetsWindow(t *testing.T) {
	config := failoverTestConfig(t, dcB2EuropeCentral)
	start := time.Now()
	for i := range 50 {
		config.RecordUploadActivity(start.Add(time.Duration(i)*2*time.Second), int64(i+1))
	}
	config.RecordUploadProgress(dcB2EuropeCentral)
	for i := range 49 {
		config.RecordUploadActivity(start.Add(100*time.Second+time.Duration(i)*3*time.Second), int64(i+1))
		require.False(t, config.HasHotStorageFailedOver())
	}
	config.RecordUploadActivity(start.Add(247*time.Second), 50)
	require.True(t, config.HasHotStorageFailedOver())
}
