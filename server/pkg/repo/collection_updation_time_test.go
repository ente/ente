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

func futureCollectionTime() int64 { return time.Now().Add(time.Hour).UnixMicro() }

func newTestLatencyLogger() *prometheus.HistogramVec {
	return prometheus.NewHistogramVec(prometheus.HistogramOpts{Name: "collection_updation_time_test"}, []string{"method"})
}

func setCollectionTime(t *testing.T, db *sql.DB, collectionID, updationTime int64) {
	t.Helper()
	_, err := db.Exec(`UPDATE collections SET updation_time = $1 WHERE collection_id = $2`, updationTime, collectionID)
	require.NoError(t, err)
}

func readTime(t *testing.T, db *sql.DB, query string, args ...any) int64 {
	t.Helper()
	var got int64
	require.NoError(t, db.QueryRow(query, args...).Scan(&got))
	return got
}

func TestCollectionMutationsAdvancePastFutureCollectionVersion(t *testing.T) {
	t.Run("MoveFiles", func(t *testing.T) {
		repository, db, ownerID := setupCollectionMembershipTest(t)
		repository.LatencyLogger = newTestLatencyLogger()
		fromID, toID := insertObjectTestCollection(t, db, ownerID), insertObjectTestCollection(t, db, ownerID)
		fileID := insertObjectTestFile(t, db, ownerID)
		linkObjectTestFileToCollection(t, db, fromID, fileID, ownerID)
		future := futureCollectionTime()
		setCollectionTime(t, db, fromID, future)

		require.NoError(t, repository.MoveFiles(t.Context(), toID, fromID, []ente.CollectionFileItem{collectionMembershipTestItem(fileID)}, ownerID, ownerID))
		require.Equal(t, future+1, readTime(t, db, `SELECT updation_time FROM collections WHERE collection_id = $1`, fromID))
		require.Equal(t, future+1, readTime(t, db, `SELECT updation_time FROM collection_files WHERE collection_id = $1 AND file_id = $2`, fromID, fileID))
		toTime := readTime(t, db, `SELECT updation_time FROM collections WHERE collection_id = $1`, toID)
		require.Less(t, toTime, future)
		require.Equal(t, toTime, readTime(t, db, `SELECT updation_time FROM collection_files WHERE collection_id = $1 AND file_id = $2`, toID, fileID))

		diff, err := repository.GetDiff(fromID, future, 10, false)
		require.NoError(t, err)
		require.Len(t, diff, 1)
		require.Equal(t, fileID, diff[0].ID)
		require.True(t, diff[0].IsDeleted)
	})

	t.Run("CollectionActionsRemoveFiles", func(t *testing.T) {
		repository, db, ownerID := setupCollectionMembershipTest(t)
		repository.LatencyLogger = newTestLatencyLogger()
		actionsRepo := &CollectionActionsRepository{DB: db}
		shareeID := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 2, Email: "action-sharee@example.com", CreationTime: 1})
		collectionID := insertObjectTestCollection(t, db, ownerID)
		ownerFileID, otherFileID, untouchedID := insertObjectTestFile(t, db, ownerID), insertObjectTestFile(t, db, shareeID), insertObjectTestFile(t, db, ownerID)
		linkObjectTestFileToCollection(t, db, collectionID, ownerFileID, ownerID)
		linkObjectTestFileToCollection(t, db, collectionID, otherFileID, shareeID)
		linkObjectTestFileToCollection(t, db, collectionID, untouchedID, ownerID)
		future := futureCollectionTime()
		setCollectionTime(t, db, collectionID, future)

		collection := &ente.Collection{ID: collectionID, App: string(ente.Photos), Owner: ente.CollectionUser{ID: ownerID}}
		require.NoError(t, actionsRepo.RemoveFiles(t.Context(), collection, shareeID, map[int64][]int64{ownerID: {ownerFileID}, shareeID: {otherFileID}}, false))
		require.Equal(t, future+1, readTime(t, db, `SELECT updation_time FROM collections WHERE collection_id = $1`, collectionID))
		require.Equal(t, int64(1), readTime(t, db, `SELECT updation_time FROM collection_files WHERE collection_id = $1 AND file_id = $2`, collectionID, untouchedID))

		diff, err := repository.GetDiff(collectionID, future, 10, false)
		require.NoError(t, err)
		require.Len(t, diff, 2)
		require.ElementsMatch(t, []int64{ownerFileID, otherFileID}, []int64{diff[0].ID, diff[1].ID})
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
		require.Equal(t, future+1, readTime(t, db, `SELECT updation_time FROM collections WHERE collection_id = $1`, collectionID))
		require.Equal(t, future+1, readTime(t, db, `SELECT updation_time FROM collection_files WHERE collection_id = $1 AND file_id = $2`, collectionID, fileID))
		require.Equal(t, future+1, readTime(t, db, `SELECT updation_time FROM collection_shares WHERE collection_id = $1 AND to_user_id = $2`, collectionID, shareeID))

		shared, err := repository.GetCollectionsSharedWithUser(shareeID, future, ente.Photos, nil)
		require.NoError(t, err)
		require.Len(t, shared, 1)
		require.True(t, shared[0].IsDeleted)
		require.Equal(t, future+1, shared[0].UpdationTime)
	})
}

func TestTrashFilesAdvancesActiveCollectionsWithoutTouchingOldTombstones(t *testing.T) {
	trashRepo, db := setupTrashTest(t)
	collectionsRepo := &CollectionRepository{DB: db, LatencyLogger: newTestLatencyLogger()}
	ownerID := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 1, Email: "trash-mono@example.com", CreationTime: 1})
	testutil.InsertUsage(t, db, ownerID, 0)
	collectionA, collectionB := insertObjectTestCollection(t, db, ownerID), insertObjectTestCollection(t, db, ownerID)
	file1, file2 := insertObjectTestFile(t, db, ownerID), insertObjectTestFile(t, db, ownerID)

	linkObjectTestFileToCollection(t, db, collectionA, file1, ownerID)
	_, err := db.Exec(`UPDATE collection_files SET is_deleted = TRUE, updation_time = 10 WHERE collection_id = $1 AND file_id = $2`, collectionA, file1)
	require.NoError(t, err)
	linkObjectTestFileToCollection(t, db, collectionB, file1, ownerID)
	linkObjectTestFileToCollection(t, db, collectionA, file2, ownerID)
	future := futureCollectionTime()
	setCollectionTime(t, db, collectionA, future)

	require.NoError(t, trashRepo.TrashFiles(t.Context(), ownerID, ente.TrashRequest{
		OwnerID:    ownerID,
		TrashItems: []ente.TrashItemRequest{{FileID: file1, CollectionID: collectionB}, {FileID: file2, CollectionID: collectionA}},
	}, ente.ModerationRejected))
	require.Equal(t, future+1, readTime(t, db, `SELECT updation_time FROM collections WHERE collection_id = $1`, collectionA))
	require.Equal(t, int64(10), readTime(t, db, `SELECT updation_time FROM collection_files WHERE collection_id = $1 AND file_id = $2`, collectionA, file1))
	colBTime := readTime(t, db, `SELECT updation_time FROM collections WHERE collection_id = $1`, collectionB)
	require.Less(t, colBTime, future)
	require.Equal(t, colBTime, readTime(t, db, `SELECT updation_time FROM collection_files WHERE collection_id = $1 AND file_id = $2`, collectionB, file1))

	diffA, err := collectionsRepo.GetDiff(collectionA, future, 10, false)
	require.NoError(t, err)
	require.Len(t, diffA, 1)
	require.Equal(t, file2, diffA[0].ID)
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
		meta := ente.MetaFile{OwnerID: ownerID, CollectionID: collectionID, EncryptedKey: "k", KeyDecryptionNonce: "n", Metadata: ente.FileAttributes{EncryptedData: "m", DecryptionHeader: "h"}, UpdationTime: 2}
		created, err := repository.CreateMetaFile(meta, ownerID, ente.Locker)
		require.NoError(t, err)
		require.Equal(t, future+1, created.UpdationTime)
		require.Equal(t, future+1, readTime(t, db, `SELECT updation_time FROM files WHERE file_id = $1`, created.ID))
		require.Equal(t, future+1, readTime(t, db, `SELECT updation_time FROM collection_files WHERE collection_id = $1 AND file_id = $2`, collectionID, created.ID))

		_, err = db.Exec(`UPDATE collections SET is_deleted = TRUE WHERE collection_id = $1`, collectionID)
		require.NoError(t, err)
		_, err = repository.CreateMetaFile(meta, ownerID, ente.Locker)
		require.ErrorIs(t, err, ente.ErrCollectionDeleted)
	})

	t.Run("Update", func(t *testing.T) {
		db := setupFileUsageTest(t)
		ownerID := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 1, Email: "update-mono@example.com", CreationTime: 1})
		testutil.InsertUsage(t, db, ownerID, 110)
		collectionA, collectionB := insertObjectTestCollection(t, db, ownerID), insertObjectTestCollection(t, db, ownerID)
		fileID := insertObjectTestFile(t, db, ownerID)
		linkObjectTestFileToCollection(t, db, collectionA, fileID, ownerID)
		linkObjectTestFileToCollection(t, db, collectionB, fileID, ownerID)
		insertObjectTestKey(t, db, fileID, ente.FILE, "mono-file", 100, []string{"b2-eu-cen"})
		insertObjectTestKey(t, db, fileID, ente.THUMBNAIL, "mono-thumb", 10, []string{"b2-eu-cen"})
		future := futureCollectionTime()
		setCollectionTime(t, db, collectionA, future)

		repository := &FileRepository{DB: db, S3Config: s3Config, QueueRepo: &QueueRepository{DB: db}, ObjectCleanupRepo: &ObjectCleanupRepository{DB: db}, ObjectCopiesRepo: &ObjectCopiesRepository{DB: db}}
		committedAt, err := repository.Update(ente.File{
			ID: fileID, OwnerID: ownerID, CollectionID: collectionA, UpdationTime: 2,
			File: ente.FileAttributes{ObjectKey: "mono-file", DecryptionHeader: "fh"}, Thumbnail: ente.FileAttributes{ObjectKey: "mono-thumb", DecryptionHeader: "th"},
			Metadata: ente.FileAttributes{EncryptedData: "new-meta", DecryptionHeader: "mh"}, Info: &ente.FileInfo{FileSize: 100, ThumbnailSize: 10},
		}, 100, 10, 0, nil, nil, ente.Photos, FileObjectBuckets{File: "b2-eu-cen", Thumbnail: "b2-eu-cen"})
		require.NoError(t, err)
		require.Equal(t, future+1, committedAt)
		require.Equal(t, future+1, readTime(t, db, `SELECT updation_time FROM files WHERE file_id = $1`, fileID))
		require.Equal(t, future+1, readTime(t, db, `SELECT updation_time FROM collection_files WHERE collection_id = $1 AND file_id = $2`, collectionA, fileID))
		require.Equal(t, int64(2), readTime(t, db, `SELECT updation_time FROM collection_files WHERE collection_id = $1 AND file_id = $2`, collectionB, fileID))
	})

	t.Run("UpdateMagicAttributesScopesBumpPerFile", func(t *testing.T) {
		db, repository, ownerID, file1 := setupMagicMetadataTest(t, ente.MagicMetadata{Version: 1, Count: 1, Data: "stored", Header: "header"}, false)
		collectionA := readTime(t, db, `SELECT collection_id FROM collection_files WHERE file_id = $1`, file1)
		collectionB := insertObjectTestCollection(t, db, ownerID)
		file2 := insertObjectTestFile(t, db, ownerID)
		linkObjectTestFileToCollection(t, db, collectionB, file2, ownerID)
		linkObjectTestFileToCollection(t, db, collectionA, file2, ownerID)
		_, err := db.Exec(`UPDATE collection_files SET is_deleted = TRUE, updation_time = 10 WHERE collection_id = $1 AND file_id = $2`, collectionA, file2)
		require.NoError(t, err)
		future := futureCollectionTime()
		setCollectionTime(t, db, collectionA, future)

		require.NoError(t, repository.UpdateMagicAttributes(t.Context(), ownerID, []ente.UpdateMagicMetadata{
			{ID: file1, MagicMetadata: ente.MagicMetadata{Version: 1, Count: 1, Data: "f1", Header: "header"}},
			{ID: file2, MagicMetadata: ente.MagicMetadata{Version: 0, Count: 1, Data: "f2", Header: "header"}},
		}, false, nil))
		require.Equal(t, future+1, readTime(t, db, `SELECT updation_time FROM files WHERE file_id = $1`, file1))
		colBTime := readTime(t, db, `SELECT updation_time FROM collections WHERE collection_id = $1`, collectionB)
		require.Less(t, colBTime, future)
		require.Equal(t, colBTime, readTime(t, db, `SELECT updation_time FROM files WHERE file_id = $1`, file2))
		require.Equal(t, int64(10), readTime(t, db, `SELECT updation_time FROM collection_files WHERE collection_id = $1 AND file_id = $2`, collectionA, file2))
	})
}
