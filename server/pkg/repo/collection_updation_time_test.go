package repo

import (
	"database/sql"
	"testing"
	"time"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/internal/testutil"
	"github.com/ente/museum/pkg/repo/public"
	"github.com/ente/museum/pkg/utils/s3config"
	"github.com/prometheus/client_golang/prometheus"
	"github.com/spf13/viper"
	"github.com/stretchr/testify/require"
)

func futureCollectionTime() int64 {
	return time.Now().Add(time.Hour).UnixMicro()
}

func newTestLatencyLogger() *prometheus.HistogramVec {
	return prometheus.NewHistogramVec(
		prometheus.HistogramOpts{Name: "collection_updation_time_test"},
		[]string{"method"},
	)
}

func setCollectionTime(t *testing.T, db *sql.DB, collectionID, updationTime int64) {
	t.Helper()
	_, err := db.Exec(`UPDATE collections SET updation_time = $1 WHERE collection_id = $2`, updationTime, collectionID)
	require.NoError(t, err)
}

func readCollectionTime(t *testing.T, db *sql.DB, collectionID int64) int64 {
	t.Helper()
	var got int64
	require.NoError(t, db.QueryRow(`SELECT updation_time FROM collections WHERE collection_id = $1`, collectionID).Scan(&got))
	return got
}

func readFileTime(t *testing.T, db *sql.DB, fileID int64) int64 {
	t.Helper()
	var got int64
	require.NoError(t, db.QueryRow(`SELECT updation_time FROM files WHERE file_id = $1`, fileID).Scan(&got))
	return got
}

func readCollectionFileTime(t *testing.T, db *sql.DB, collectionID, fileID int64) int64 {
	t.Helper()
	var got int64
	require.NoError(t, db.QueryRow(`SELECT updation_time FROM collection_files WHERE collection_id = $1 AND file_id = $2`, collectionID, fileID).Scan(&got))
	return got
}

func TestCollectionFileMutationsAdvancePastFutureCollectionVersion(t *testing.T) {
	t.Run("AddFiles", func(t *testing.T) {
		repository, db, ownerID := setupCollectionMembershipTest(t)
		repository.LatencyLogger = newTestLatencyLogger()
		collectionID := insertObjectTestCollection(t, db, ownerID)
		fileID := insertObjectTestFile(t, db, ownerID)
		future := futureCollectionTime()
		setCollectionTime(t, db, collectionID, future)

		require.NoError(t, repository.AddFiles(t.Context(), collectionID, ownerID, []ente.CollectionFileItem{collectionMembershipTestItem(fileID)}, ownerID))
		require.Equal(t, future+1, readCollectionTime(t, db, collectionID))
		require.Equal(t, future+1, readCollectionFileTime(t, db, collectionID, fileID))

		diff, err := repository.GetDiff(collectionID, future, 10, false)
		require.NoError(t, err)
		require.Len(t, diff, 1)
		require.Equal(t, fileID, diff[0].ID)
		require.Equal(t, future+1, diff[0].UpdationTime)
	})

	t.Run("RestoreFiles", func(t *testing.T) {
		repository, db, ownerID := setupCollectionMembershipTest(t)
		repository.LatencyLogger = newTestLatencyLogger()
		collectionID := insertObjectTestCollection(t, db, ownerID)
		fileID := insertObjectTestFile(t, db, ownerID)
		linkObjectTestFileToCollection(t, db, collectionID, fileID, ownerID)
		_, err := db.Exec(`UPDATE collection_files SET is_deleted = TRUE WHERE collection_id = $1 AND file_id = $2`, collectionID, fileID)
		require.NoError(t, err)
		_, err = db.Exec(`INSERT INTO trash(file_id, user_id, collection_id, delete_by) VALUES ($1, $2, $3, 100)`, fileID, ownerID, collectionID)
		require.NoError(t, err)
		future := futureCollectionTime()
		setCollectionTime(t, db, collectionID, future)

		require.NoError(t, repository.RestoreFiles(t.Context(), ownerID, collectionID, []ente.CollectionFileItem{collectionMembershipTestItem(fileID)}))
		require.Equal(t, future+1, readCollectionTime(t, db, collectionID))
		require.Equal(t, future+1, readCollectionFileTime(t, db, collectionID, fileID))
	})

	t.Run("MoveFiles", func(t *testing.T) {
		repository, db, ownerID := setupCollectionMembershipTest(t)
		repository.LatencyLogger = newTestLatencyLogger()
		fromID := insertObjectTestCollection(t, db, ownerID)
		toID := insertObjectTestCollection(t, db, ownerID)
		fileID := insertObjectTestFile(t, db, ownerID)
		linkObjectTestFileToCollection(t, db, fromID, fileID, ownerID)
		future := futureCollectionTime()
		setCollectionTime(t, db, fromID, future)

		require.NoError(t, repository.MoveFiles(t.Context(), toID, fromID, []ente.CollectionFileItem{collectionMembershipTestItem(fileID)}, ownerID, ownerID))
		require.Equal(t, future+1, readCollectionTime(t, db, fromID))
		require.Equal(t, future+1, readCollectionFileTime(t, db, fromID, fileID))

		toTime := readCollectionTime(t, db, toID)
		require.Less(t, toTime, future)
		require.Equal(t, toTime, readCollectionFileTime(t, db, toID, fileID))

		diff, err := repository.GetDiff(fromID, future, 10, false)
		require.NoError(t, err)
		require.Len(t, diff, 1)
		require.Equal(t, fileID, diff[0].ID)
		require.True(t, diff[0].IsDeleted)
		require.Equal(t, future+1, diff[0].UpdationTime)
	})

	t.Run("RemoveFilesV3", func(t *testing.T) {
		repository, db, ownerID := setupCollectionMembershipTest(t)
		repository.FileRepo = &FileRepository{DB: db}
		shareeID := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 2, Email: "remove-sharee@example.com", CreationTime: 1})
		collectionID := insertObjectTestCollection(t, db, ownerID)
		fileID := insertObjectTestFile(t, db, shareeID)
		linkObjectTestFileToCollection(t, db, collectionID, fileID, shareeID)
		future := futureCollectionTime()
		setCollectionTime(t, db, collectionID, future)

		require.NoError(t, repository.RemoveFilesV3(t.Context(), collectionID, ownerID, []int64{fileID}))
		require.Equal(t, future+1, readCollectionTime(t, db, collectionID))
		require.Equal(t, future+1, readCollectionFileTime(t, db, collectionID, fileID))
	})

	t.Run("CollectionActionsRemoveFiles", func(t *testing.T) {
		repository, db, ownerID := setupCollectionMembershipTest(t)
		repository.LatencyLogger = newTestLatencyLogger()
		actionsRepo := &CollectionActionsRepository{DB: db}
		shareeID := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 2, Email: "action-sharee@example.com", CreationTime: 1})
		collectionID := insertObjectTestCollection(t, db, ownerID)
		ownerFileID := insertObjectTestFile(t, db, ownerID)
		otherFileID := insertObjectTestFile(t, db, shareeID)
		untouchedFileID := insertObjectTestFile(t, db, ownerID)
		linkObjectTestFileToCollection(t, db, collectionID, ownerFileID, ownerID)
		linkObjectTestFileToCollection(t, db, collectionID, otherFileID, shareeID)
		linkObjectTestFileToCollection(t, db, collectionID, untouchedFileID, ownerID)
		future := futureCollectionTime()
		setCollectionTime(t, db, collectionID, future)

		collection := &ente.Collection{ID: collectionID, App: string(ente.Photos), Owner: ente.CollectionUser{ID: ownerID}}
		err := actionsRepo.RemoveFiles(t.Context(), collection, shareeID, map[int64][]int64{
			ownerID:  {ownerFileID},
			shareeID: {otherFileID},
		}, false)
		require.NoError(t, err)
		require.Equal(t, future+1, readCollectionTime(t, db, collectionID))
		require.Equal(t, future+1, readCollectionFileTime(t, db, collectionID, ownerFileID))
		require.Equal(t, future+1, readCollectionFileTime(t, db, collectionID, otherFileID))
		require.Equal(t, int64(1), readCollectionFileTime(t, db, collectionID, untouchedFileID))

		diff, err := repository.GetDiff(collectionID, future, 10, false)
		require.NoError(t, err)
		require.Len(t, diff, 2)
		gotIDs := []int64{diff[0].ID, diff[1].ID}
		require.ElementsMatch(t, []int64{ownerFileID, otherFileID}, gotIDs)
	})

	t.Run("UnShareContext", func(t *testing.T) {
		repository, db, ownerID := setupCollectionMembershipTest(t)
		repository.CollectionLinkRepo = public.NewCollectionLinkRepository(db, "https://example.com")
		shareeID := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 2, Email: "unshare-sharee@example.com", CreationTime: 1})
		collectionID := insertObjectTestCollection(t, db, ownerID)
		fileID := insertObjectTestFile(t, db, shareeID)
		linkObjectTestFileToCollection(t, db, collectionID, fileID, shareeID)
		_, err := db.Exec(`INSERT INTO collection_shares(collection_id, from_user_id, to_user_id, encrypted_key, updation_time, role_type, shared_at, acceptance_status)
			VALUES ($1, $2, $3, 'key', 1, 'COLLABORATOR', 1, 'ACCEPTED')`, collectionID, ownerID, shareeID)
		require.NoError(t, err)
		future := futureCollectionTime()
		setCollectionTime(t, db, collectionID, future)

		status, err := repository.UnShareContext(t.Context(), collectionID, shareeID)
		require.NoError(t, err)
		require.Equal(t, ente.CollectionUnshared, status)
		require.Equal(t, future+1, readCollectionTime(t, db, collectionID))
		require.Equal(t, future+1, readCollectionFileTime(t, db, collectionID, fileID))

		var shareTime int64
		require.NoError(t, db.QueryRow(`SELECT updation_time FROM collection_shares WHERE collection_id = $1 AND to_user_id = $2`, collectionID, shareeID).Scan(&shareTime))
		require.Equal(t, future+1, shareTime)

		shared, err := repository.GetCollectionsSharedWithUser(shareeID, future, ente.Photos, nil)
		require.NoError(t, err)
		require.Len(t, shared, 1)
		require.Equal(t, collectionID, shared[0].ID)
		require.True(t, shared[0].IsDeleted)
		require.Equal(t, future+1, shared[0].UpdationTime)
	})
}

func TestTrashMutationsAdvancePastFutureCollectionVersion(t *testing.T) {
	t.Run("TrashFilesPreservesExistingTombstones", func(t *testing.T) {
		trashRepo, db := setupTrashTest(t)
		collectionsRepo := &CollectionRepository{DB: db, LatencyLogger: newTestLatencyLogger()}
		ownerID := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 1, Email: "trash-mono@example.com", CreationTime: 1})
		testutil.InsertUsage(t, db, ownerID, 0)
		collectionA := insertObjectTestCollection(t, db, ownerID)
		collectionB := insertObjectTestCollection(t, db, ownerID)
		file1 := insertObjectTestFile(t, db, ownerID)
		file2 := insertObjectTestFile(t, db, ownerID)

		linkObjectTestFileToCollection(t, db, collectionA, file1, ownerID)
		_, err := db.Exec(`UPDATE collection_files SET is_deleted = TRUE, updation_time = 10 WHERE collection_id = $1 AND file_id = $2`, collectionA, file1)
		require.NoError(t, err)
		linkObjectTestFileToCollection(t, db, collectionB, file1, ownerID)
		linkObjectTestFileToCollection(t, db, collectionA, file2, ownerID)

		future := futureCollectionTime()
		setCollectionTime(t, db, collectionA, future)

		err = trashRepo.TrashFiles(t.Context(), ownerID, ente.TrashRequest{
			OwnerID: ownerID,
			TrashItems: []ente.TrashItemRequest{
				{FileID: file1, CollectionID: collectionB},
				{FileID: file2, CollectionID: collectionA},
			},
		}, ente.ModerationRejected)
		require.NoError(t, err)

		require.Equal(t, future+1, readCollectionTime(t, db, collectionA))
		require.Equal(t, future+1, readCollectionFileTime(t, db, collectionA, file2))
		require.Equal(t, int64(10), readCollectionFileTime(t, db, collectionA, file1))

		colBTime := readCollectionTime(t, db, collectionB)
		require.Less(t, colBTime, future)
		require.Equal(t, colBTime, readCollectionFileTime(t, db, collectionB, file1))

		diffA, err := collectionsRepo.GetDiff(collectionA, future, 10, false)
		require.NoError(t, err)
		require.Len(t, diffA, 1)
		require.Equal(t, file2, diffA[0].ID)
		require.True(t, diffA[0].IsDeleted)
	})

	t.Run("CleanUpDeletedFilesFromCollection", func(t *testing.T) {
		trashRepo, db := setupTrashTest(t)
		ownerID := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 1, Email: "cleanup-mono@example.com", CreationTime: 1})
		testutil.InsertUsage(t, db, ownerID, 0)
		collectionID := insertObjectTestCollection(t, db, ownerID)
		fileID := insertObjectTestFile(t, db, ownerID)
		linkObjectTestFileToCollection(t, db, collectionID, fileID, ownerID)
		_, err := db.Exec(`INSERT INTO trash(file_id, user_id, collection_id, is_deleted, is_restored, delete_by) VALUES ($1, $2, $3, TRUE, FALSE, 100)`, fileID, ownerID, collectionID)
		require.NoError(t, err)
		future := futureCollectionTime()
		setCollectionTime(t, db, collectionID, future)

		require.NoError(t, trashRepo.CleanUpDeletedFilesFromCollection(t.Context(), []int64{fileID}, ownerID))
		require.Equal(t, future+1, readCollectionTime(t, db, collectionID))
		require.Equal(t, future+1, readCollectionFileTime(t, db, collectionID, fileID))
	})
}

func TestFileMutationsAdvancePastFutureCollectionVersion(t *testing.T) {
	viper.Reset()
	viper.Set("s3.hot_storage.primary", "b2-eu-cen")
	t.Cleanup(viper.Reset)
	s3Config := s3config.NewS3Config()

	t.Run("CreateMetaFile", func(t *testing.T) {
		db := setupFileUsageTest(t)
		ownerID := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 1, Email: "meta-mono@example.com", CreationTime: 1})
		testutil.InsertUsage(t, db, ownerID, 0)
		collectionID := insertObjectTestCollection(t, db, ownerID)
		_, err := db.Exec(`UPDATE collections SET app = 'locker' WHERE collection_id = $1`, collectionID)
		require.NoError(t, err)
		future := futureCollectionTime()
		setCollectionTime(t, db, collectionID, future)

		repository := &FileRepository{DB: db}
		created, err := repository.CreateMetaFile(ente.MetaFile{
			OwnerID:            ownerID,
			CollectionID:       collectionID,
			EncryptedKey:       "meta-key",
			KeyDecryptionNonce: "meta-nonce",
			Metadata:           ente.FileAttributes{EncryptedData: "meta", DecryptionHeader: "hdr"},
			UpdationTime:       2,
		}, ownerID, ente.Locker)
		require.NoError(t, err)
		require.Equal(t, future+1, created.UpdationTime)
		require.Equal(t, future+1, readCollectionTime(t, db, collectionID))
		require.Equal(t, future+1, readFileTime(t, db, created.ID))
		require.Equal(t, future+1, readCollectionFileTime(t, db, collectionID, created.ID))

		_, err = db.Exec(`UPDATE collections SET is_deleted = TRUE WHERE collection_id = $1`, collectionID)
		require.NoError(t, err)
		_, err = repository.CreateMetaFile(ente.MetaFile{
			OwnerID:            ownerID,
			CollectionID:       collectionID,
			EncryptedKey:       "meta-key-2",
			KeyDecryptionNonce: "meta-nonce-2",
			Metadata:           ente.FileAttributes{EncryptedData: "meta2", DecryptionHeader: "hdr2"},
			UpdationTime:       3,
		}, ownerID, ente.Locker)
		require.ErrorIs(t, err, ente.ErrCollectionDeleted)
	})

	t.Run("UpdateAndUpdateThumbnail", func(t *testing.T) {
		db := setupFileUsageTest(t)
		ownerID := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 1, Email: "update-mono@example.com", CreationTime: 1})
		testutil.InsertUsage(t, db, ownerID, 110)
		collectionA := insertObjectTestCollection(t, db, ownerID)
		collectionB := insertObjectTestCollection(t, db, ownerID)
		fileID := insertObjectTestFile(t, db, ownerID)
		linkObjectTestFileToCollection(t, db, collectionA, fileID, ownerID)
		linkObjectTestFileToCollection(t, db, collectionB, fileID, ownerID)
		insertObjectTestKey(t, db, fileID, ente.FILE, "mono-file", 100, []string{"b2-eu-cen"})
		insertObjectTestKey(t, db, fileID, ente.THUMBNAIL, "mono-thumb", 10, []string{"b2-eu-cen"})
		future := futureCollectionTime()
		setCollectionTime(t, db, collectionA, future)

		repository := &FileRepository{
			DB:                db,
			S3Config:          s3Config,
			QueueRepo:         &QueueRepository{DB: db},
			ObjectCleanupRepo: &ObjectCleanupRepository{DB: db},
			ObjectCopiesRepo:  &ObjectCopiesRepository{DB: db},
		}
		committedAt, err := repository.Update(ente.File{
			ID:           fileID,
			OwnerID:      ownerID,
			CollectionID: collectionA,
			UpdationTime: 2,
			File:         ente.FileAttributes{ObjectKey: "mono-file", DecryptionHeader: "fh"},
			Thumbnail:    ente.FileAttributes{ObjectKey: "mono-thumb", DecryptionHeader: "th"},
			Metadata:     ente.FileAttributes{EncryptedData: "new-meta", DecryptionHeader: "mh"},
			Info:         &ente.FileInfo{FileSize: 100, ThumbnailSize: 10},
		}, 100, 10, 0, nil, nil, ente.Photos, FileObjectBuckets{File: "b2-eu-cen", Thumbnail: "b2-eu-cen"})
		require.NoError(t, err)
		require.Equal(t, future+1, committedAt)
		require.Equal(t, future+1, readCollectionTime(t, db, collectionA))
		require.Equal(t, future+1, readCollectionFileTime(t, db, collectionA, fileID))
		require.Equal(t, future+1, readFileTime(t, db, fileID))
		require.Equal(t, int64(2), readCollectionTime(t, db, collectionB))
		require.Equal(t, int64(2), readCollectionFileTime(t, db, collectionB, fileID))

		require.NoError(t, repository.UpdateThumbnail(
			t.Context(),
			fileID,
			ownerID,
			ente.FileAttributes{ObjectKey: "mono-thumb", DecryptionHeader: "th-2"},
			10,
			0,
			nil,
			ente.Photos,
			"b2-eu-cen",
		))
		require.Equal(t, future+2, readCollectionTime(t, db, collectionA))
		require.Equal(t, future+2, readCollectionFileTime(t, db, collectionA, fileID))
		require.Equal(t, future+2, readFileTime(t, db, fileID))
		colBTime := readCollectionTime(t, db, collectionB)
		require.Less(t, colBTime, future)
		require.Equal(t, colBTime, readCollectionFileTime(t, db, collectionB, fileID))
	})

	t.Run("UpdateMagicAttributesScopesBumpPerFile", func(t *testing.T) {
		stored := ente.MagicMetadata{Version: 1, Count: 1, Data: "stored", Header: "header"}
		db, repository, ownerID, file1 := setupMagicMetadataTest(t, stored, false)
		var collectionA int64
		require.NoError(t, db.QueryRow(`SELECT collection_id FROM collection_files WHERE file_id = $1`, file1).Scan(&collectionA))
		collectionB := insertObjectTestCollection(t, db, ownerID)
		file2 := insertObjectTestFile(t, db, ownerID)
		linkObjectTestFileToCollection(t, db, collectionB, file2, ownerID)
		linkObjectTestFileToCollection(t, db, collectionA, file2, ownerID)
		_, err := db.Exec(`UPDATE collection_files SET is_deleted = TRUE, updation_time = 10 WHERE collection_id = $1 AND file_id = $2`, collectionA, file2)
		require.NoError(t, err)
		future := futureCollectionTime()
		setCollectionTime(t, db, collectionA, future)

		err = repository.UpdateMagicAttributes(t.Context(), ownerID, []ente.UpdateMagicMetadata{
			{ID: file1, MagicMetadata: ente.MagicMetadata{Version: 1, Count: 1, Data: "f1", Header: "header"}},
			{ID: file2, MagicMetadata: ente.MagicMetadata{Version: 0, Count: 1, Data: "f2", Header: "header"}},
		}, false, nil)
		require.NoError(t, err)

		require.Equal(t, future+1, readCollectionTime(t, db, collectionA))
		require.Equal(t, future+1, readCollectionFileTime(t, db, collectionA, file1))
		require.Equal(t, future+1, readFileTime(t, db, file1))

		colBTime := readCollectionTime(t, db, collectionB)
		require.Less(t, colBTime, future)
		require.Equal(t, colBTime, readCollectionFileTime(t, db, collectionB, file2))
		require.Equal(t, colBTime, readFileTime(t, db, file2))
		require.Equal(t, int64(10), readCollectionFileTime(t, db, collectionA, file2))
	})
}
