package repo

import (
	"database/sql"
	"errors"
	"testing"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/internal/testutil"
)

func TestUpdateUsageForFileCreationMaintainsCounterState(t *testing.T) {
	db := setupFileUsageTest(t)
	repo := &FileRepository{DB: db}
	tests := []struct {
		name  string
		app   ente.App
		ready bool
	}{
		{name: "ready_photos", app: ente.Photos, ready: true},
		{name: "legacy_photos", app: ente.Photos},
	}

	for i, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			userID := testutil.InsertUser(t, db, testutil.UserFixture{
				UserID:       int64(i + 1),
				Email:        tt.name + "@example.com",
				CreationTime: 1,
			})
			if tt.ready {
				if _, err := db.Exec(`INSERT INTO usage
					(user_id, storage_consumed, photos_file_count, locker_file_count, file_count_source_version)
					VALUES ($1, 10, 2, 3, 7)`, userID); err != nil {
					t.Fatal(err)
				}
			} else {
				testutil.InsertUsage(t, db, userID, 10)
			}

			tx, err := db.BeginTx(t.Context(), nil)
			if err != nil {
				t.Fatal(err)
			}
			usage, err := repo.updateUsageForFileCreation(t.Context(), tx, userID, 5, tt.app)
			if err != nil {
				t.Fatal(err)
			}
			if err := tx.Commit(); err != nil {
				t.Fatal(err)
			}

			var storage, version int64
			var photos, locker sql.NullInt64
			if err := db.QueryRow(`SELECT storage_consumed, photos_file_count, locker_file_count, file_count_source_version
				FROM usage WHERE user_id = $1`, userID).Scan(&storage, &photos, &locker, &version); err != nil {
				t.Fatal(err)
			}
			wantStorage := int64(15)
			if usage != wantStorage || storage != wantStorage {
				t.Fatalf("storage = (%d, %d), want %d", usage, storage, wantStorage)
			}
			if tt.ready {
				if !photos.Valid || photos.Int64 != 3 || !locker.Valid || locker.Int64 != 3 || version != 8 {
					t.Fatalf("counter state = (%v, %v, %d), want (3, 3, 8)", photos, locker, version)
				}
			} else if photos.Valid || locker.Valid || version != 1 {
				t.Fatalf("counter state = (%v, %v, %d), want (NULL, NULL, 1)", photos, locker, version)
			}
		})
	}
}

func TestApplyUsageChangeRequiresUsageRow(t *testing.T) {
	db := setupFileUsageTest(t)
	userID := testutil.InsertUser(t, db, testutil.UserFixture{
		UserID:       1,
		Email:        "missing-usage@example.com",
		CreationTime: 1,
	})
	tx, err := db.BeginTx(t.Context(), nil)
	if err != nil {
		t.Fatal(err)
	}
	defer tx.Rollback()

	_, err = applyUsageChange(t.Context(), tx, userID, usageChange{StorageDelta: 5, PhotosFileDelta: 1})
	if err == nil {
		t.Fatal("applyUsageChange() created a missing usage row")
	}
	if errors.Is(err, sql.ErrNoRows) {
		t.Fatal("applyUsageChange() exposed missing usage row as not found")
	}

	var count int
	if err := db.QueryRow(`SELECT COUNT(*) FROM usage WHERE user_id = $1`, userID).Scan(&count); err != nil {
		t.Fatal(err)
	}
	if count != 0 {
		t.Fatalf("usage row count = %d, want 0", count)
	}
}

func TestApplyUsageChangeClampsNegativeFileCounts(t *testing.T) {
	db := setupFileUsageTest(t)
	readyUserID := testutil.InsertUser(t, db, testutil.UserFixture{
		UserID:       1,
		Email:        "clamp-ready@example.com",
		CreationTime: 1,
	})
	if _, err := db.Exec(`INSERT INTO usage
		(user_id, storage_consumed, photos_file_count, locker_file_count, file_count_source_version)
		VALUES ($1, 10, 1, 2, 7)`, readyUserID); err != nil {
		t.Fatal(err)
	}

	tx, err := db.BeginTx(t.Context(), nil)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := applyUsageChange(t.Context(), tx, readyUserID, usageChange{PhotosFileDelta: -3}); err != nil {
		t.Fatal(err)
	}
	if err := tx.Commit(); err != nil {
		t.Fatal(err)
	}
	assertReadyFileCounts(t, db, readyUserID, 0, 2, 8)

	tx, err = db.BeginTx(t.Context(), nil)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := applyUsageChange(t.Context(), tx, readyUserID, usageChange{LockerFileDelta: -5}); err != nil {
		t.Fatal(err)
	}
	if err := tx.Commit(); err != nil {
		t.Fatal(err)
	}
	assertReadyFileCounts(t, db, readyUserID, 0, 0, 9)

	legacyUserID := testutil.InsertUser(t, db, testutil.UserFixture{
		UserID:       2,
		Email:        "clamp-legacy@example.com",
		CreationTime: 1,
	})
	testutil.InsertUsage(t, db, legacyUserID, 10)

	tx, err = db.BeginTx(t.Context(), nil)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := applyUsageChange(t.Context(), tx, legacyUserID, usageChange{PhotosFileDelta: -1}); err != nil {
		t.Fatal(err)
	}
	if err := tx.Commit(); err != nil {
		t.Fatal(err)
	}
	photos, locker, version := readFileCountState(t, db, legacyUserID)
	if photos.Valid || locker.Valid || version != 1 {
		t.Fatalf("legacy counter state = (%v, %v, %d), want (NULL, NULL, 1)", photos, locker, version)
	}
}

func TestCreateMetaFileUpdatesReadyLockerCount(t *testing.T) {
	db := setupFileUsageTest(t)
	userID := testutil.InsertUser(t, db, testutil.UserFixture{
		UserID:       1,
		Email:        "meta-file@example.com",
		CreationTime: 1,
	})
	if _, err := db.Exec(`INSERT INTO usage
		(user_id, storage_consumed, photos_file_count, locker_file_count, file_count_source_version)
		VALUES ($1, 10, 2, 3, 7)`, userID); err != nil {
		t.Fatal(err)
	}
	var collectionID int64
	if err := db.QueryRow(`INSERT INTO collections
		(owner_id, encrypted_key, key_decryption_nonce, name, type, attributes, updation_time, app)
		VALUES ($1, 'key', 'nonce', 'Locker', 'album', '{}', 1, $2)
		RETURNING collection_id`, userID, ente.Locker).Scan(&collectionID); err != nil {
		t.Fatal(err)
	}

	_, err := (&FileRepository{DB: db}).CreateMetaFile(ente.MetaFile{
		OwnerID:            userID,
		CollectionID:       collectionID,
		EncryptedKey:       "file-key",
		KeyDecryptionNonce: "file-nonce",
		Metadata: ente.FileAttributes{
			EncryptedData:    "metadata",
			DecryptionHeader: "header",
		},
		UpdationTime: 1,
	}, userID, ente.Locker)
	if err != nil {
		t.Fatal(err)
	}

	var storage, photos, locker, version int64
	if err := db.QueryRow(`SELECT storage_consumed, photos_file_count, locker_file_count, file_count_source_version
		FROM usage WHERE user_id = $1`, userID).Scan(&storage, &photos, &locker, &version); err != nil {
		t.Fatal(err)
	}
	if storage != 10 || photos != 2 || locker != 4 || version != 8 {
		t.Fatalf("usage state = (%d, %d, %d, %d), want (10, 2, 4, 8)", storage, photos, locker, version)
	}
	var app string
	if err := db.QueryRow(`SELECT app FROM files WHERE owner_id = $1`, userID).Scan(&app); err != nil {
		t.Fatal(err)
	}
	if app != string(ente.Locker) {
		t.Fatalf("file app = %q, want %q", app, ente.Locker)
	}
	var ready bool
	if err := db.QueryRow(`SELECT file_app_ready FROM usage WHERE user_id = $1`, userID).Scan(&ready); err != nil {
		t.Fatal(err)
	}
	if ready {
		t.Fatal("new usage row unexpectedly has file app provenance marked ready")
	}
}

func setupFileUsageTest(t *testing.T) *sql.DB {
	t.Helper()
	db := testutil.RequireTestDB(t)
	testutil.ResetTables(t, db)
	t.Cleanup(func() { testutil.ResetTables(t, db) })
	return db
}
