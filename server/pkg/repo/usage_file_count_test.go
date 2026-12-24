package repo

import (
	"database/sql"
	"testing"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/internal/testutil"
	"github.com/ente/museum/pkg/repo/public"
)

func TestGetStoredFileCountsReturnsMinusOneUntilInitialized(t *testing.T) {
	_, db, userID := setupCollectionMembershipTest(t)
	usageRepo := &UsageRepository{DB: db}
	for _, tt := range []struct {
		name                            string
		sql                             string
		storageConsumed, photos, locker int64
	}{
		{"uninitialized", "", 0, -1, -1},
		{"ready", `UPDATE usage SET storage_consumed = 42, photos_file_count = 0, locker_file_count = 7 WHERE user_id = $1`, 42, 0, 7},
		{"missing", `DELETE FROM usage WHERE user_id = $1`, 0, -1, -1},
	} {
		t.Run(tt.name, func(t *testing.T) {
			if tt.sql != "" {
				if _, err := db.Exec(tt.sql, userID); err != nil {
					t.Fatal(err)
				}
			}
			storageConsumed, photos, locker, err := usageRepo.GetStoredFileCounts(t.Context(), userID)
			if err != nil || storageConsumed != tt.storageConsumed || photos != tt.photos || locker != tt.locker {
				t.Fatalf("GetStoredFileCounts() = (%d, %d, %d, %v), want (%d, %d, %d, nil)", storageConsumed, photos, locker, err, tt.storageConsumed, tt.photos, tt.locker)
			}
		})
	}
}

func TestTrashAndRestoreMaintainReadyLockerCount(t *testing.T) {
	repository, db, userID := setupCollectionMembershipTest(t)
	setReadyFileCounts(t, db, userID, 0, 1)
	firstCollectionID := insertObjectTestCollection(t, db, userID)
	secondCollectionID := insertObjectTestCollection(t, db, userID)
	if _, err := db.Exec(`UPDATE collections SET app = 'locker'
		WHERE collection_id IN ($1, $2)`, firstCollectionID, secondCollectionID); err != nil {
		t.Fatal(err)
	}
	fileID := insertObjectTestFile(t, db, userID)
	if _, err := db.Exec(`UPDATE files SET app = 'locker' WHERE file_id = $1`, fileID); err != nil {
		t.Fatal(err)
	}
	linkObjectTestFileToCollection(t, db, firstCollectionID, fileID, userID)
	linkObjectTestFileToCollection(t, db, secondCollectionID, fileID, userID)
	repository.TrashRepo.FileLinkRepo = public.NewFileLinkRepo(db)

	if err := repository.TrashRepo.TrashFiles(t.Context(), userID, ente.TrashRequest{
		TrashItems: []ente.TrashItemRequest{{FileID: fileID, CollectionID: firstCollectionID}},
	}, ente.ModerationRejected); err != nil {
		t.Fatalf("TrashFiles() error = %v", err)
	}
	assertReadyFileCounts(t, db, userID, 0, 0, 1)

	if err := repository.RestoreFiles(t.Context(), userID, firstCollectionID,
		[]ente.CollectionFileItem{collectionMembershipTestItem(fileID)}); err != nil {
		t.Fatalf("RestoreFiles() error = %v", err)
	}
	assertReadyFileCounts(t, db, userID, 0, 1, 2)
}

func TestTrashUpdatesCrossAppFileCountsWithoutInvalidating(t *testing.T) {
	repository, db, userID := setupCollectionMembershipTest(t)
	setReadyFileCounts(t, db, userID, 1, 1)
	photosCollectionID := insertObjectTestCollection(t, db, userID)
	lockerCollectionID := insertObjectTestCollection(t, db, userID)
	if _, err := db.Exec(`UPDATE collections SET app = 'locker' WHERE collection_id = $1`, lockerCollectionID); err != nil {
		t.Fatal(err)
	}
	fileID := insertObjectTestFile(t, db, userID)
	linkObjectTestFileToCollection(t, db, photosCollectionID, fileID, userID)
	linkObjectTestFileToCollection(t, db, lockerCollectionID, fileID, userID)
	repository.TrashRepo.FileLinkRepo = public.NewFileLinkRepo(db)

	if err := repository.TrashRepo.TrashFiles(t.Context(), userID, ente.TrashRequest{
		TrashItems: []ente.TrashItemRequest{{FileID: fileID, CollectionID: photosCollectionID}},
	}, ente.ModerationRejected); err != nil {
		t.Fatalf("TrashFiles() error = %v", err)
	}

	assertReadyFileCounts(t, db, userID, 0, 0, 1)
}

func TestAddFilesUpdatesFileCountsForInactiveOwnedFiles(t *testing.T) {
	repository, db, ownerID := setupCollectionMembershipTest(t)
	otherOwnerID := testutil.InsertUser(t, db, testutil.UserFixture{
		UserID:       2,
		Email:        "add-files-other@example.com",
		CreationTime: 1,
	})
	testutil.InsertUsageWithFileCounts(t, db, otherOwnerID, 0, 0, 0)
	setReadyFileCounts(t, db, ownerID, 0, 0)

	photosCollectionID := insertObjectTestCollection(t, db, ownerID)
	secondPhotosCollectionID := insertObjectTestCollection(t, db, ownerID)
	otherPhotosCollectionID := insertObjectTestCollection(t, db, otherOwnerID)
	lockerCollectionID := insertObjectTestCollection(t, db, ownerID)
	if _, err := db.Exec(`UPDATE collections SET app = 'locker' WHERE collection_id = $1`, lockerCollectionID); err != nil {
		t.Fatal(err)
	}

	orphanedPhotosFileID := insertObjectTestFile(t, db, ownerID)
	if err := repository.AddFiles(t.Context(), photosCollectionID, ownerID, []ente.CollectionFileItem{
		collectionMembershipTestItem(orphanedPhotosFileID),
		collectionMembershipTestItem(orphanedPhotosFileID),
	}, ownerID); err != nil {
		t.Fatalf("AddFiles(orphaned photos) error = %v", err)
	}
	assertReadyFileCounts(t, db, ownerID, 1, 0, 1)

	if err := repository.AddFiles(t.Context(), secondPhotosCollectionID, ownerID, []ente.CollectionFileItem{
		collectionMembershipTestItem(orphanedPhotosFileID),
	}, ownerID); err != nil {
		t.Fatalf("AddFiles(already active photos) error = %v", err)
	}
	assertReadyFileCounts(t, db, ownerID, 1, 0, 1)

	sharedOnlyFileID := insertObjectTestFile(t, db, ownerID)
	linkObjectTestFileToCollection(t, db, otherPhotosCollectionID, sharedOnlyFileID, ownerID)
	if err := repository.AddFiles(t.Context(), photosCollectionID, ownerID, []ente.CollectionFileItem{
		collectionMembershipTestItem(sharedOnlyFileID),
	}, ownerID); err != nil {
		t.Fatalf("AddFiles(shared-only -> owned) error = %v", err)
	}
	assertReadyFileCounts(t, db, ownerID, 2, 0, 2)
	assertReadyFileCounts(t, db, otherOwnerID, 0, 0, 0)

	inactiveForSharedFileID := insertObjectTestFile(t, db, ownerID)
	if err := repository.AddFiles(t.Context(), otherPhotosCollectionID, otherOwnerID, []ente.CollectionFileItem{
		collectionMembershipTestItem(inactiveForSharedFileID),
	}, ownerID); err != nil {
		t.Fatalf("AddFiles(inactive -> shared) error = %v", err)
	}
	assertReadyFileCounts(t, db, ownerID, 2, 0, 2)
	assertReadyFileCounts(t, db, otherOwnerID, 0, 0, 0)

	inactiveLockerFileID := insertObjectTestFile(t, db, ownerID)
	if _, err := db.Exec(`UPDATE files SET app = 'locker' WHERE file_id = $1`, inactiveLockerFileID); err != nil {
		t.Fatal(err)
	}
	if err := repository.AddFiles(t.Context(), lockerCollectionID, ownerID, []ente.CollectionFileItem{
		collectionMembershipTestItem(inactiveLockerFileID),
	}, ownerID); err != nil {
		t.Fatalf("AddFiles(inactive locker) error = %v", err)
	}
	assertReadyFileCounts(t, db, ownerID, 2, 1, 3)
}

func TestMoveFilesUpdatesFileCountsForInactiveOwnedFiles(t *testing.T) {
	repository, db, ownerID := setupCollectionMembershipTest(t)
	repository.TrashRepo.FileLinkRepo = public.NewFileLinkRepo(db)
	setReadyFileCounts(t, db, ownerID, 1, 0)

	firstPhotosCollectionID := insertObjectTestCollection(t, db, ownerID)
	secondPhotosCollectionID := insertObjectTestCollection(t, db, ownerID)
	firstLockerCollectionID := insertObjectTestCollection(t, db, ownerID)
	secondLockerCollectionID := insertObjectTestCollection(t, db, ownerID)
	if _, err := db.Exec(`UPDATE collections SET app = 'locker' WHERE collection_id IN ($1, $2)`, firstLockerCollectionID, secondLockerCollectionID); err != nil {
		t.Fatal(err)
	}

	activePhotosFileID := insertObjectTestFile(t, db, ownerID)
	linkObjectTestFileToCollection(t, db, firstPhotosCollectionID, activePhotosFileID, ownerID)
	if err := repository.MoveFiles(t.Context(), secondPhotosCollectionID, firstPhotosCollectionID, []ente.CollectionFileItem{
		collectionMembershipTestItem(activePhotosFileID),
	}, ownerID, ownerID); err != nil {
		t.Fatalf("MoveFiles(active photos) error = %v", err)
	}
	assertReadyFileCounts(t, db, ownerID, 1, 0, 0)

	inactivePhotosFileID := insertObjectTestFile(t, db, ownerID)
	linkObjectTestFileToCollection(t, db, firstPhotosCollectionID, inactivePhotosFileID, ownerID)
	if _, err := db.Exec(`UPDATE collection_files SET is_deleted = TRUE WHERE collection_id = $1 AND file_id = $2`, firstPhotosCollectionID, inactivePhotosFileID); err != nil {
		t.Fatal(err)
	}
	if err := repository.MoveFiles(t.Context(), secondPhotosCollectionID, firstPhotosCollectionID, []ente.CollectionFileItem{
		collectionMembershipTestItem(inactivePhotosFileID),
	}, ownerID, ownerID); err != nil {
		t.Fatalf("MoveFiles(inactive photos) error = %v", err)
	}
	assertReadyFileCounts(t, db, ownerID, 2, 0, 1)

	inactiveLockerFileID := insertObjectTestFile(t, db, ownerID)
	if _, err := db.Exec(`UPDATE files SET app = 'locker' WHERE file_id = $1`, inactiveLockerFileID); err != nil {
		t.Fatal(err)
	}
	linkObjectTestFileToCollection(t, db, firstLockerCollectionID, inactiveLockerFileID, ownerID)
	if _, err := db.Exec(`UPDATE collection_files SET is_deleted = TRUE WHERE collection_id = $1 AND file_id = $2`, firstLockerCollectionID, inactiveLockerFileID); err != nil {
		t.Fatal(err)
	}
	if err := repository.MoveFiles(t.Context(), secondLockerCollectionID, firstLockerCollectionID, []ente.CollectionFileItem{
		collectionMembershipTestItem(inactiveLockerFileID),
	}, ownerID, ownerID); err != nil {
		t.Fatalf("MoveFiles(inactive locker) error = %v", err)
	}
	assertReadyFileCounts(t, db, ownerID, 2, 1, 2)

	if err := repository.TrashRepo.TrashFiles(t.Context(), ownerID, ente.TrashRequest{
		TrashItems: []ente.TrashItemRequest{
			{FileID: activePhotosFileID, CollectionID: secondPhotosCollectionID},
			{FileID: inactivePhotosFileID, CollectionID: secondPhotosCollectionID},
			{FileID: inactiveLockerFileID, CollectionID: secondLockerCollectionID},
		},
	}, ente.ModerationRejected); err != nil {
		t.Fatalf("TrashFiles() error = %v", err)
	}
	assertReadyFileCounts(t, db, ownerID, 0, 0, 3)
}

func setReadyFileCounts(t *testing.T, db *sql.DB, userID, photos, locker int64) {
	t.Helper()
	if _, err := db.Exec(`UPDATE usage
		SET photos_file_count = $2, locker_file_count = $3
		WHERE user_id = $1`, userID, photos, locker); err != nil {
		t.Fatal(err)
	}
}

func assertReadyFileCounts(t *testing.T, db *sql.DB, userID, wantPhotos, wantLocker, wantVersion int64) {
	t.Helper()
	photos, locker, version := readFileCountState(t, db, userID)
	if !photos.Valid || photos.Int64 != wantPhotos || !locker.Valid || locker.Int64 != wantLocker || version != wantVersion {
		t.Fatalf("file count state = (%v, %v, %d), want (%d, %d, %d)", photos, locker, version, wantPhotos, wantLocker, wantVersion)
	}
}

func readFileCountState(t *testing.T, db *sql.DB, userID int64) (sql.NullInt64, sql.NullInt64, int64) {
	t.Helper()
	var photos, locker sql.NullInt64
	var version int64
	if err := db.QueryRow(`SELECT photos_file_count, locker_file_count, file_count_source_version
		FROM usage WHERE user_id = $1`, userID).Scan(&photos, &locker, &version); err != nil {
		t.Fatal(err)
	}
	return photos, locker, version
}
