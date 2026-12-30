package user

import (
	"errors"
	"testing"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/internal/testutil"
	"github.com/ente/museum/pkg/repo"
	"github.com/ente/museum/pkg/utils/time"
)

func TestEnsureStorageWarningDeletionLoginAllowedHonorsActiveLoginGrace(t *testing.T) {
	db := testutil.RequireTestDB(t)
	testutil.ResetTables(t, db)
	t.Cleanup(func() {
		testutil.ResetTables(t, db)
	})

	const userID int64 = 12345
	testutil.InsertUser(t, db, testutil.UserFixture{
		UserID:       userID,
		Email:        "user@example.com",
		CreationTime: 1,
	})
	testutil.InsertNotificationHistory(t, db, testutil.NotificationHistoryFixture{
		UserID:     userID,
		TemplateID: repo.StorageWarningActiveOverageScheduledDeletionTemplateID,
		SentTime:   100,
	})
	testutil.InsertNotificationHistory(t, db, testutil.NotificationHistoryFixture{
		UserID:     userID,
		TemplateID: repo.StorageWarningLoginGraceTemplateID,
		SentTime:   time.Microseconds(),
	})

	controller := &UserController{
		NotificationHistoryRepo: &repo.NotificationHistoryRepository{DB: db},
	}
	for _, app := range []ente.App{ente.Photos, ente.Locker, ente.Space} {
		if err := controller.ensureStorageWarningDeletionLoginAllowed(userID, app); err != nil {
			t.Fatalf("expected active login grace to allow %s login, got %v", app, err)
		}
	}
}

func TestEnsureStorageWarningDeletionLoginAllowedDoesNotBlockAuthApp(t *testing.T) {
	db := testutil.RequireTestDB(t)
	testutil.ResetTables(t, db)
	t.Cleanup(func() {
		testutil.ResetTables(t, db)
	})

	const userID int64 = 12347
	testutil.InsertUser(t, db, testutil.UserFixture{
		UserID:       userID,
		Email:        "auth-user@example.com",
		CreationTime: 1,
	})
	testutil.InsertNotificationHistory(t, db, testutil.NotificationHistoryFixture{
		UserID:     userID,
		TemplateID: repo.StorageWarningExpiredScheduledDeletionTemplateID,
		SentTime:   100,
	})

	err := (&UserController{
		NotificationHistoryRepo: &repo.NotificationHistoryRepository{DB: db},
	}).ensureStorageWarningDeletionLoginAllowed(userID, ente.Auth)
	if err != nil {
		t.Fatalf("expected auth app login to remain allowed, got %v", err)
	}
}

func TestEnsureStorageWarningDeletionLoginAllowedBlocksAfterLoginGraceExpires(t *testing.T) {
	db := testutil.RequireTestDB(t)
	testutil.ResetTables(t, db)
	t.Cleanup(func() {
		testutil.ResetTables(t, db)
	})

	const userID int64 = 12346
	testutil.InsertUser(t, db, testutil.UserFixture{
		UserID:       userID,
		Email:        "user@example.com",
		CreationTime: 1,
	})
	testutil.InsertNotificationHistory(t, db, testutil.NotificationHistoryFixture{
		UserID:     userID,
		TemplateID: repo.StorageWarningExpiredScheduledDeletionTemplateID,
		SentTime:   100,
	})
	testutil.InsertNotificationHistory(t, db, testutil.NotificationHistoryFixture{
		UserID:     userID,
		TemplateID: repo.StorageWarningLoginGraceTemplateID,
		SentTime:   200,
	})

	controller := &UserController{
		NotificationHistoryRepo: &repo.NotificationHistoryRepository{DB: db},
	}
	for _, app := range []ente.App{ente.Photos, ente.Locker, ente.Space} {
		err := controller.ensureStorageWarningDeletionLoginAllowed(userID, app)
		if err == nil {
			t.Fatalf("expected expired login grace to block %s login", app)
		}
		var apiErr *ente.ApiError
		if !errors.As(err, &apiErr) || apiErr.Code != StorageWarningDeletionScheduledCode {
			t.Fatalf("expected %s login error code %q, got %v", app, StorageWarningDeletionScheduledCode, err)
		}
	}
}
