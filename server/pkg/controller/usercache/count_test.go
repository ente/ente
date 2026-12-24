package usercache

import (
	"database/sql"
	"testing"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/internal/testutil"
	"github.com/ente/museum/pkg/repo"
)

func TestGetUsageAndFileCountUsesStoredOrInitializesOnDemand(t *testing.T) {
	db := testutil.RequireTestDB(t)
	testutil.ResetTables(t, db)
	t.Cleanup(func() { testutil.ResetTables(t, db) })

	userID := testutil.InsertUser(t, db, testutil.UserFixture{Email: "count@ente.io", CreationTime: 1})
	testutil.InsertUsageWithFileCounts(t, db, userID, 123, 9, 0)

	controller := &Controller{
		FileRepo: &repo.FileRepository{DB: db},
		UsageRepo: &repo.UsageRepository{
			DB:        db,
			TrashRepo: &repo.TrashRepository{DB: db},
		},
	}

	if _, _, err := controller.GetUsageAndFileCount(t.Context(), userID, ente.Auth); err != ente.ErrInvalidApp {
		t.Fatalf("Auth count error = %v, want %v", err, ente.ErrInvalidApp)
	}
	usage, count, err := controller.GetUsageAndFileCount(t.Context(), userID, ente.Photos)
	if err != nil || usage != 123 || count != 9 {
		t.Fatalf("ready count = (%d, %d, %v), want (123, 9, nil)", usage, count, err)
	}

	if _, err := db.Exec(`UPDATE usage SET photos_file_count = NULL, locker_file_count = NULL WHERE user_id = $1`, userID); err != nil {
		t.Fatal(err)
	}
	var collectionID int64
	if err := db.QueryRow(`INSERT INTO collections(owner_id, encrypted_key, key_decryption_nonce, name, type, attributes, updation_time, app)
		VALUES ($1, 'key', 'nonce', 'Photos', 'album', '{}', 1, 'photos') RETURNING collection_id`, userID).Scan(&collectionID); err != nil {
		t.Fatal(err)
	}
	var activeFileID, staleFileID int64
	if err := db.QueryRow(`INSERT INTO files(owner_id, file_decryption_header, thumbnail_decryption_header, metadata_decryption_header, encrypted_metadata, updation_time)
		VALUES ($1, 'h', 'h', 'h', 'm', 1) RETURNING file_id`, userID).Scan(&activeFileID); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`INSERT INTO collection_files(collection_id, file_id, encrypted_key, key_decryption_nonce, updation_time, c_owner_id, f_owner_id)
		VALUES ($1, $2, 'key', 'nonce', 1, $3, $3)`, collectionID, activeFileID, userID); err != nil {
		t.Fatal(err)
	}

	usage, count, err = controller.GetUsageAndFileCount(t.Context(), userID, ente.Photos)
	if err != nil || usage != 123 || count != 1 {
		t.Fatalf("initialized count = (%d, %d, %v), want (123, 1, nil)", usage, count, err)
	}
	_, photos, locker, err := controller.UsageRepo.GetStoredFileCounts(t.Context(), userID)
	if err != nil || photos != 1 || locker != 0 {
		t.Fatalf("stored counts after init = (%d, %d, %v), want (1, 0, nil)", photos, locker, err)
	}

	if _, err := db.Exec(`UPDATE usage SET photos_file_count = NULL, locker_file_count = NULL WHERE user_id = $1`, userID); err != nil {
		t.Fatal(err)
	}
	if err := db.QueryRow(`INSERT INTO files(owner_id, file_decryption_header, thumbnail_decryption_header, metadata_decryption_header, encrypted_metadata, updation_time)
		VALUES ($1, 'h', 'h', 'h', 'm', 1) RETURNING file_id`, userID).Scan(&staleFileID); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`INSERT INTO collection_files(collection_id, file_id, encrypted_key, key_decryption_nonce, updation_time, c_owner_id, f_owner_id)
		VALUES ($1, $2, 'key', 'nonce', 1, $3, $3)`, collectionID, staleFileID, userID); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`INSERT INTO trash(file_id, collection_id, user_id, delete_by, updated_at, is_deleted)
		VALUES ($1, $2, $3, 1, 1, TRUE)`, staleFileID, collectionID, userID); err != nil {
		t.Fatal(err)
	}

	usage, count, err = controller.GetUsageAndFileCount(t.Context(), userID, ente.Photos)
	if err != nil || usage != 123 || count != 1 {
		t.Fatalf("cleaned count = (%d, %d, %v), want (123, 1, nil)", usage, count, err)
	}
	_, photos, locker, err = controller.UsageRepo.GetStoredFileCounts(t.Context(), userID)
	if err != nil || photos != 1 || locker != 0 {
		t.Fatalf("stored counts after cleanup = (%d, %d, %v), want (1, 0, nil)", photos, locker, err)
	}

	if _, err := db.Exec(`UPDATE usage SET photos_file_count = NULL, locker_file_count = NULL WHERE user_id = $1`, userID); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`INSERT INTO trash(file_id, collection_id, user_id, delete_by, updated_at, is_deleted)
		VALUES ($1, $2, $3, 1, 1, FALSE)`, activeFileID, collectionID, userID); err != nil {
		t.Fatal(err)
	}

	usage, count, err = controller.GetUsageAndFileCount(t.Context(), userID, ente.Photos)
	if err != nil || usage != 123 || count != 1 {
		t.Fatalf("fallback count = (%d, %d, %v), want (123, 1, nil)", usage, count, err)
	}
	var storedPhotos sql.NullInt64
	if err := db.QueryRow(`SELECT photos_file_count FROM usage WHERE user_id = $1`, userID).Scan(&storedPhotos); err != nil {
		t.Fatal(err)
	}
	if storedPhotos.Valid {
		t.Fatalf("ineligible user stored photos_file_count = %d, want NULL", storedPhotos.Int64)
	}
}
