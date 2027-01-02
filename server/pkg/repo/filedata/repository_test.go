package filedata

import (
	"testing"
	"time"

	"github.com/ente/museum/ente"
	enteFileData "github.com/ente/museum/ente/filedata"
	"github.com/ente/museum/internal/testutil"
	baserepo "github.com/ente/museum/pkg/repo"
	"github.com/stretchr/testify/require"
)

func TestInsertOrUpdatePreviewDataRequiresObjectID(t *testing.T) {
	if err := (&Repository{}).InsertOrUpdatePreviewData(t.Context(), enteFileData.Row{}, ""); err == nil {
		t.Fatal("InsertOrUpdatePreviewData() error = nil")
	}
}

func TestPreviewRegistrationCleanupState(t *testing.T) {
	for _, state := range []ente.TempObjectCleanupState{ente.TempObjectUploading, ente.TempObjectReleaseHold, ente.TempObjectDelete} {
		t.Run(string(state), func(t *testing.T) {
			testutil.WithServerRoot(t)
			db := testutil.RequireTestDB(t)
			testutil.ResetTables(t, db)
			_, err := db.Exec(`DELETE FROM file_data`)
			require.NoError(t, err)
			t.Cleanup(func() {
				testutil.ResetTables(t, db)
				_, err := db.Exec(`DELETE FROM file_data`)
				require.NoError(t, err)
			})
			_, err = db.Exec(`INSERT INTO temp_objects(object_key, expiration_time, bucket_id, cleanup_state)
				VALUES ('1/preview', 0, 'wasabi-eu-central-2-v3', NULLIF($1, ''))`, state)
			require.NoError(t, err)
			objectID := "preview-id"
			row := enteFileData.Row{FileID: 1, UserID: 1, Type: ente.PreviewImage, Size: 10,
				LatestBucket: "wasabi-eu-central-2-v3", ObjectID: &objectID}
			repository := &Repository{DB: db, ObjectCleanupRepo: &baserepo.ObjectCleanupRepository{DB: db}}
			err = repository.InsertOrUpdatePreviewData(t.Context(), row, "1/preview")
			allowed := state == ente.TempObjectUploading
			if allowed {
				require.NoError(t, err)
			} else {
				require.Error(t, err)
			}
			assertFileDataExists(t, repository, row, allowed)
			var staged bool
			require.NoError(t, db.QueryRow(`SELECT EXISTS (SELECT 1 FROM temp_objects WHERE object_key = '1/preview')`).Scan(&staged))
			require.Equal(t, !allowed, staged)
		})
	}
}

func TestDeleteFileData(t *testing.T) {
	testutil.WithServerRoot(t)

	db := testutil.RequireTestDB(t)
	if _, err := db.Exec(`DELETE FROM file_data`); err != nil {
		t.Fatalf("failed to reset file_data: %v", err)
	}
	t.Cleanup(func() {
		if _, err := db.Exec(`DELETE FROM file_data`); err != nil {
			t.Errorf("failed to reset file_data: %v", err)
		}
	})

	repo := &Repository{DB: db}

	t.Run("deletes eligible row", func(t *testing.T) {
		row := enteFileData.Row{
			FileID:       1,
			UserID:       10,
			Type:         ente.MlData,
			LatestBucket: "b2-eu-cen",
		}
		insertFileDataForDeleteTest(t, repo, row, true)

		if err := repo.DeleteFileData(t.Context(), row); err != nil {
			t.Fatalf("DeleteFileData() error = %v", err)
		}
		assertFileDataExists(t, repo, row, false)
	})

	t.Run("succeeds when row is already absent", func(t *testing.T) {
		row := enteFileData.Row{
			FileID:       2,
			UserID:       10,
			Type:         ente.MlData,
			LatestBucket: "b2-eu-cen",
		}

		if err := repo.DeleteFileData(t.Context(), row); err != nil {
			t.Fatalf("DeleteFileData() error = %v", err)
		}
	})

	t.Run("rejects row that is not eligible for deletion", func(t *testing.T) {
		row := enteFileData.Row{
			FileID:       3,
			UserID:       10,
			Type:         ente.MlData,
			LatestBucket: "b2-eu-cen",
		}
		insertFileDataForDeleteTest(t, repo, row, false)

		if err := repo.DeleteFileData(t.Context(), row); err == nil {
			t.Fatal("DeleteFileData() error = nil, want ineligible-row error")
		}
		assertFileDataExists(t, repo, row, true)
	})
}

func insertFileDataForDeleteTest(t *testing.T, repo *Repository, row enteFileData.Row, isDeleted bool) {
	t.Helper()
	_, err := repo.DB.ExecContext(t.Context(), `
		INSERT INTO file_data (file_id, user_id, data_type, size, latest_bucket, is_deleted)
		VALUES ($1, $2, $3, 1, $4, $5)`,
		row.FileID, row.UserID, string(row.Type), row.LatestBucket, isDeleted)
	if err != nil {
		t.Fatalf("failed to insert file_data: %v", err)
	}
}

func assertFileDataExists(t *testing.T, repo *Repository, row enteFileData.Row, want bool) {
	t.Helper()
	var got bool
	err := repo.DB.QueryRowContext(t.Context(), `SELECT EXISTS (
		SELECT 1 FROM file_data WHERE file_id = $1 AND data_type = $2
	)`, row.FileID, string(row.Type)).Scan(&got)
	if err != nil {
		t.Fatalf("failed to check file_data: %v", err)
	}
	if got != want {
		t.Fatalf("file_data existence = %v, want %v", got, want)
	}
}

func TestGetFDForUserKeepsTimestampTiesTogether(t *testing.T) {
	testutil.WithServerRoot(t)

	db := testutil.RequireTestDB(t)
	_, err := db.Exec(`DELETE FROM file_data`)
	require.NoError(t, err)
	t.Cleanup(func() {
		_, err := db.Exec(`DELETE FROM file_data`)
		require.NoError(t, err)
	})

	const (
		userID      = int64(10)
		otherUserID = int64(20)
	)
	insert := func(fileID int64, owner int64, updatedAt int64) {
		t.Helper()
		_, err := db.ExecContext(t.Context(), `
			INSERT INTO file_data (file_id, user_id, data_type, size, latest_bucket, is_deleted, created_at, updated_at)
			VALUES ($1, $2, $3, 1, 'b2-eu-cen', FALSE, $4, $4)`,
			fileID, owner, string(ente.MlData), updatedAt,
		)
		require.NoError(t, err)
	}

	insert(1, userID, 100)
	insert(2, userID, 200)
	insert(3, userID, 200)
	insert(4, userID, 200)
	insert(5, userID, 300)
	insert(6, otherUserID, 200)

	repo := &Repository{DB: db}
	ctx := t.Context()

	page1, err := repo.GetFDForUser(ctx, userID, 0, 2)
	require.NoError(t, err)
	require.Len(t, page1, 4)
	require.Equal(t, int64(1), page1[0].FileID)
	require.Equal(t, int64(100), page1[0].UpdatedAt)
	require.ElementsMatch(t, []int64{2, 3, 4}, []int64{page1[1].FileID, page1[2].FileID, page1[3].FileID})
	for i := 1; i < len(page1); i++ {
		require.GreaterOrEqual(t, page1[i].UpdatedAt, page1[i-1].UpdatedAt)
		require.Equal(t, int64(200), page1[i].UpdatedAt)
		require.Equal(t, userID, page1[i].UserID)
	}

	page2, err := repo.GetFDForUser(ctx, userID, 200, 2)
	require.NoError(t, err)
	require.Len(t, page2, 1)
	require.Equal(t, int64(5), page2[0].FileID)
	require.Equal(t, int64(300), page2[0].UpdatedAt)

	tiedPage, err := repo.GetFDForUser(ctx, userID, 100, 2)
	require.NoError(t, err)
	require.Len(t, tiedPage, 3)
	require.ElementsMatch(t, []int64{2, 3, 4}, []int64{tiedPage[0].FileID, tiedPage[1].FileID, tiedPage[2].FileID})
	for _, status := range tiedPage {
		require.Equal(t, int64(200), status.UpdatedAt)
		require.Equal(t, userID, status.UserID)
	}

	afterTied, err := repo.GetFDForUser(ctx, userID, 200, 2)
	require.NoError(t, err)
	require.Len(t, afterTied, 1)
	require.Equal(t, int64(5), afterTied[0].FileID)
}

func TestMarkReplicationAsDoneChecksUpdatedAt(t *testing.T) {
	testutil.WithServerRoot(t)
	db := testutil.RequireTestDB(t)
	reset := func() { _, err := db.Exec(`DELETE FROM file_data`); require.NoError(t, err) }
	reset()
	t.Cleanup(reset)

	const lockTime = int64(9_999_999_999_999_999)
	_, err := db.Exec(`INSERT INTO file_data (file_id, user_id, data_type, size, latest_bucket, pending_sync, updated_at, sync_locked_till)
		VALUES (1, 10, $1, 1, 'b2-eu-cen', true, 200, $2)`, string(ente.MlData), lockTime)
	require.NoError(t, err)

	readState := func() (bool, int64, int64) {
		t.Helper()
		var pending bool
		var lockedTill, dbNow int64
		require.NoError(t, db.QueryRow(`SELECT pending_sync, sync_locked_till, now_utc_micro_seconds() FROM file_data WHERE file_id = 1 AND data_type = $1`, string(ente.MlData)).Scan(&pending, &lockedTill, &dbNow))
		return pending, lockedTill, dbNow
	}

	repo := &Repository{DB: db}

	// Same version still pending: lock must stay held.
	same := enteFileData.Row{FileID: 1, UserID: 10, Type: ente.MlData, UpdatedAt: 200}
	require.NoError(t, repo.ResetSyncLock(t.Context(), same, lockTime))
	pending, lockedTill, _ := readState()
	require.True(t, pending)
	require.Equal(t, lockTime, lockedTill)

	// Stale version with a different lock owner: lock must stay held.
	stale := enteFileData.Row{FileID: 1, UserID: 10, Type: ente.MlData, UpdatedAt: 100}
	require.NoError(t, repo.ResetSyncLock(t.Context(), stale, lockTime+1))
	pending, lockedTill, _ = readState()
	require.True(t, pending)
	require.Equal(t, lockTime, lockedTill)

	// Stale version: keep pending_sync true, release the lock, and verify immediate retry.
	require.NoError(t, repo.MarkReplicationAsDone(t.Context(), stale))
	require.NoError(t, repo.ResetSyncLock(t.Context(), stale, lockTime))
	pending, lockedTill, dbNow := readState()
	require.True(t, pending)
	require.LessOrEqual(t, lockedTill, dbNow)
	nextLock := time.Now().Add(10 * time.Minute).UnixMicro()
	reacquired, err := repo.GetPendingSyncDataAndExtendLock(t.Context(), nextLock, false)
	require.NoError(t, err)
	require.Equal(t, int64(1), reacquired.FileID)
	require.Equal(t, int64(200), reacquired.UpdatedAt)
	require.True(t, reacquired.PendingSync)

	// Matching version: clear pending_sync and release the lock.
	require.NoError(t, repo.MarkReplicationAsDone(t.Context(), same))
	require.NoError(t, repo.ResetSyncLock(t.Context(), same, nextLock))
	pending, lockedTill, dbNow = readState()
	require.False(t, pending)
	require.LessOrEqual(t, lockedTill, dbNow)
}
