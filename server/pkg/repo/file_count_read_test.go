package repo

import (
	"testing"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/internal/testutil"
)

func TestGetLockerUsageUsesStoredAndInitializesLegacyCountsPerUser(t *testing.T) {
	db := setupFileUsageTest(t)
	readyUserID := testutil.InsertUser(t, db, testutil.UserFixture{Email: "ready@ente.io", CreationTime: 1})
	eligibleUserID := testutil.InsertUser(t, db, testutil.UserFixture{Email: "eligible@ente.io", CreationTime: 1})
	staleTrashUserID := testutil.InsertUser(t, db, testutil.UserFixture{Email: "stale@ente.io", CreationTime: 1})
	ineligibleUserID := testutil.InsertUser(t, db, testutil.UserFixture{Email: "ineligible@ente.io", CreationTime: 1})
	for _, userID := range []int64{readyUserID, eligibleUserID, staleTrashUserID, ineligibleUserID} {
		testutil.InsertUsage(t, db, userID, 0)
	}
	setReadyFileCounts(t, db, readyUserID, 0, 9)

	eligibleFileID := insertObjectTestFile(t, db, eligibleUserID)
	eligibleCollectionID := insertObjectTestCollection(t, db, eligibleUserID)
	if _, err := db.Exec(`UPDATE collections SET app = 'locker' WHERE collection_id = $1`, eligibleCollectionID); err != nil {
		t.Fatal(err)
	}
	linkObjectTestFileToCollection(t, db, eligibleCollectionID, eligibleFileID, eligibleUserID)
	insertObjectTestKey(t, db, eligibleFileID, ente.FILE, "eligible-locker-file", 256, []string{"b2-eu-cen"})

	staleActiveFileID := insertObjectTestFile(t, db, staleTrashUserID)
	staleDeletedFileID := insertObjectTestFile(t, db, staleTrashUserID)
	staleCollectionID := insertObjectTestCollection(t, db, staleTrashUserID)
	if _, err := db.Exec(`UPDATE collections SET app = 'locker' WHERE collection_id = $1`, staleCollectionID); err != nil {
		t.Fatal(err)
	}
	linkObjectTestFileToCollection(t, db, staleCollectionID, staleActiveFileID, staleTrashUserID)
	linkObjectTestFileToCollection(t, db, staleCollectionID, staleDeletedFileID, staleTrashUserID)
	if _, err := db.Exec(`INSERT INTO trash(file_id, collection_id, user_id, delete_by, updated_at, is_deleted)
		VALUES ($1, $2, $3, 1, 1, TRUE)`, staleDeletedFileID, staleCollectionID, staleTrashUserID); err != nil {
		t.Fatal(err)
	}

	ineligibleFileID := insertObjectTestFile(t, db, ineligibleUserID)
	ineligibleCollectionID := insertObjectTestCollection(t, db, ineligibleUserID)
	if _, err := db.Exec(`UPDATE collections SET app = 'locker' WHERE collection_id = $1`, ineligibleCollectionID); err != nil {
		t.Fatal(err)
	}
	linkObjectTestFileToCollection(t, db, ineligibleCollectionID, ineligibleFileID, ineligibleUserID)
	if _, err := db.Exec(`INSERT INTO trash(file_id, collection_id, user_id, delete_by, updated_at, is_deleted)
		VALUES ($1, $2, $3, 1, 1, FALSE)`, ineligibleFileID, ineligibleCollectionID, ineligibleUserID); err != nil {
		t.Fatal(err)
	}

	usageRepo := &UsageRepository{
		DB:        db,
		TrashRepo: &TrashRepository{DB: db},
	}
	usage, err := usageRepo.GetLockerUsage(t.Context(), []int64{readyUserID, eligibleUserID, staleTrashUserID, ineligibleUserID})
	if err != nil {
		t.Fatal(err)
	}
	if usage.TotalFileCount != 12 {
		t.Fatalf("family usage = %+v, want 12 files", usage)
	}
	if len(usage.Users) != 4 || usage.Users[0].FileCount != 9 || usage.Users[1].FileCount != 1 || usage.Users[2].FileCount != 1 || usage.Users[3].FileCount != 1 {
		t.Fatalf("member usage = %+v, want [9, 1, 1, 1]", usage.Users)
	}
	assertReadyFileCounts(t, db, eligibleUserID, 0, 1, 0)
	assertReadyFileCounts(t, db, staleTrashUserID, 0, 1, 1)
	photos, locker, _ := readFileCountState(t, db, ineligibleUserID)
	if photos.Valid || locker.Valid {
		t.Fatalf("ineligible counts = (%v, %v), want (NULL, NULL)", photos, locker)
	}

	usage, err = usageRepo.GetLockerStorageUsage(t.Context(), []int64{readyUserID, eligibleUserID})
	if err != nil {
		t.Fatal(err)
	}
	wantReady := UserLockerUsage{UserID: readyUserID, FileCount: 0, Usage: 0}
	wantEligible := UserLockerUsage{UserID: eligibleUserID, FileCount: 0, Usage: 256}
	if usage.TotalFileCount != 0 || usage.TotalUsage != 256 || len(usage.Users) != 2 || usage.Users[0] != wantReady || usage.Users[1] != wantEligible {
		t.Fatalf("storage-only usage = %+v, want TotalFileCount 0, TotalUsage 256, Users [%+v, %+v]", usage, wantReady, wantEligible)
	}
}
