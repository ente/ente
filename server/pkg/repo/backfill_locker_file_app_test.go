package repo

import (
	"database/sql"
	"os"
	"testing"

	"github.com/ente/museum/internal/testutil"
	"github.com/stretchr/testify/require"
)

func TestBackfillLockerFileAppMigration(t *testing.T) {
	testutil.WithServerRoot(t)
	db := testutil.RequireTestDB(t)
	testutil.ResetTables(t, db)
	t.Cleanup(func() { testutil.ResetTables(t, db) })

	ownerID := testutil.InsertUser(t, db, testutil.UserFixture{
		UserID:       1,
		Email:        "locker-backfill@ente.com",
		CreationTime: 1,
	})
	photosCollectionID := insertObjectTestCollection(t, db, ownerID)
	lockerCollectionID := insertObjectTestCollection(t, db, ownerID)
	_, err := db.Exec(`UPDATE collections SET app = 'locker' WHERE collection_id = $1`, lockerCollectionID)
	require.NoError(t, err)

	activeLockerFileID := insertObjectTestFile(t, db, ownerID)
	linkObjectTestFileToCollection(t, db, lockerCollectionID, activeLockerFileID, ownerID)

	trashedLockerFileID := insertObjectTestFile(t, db, ownerID)
	linkObjectTestFileToCollection(t, db, lockerCollectionID, trashedLockerFileID, ownerID)
	_, err = db.Exec(`UPDATE collection_files SET is_deleted = TRUE WHERE collection_id = $1 AND file_id = $2`,
		lockerCollectionID, trashedLockerFileID)
	require.NoError(t, err)
	_, err = db.Exec(`INSERT INTO trash(file_id, user_id, collection_id, delete_by) VALUES ($1, $2, $3, 100)`,
		trashedLockerFileID, ownerID, lockerCollectionID)
	require.NoError(t, err)

	typedLockerFileID := insertObjectTestFile(t, db, ownerID)
	_, err = db.Exec(`UPDATE files SET app = 'locker' WHERE file_id = $1`, typedLockerFileID)
	require.NoError(t, err)
	linkObjectTestFileToCollection(t, db, lockerCollectionID, typedLockerFileID, ownerID)

	activePhotosFileID := insertObjectTestFile(t, db, ownerID)
	linkObjectTestFileToCollection(t, db, photosCollectionID, activePhotosFileID, ownerID)

	unattachedFileID := insertObjectTestFile(t, db, ownerID)

	crossAppFileID := insertObjectTestFile(t, db, ownerID)
	linkObjectTestFileToCollection(t, db, lockerCollectionID, crossAppFileID, ownerID)
	linkObjectTestFileToCollection(t, db, photosCollectionID, crossAppFileID, ownerID)

	softDeletedCrossAppFileID := insertObjectTestFile(t, db, ownerID)
	linkObjectTestFileToCollection(t, db, lockerCollectionID, softDeletedCrossAppFileID, ownerID)
	linkObjectTestFileToCollection(t, db, photosCollectionID, softDeletedCrossAppFileID, ownerID)
	_, err = db.Exec(`UPDATE collection_files SET is_deleted = TRUE WHERE collection_id = $1 AND file_id = $2`,
		photosCollectionID, softDeletedCrossAppFileID)
	require.NoError(t, err)

	upSQL, err := os.ReadFile("migrations/179_backfill_locker_file_app.up.sql")
	require.NoError(t, err)
	_, err = db.Exec(string(upSQL))
	require.NoError(t, err)

	readFileApp := func(fileID int64) sql.NullString {
		t.Helper()
		var app sql.NullString
		require.NoError(t, db.QueryRow(`SELECT app::text FROM files WHERE file_id = $1`, fileID).Scan(&app))
		return app
	}

	require.Equal(t, sql.NullString{String: "locker", Valid: true}, readFileApp(activeLockerFileID))
	require.Equal(t, sql.NullString{String: "locker", Valid: true}, readFileApp(trashedLockerFileID))
	require.Equal(t, sql.NullString{String: "locker", Valid: true}, readFileApp(typedLockerFileID))
	require.False(t, readFileApp(activePhotosFileID).Valid)
	require.False(t, readFileApp(unattachedFileID).Valid)
	require.False(t, readFileApp(crossAppFileID).Valid)
	require.False(t, readFileApp(softDeletedCrossAppFileID).Valid)

	downSQL, err := os.ReadFile("migrations/179_backfill_locker_file_app.down.sql")
	require.NoError(t, err)
	_, err = db.Exec(string(downSQL))
	require.NoError(t, err)
}
