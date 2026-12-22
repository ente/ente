package repo

import (
	"database/sql"
	"errors"
	"testing"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/internal/testutil"
	"github.com/lib/pq"
)

func TestObjectLookupDBUsesLatencySensitiveDBWhenPresent(t *testing.T) {
	primaryDB := &sql.DB{}
	latencySensitiveDB := &sql.DB{}
	repository := &ObjectRepository{DB: primaryDB, LatencySensitiveDB: latencySensitiveDB}

	if got := repository.objectLookupDB(); got != latencySensitiveDB {
		t.Fatal("expected object lookup DB to use LatencySensitiveDB")
	}
}

func TestObjectLookupDBFallsBackToPrimaryDB(t *testing.T) {
	primaryDB := &sql.DB{}
	repository := &ObjectRepository{DB: primaryDB}

	if got := repository.objectLookupDB(); got != primaryDB {
		t.Fatal("expected object lookup DB to fall back to DB")
	}
}

func TestGetObjectReferenceStatuses(t *testing.T) {
	repository, db := setupAccessibleObjectTest(t)

	ownerID := testutil.InsertUser(t, db, testutil.UserFixture{
		UserID:       1,
		Email:        "reference-status-owner@ente.com",
		CreationTime: 1,
	})
	fileID := insertObjectTestFile(t, db, ownerID)
	insertObjectTestKey(t, db, fileID, ente.FILE, "in-object-keys", 100, []string{"b2-eu-cen"})
	if _, err := db.Exec(`INSERT INTO temp_objects(object_key, expiration_time) VALUES($1, $2)`, "in-temp-objects", int64(1)); err != nil {
		t.Fatalf("failed to insert temp object: %v", err)
	}

	statuses, err := repository.GetObjectReferenceStatuses(t.Context(), []string{"in-object-keys", "in-temp-objects", "unreferenced"})
	if err != nil {
		t.Fatalf("GetObjectReferenceStatuses() error = %v", err)
	}
	if !statuses["in-object-keys"].InObjectKeys || statuses["in-object-keys"].InTempObjects {
		t.Fatalf("unexpected object_keys status: %+v", statuses["in-object-keys"])
	}
	if statuses["in-temp-objects"].InObjectKeys || !statuses["in-temp-objects"].InTempObjects {
		t.Fatalf("unexpected temp_objects status: %+v", statuses["in-temp-objects"])
	}
	if statuses["unreferenced"].InObjectKeys || statuses["unreferenced"].InTempObjects {
		t.Fatalf("unexpected unreferenced status: %+v", statuses["unreferenced"])
	}
}

func TestGetAccessibleObjectAllowsOwnerFileAndThumbnail(t *testing.T) {
	repository, db := setupAccessibleObjectTest(t)

	ownerID := testutil.InsertUser(t, db, testutil.UserFixture{
		UserID:       1,
		Email:        "owner-object@ente.com",
		CreationTime: 1,
	})
	fileID := insertObjectTestFile(t, db, ownerID)
	insertObjectTestKey(t, db, fileID, ente.FILE, "owner-file-object", 100, []string{"b2-eu-cen"})
	insertObjectTestKey(t, db, fileID, ente.THUMBNAIL, "owner-thumbnail-object", 10, []string{"b2-eu-cen"})

	fileObject, err := repository.GetAccessibleObject(t.Context(), fileID, ownerID, ente.FILE)
	if err != nil {
		t.Fatalf("GetAccessibleObject(file) error = %v", err)
	}
	if fileObject.ObjectKey != "owner-file-object" || fileObject.FileSize != 100 || fileObject.Type != ente.FILE {
		t.Fatalf("unexpected file object: %+v", fileObject)
	}

	thumbnailObject, err := repository.GetAccessibleObject(t.Context(), fileID, ownerID, ente.THUMBNAIL)
	if err != nil {
		t.Fatalf("GetAccessibleObject(thumbnail) error = %v", err)
	}
	if thumbnailObject.ObjectKey != "owner-thumbnail-object" || thumbnailObject.FileSize != 10 || thumbnailObject.Type != ente.THUMBNAIL {
		t.Fatalf("unexpected thumbnail object: %+v", thumbnailObject)
	}
}

func TestGetAccessibleObjectAllowsSharedFile(t *testing.T) {
	repository, db := setupAccessibleObjectTest(t)

	ownerID := testutil.InsertUser(t, db, testutil.UserFixture{
		UserID:       1,
		Email:        "shared-owner-object@ente.com",
		CreationTime: 1,
	})
	actorID := testutil.InsertUser(t, db, testutil.UserFixture{
		UserID:       2,
		Email:        "shared-actor-object@ente.com",
		CreationTime: 1,
	})
	collectionID := insertObjectTestCollection(t, db, ownerID)
	insertObjectTestCollectionShare(t, db, collectionID, ownerID, actorID)
	fileID := insertObjectTestFile(t, db, ownerID)
	linkObjectTestFileToCollection(t, db, collectionID, fileID, ownerID)
	insertObjectTestKey(t, db, fileID, ente.FILE, "shared-file-object", 100, []string{"b2-eu-cen"})

	fileObject, err := repository.GetAccessibleObject(t.Context(), fileID, actorID, ente.FILE)
	if err != nil {
		t.Fatalf("GetAccessibleObject(shared file) error = %v", err)
	}
	if fileObject.ObjectKey != "shared-file-object" {
		t.Fatalf("unexpected shared file object: %+v", fileObject)
	}

	_, err = db.Exec(`UPDATE collection_shares SET acceptance_status = 'PENDING', role_type = 'ADMIN'
		WHERE collection_id = $1 AND to_user_id = $2`, collectionID, actorID)
	if err != nil {
		t.Fatal(err)
	}
	insertObjectTestKey(t, db, fileID, ente.THUMBNAIL, "shared-thumbnail-object", 50, []string{"b2-eu-cen"})
	for _, objectType := range []ente.ObjectType{ente.FILE, ente.THUMBNAIL} {
		_, err = repository.GetAccessibleObject(t.Context(), fileID, actorID, objectType)
		if !errors.Is(err, ente.ErrPermissionDenied) {
			t.Fatalf("expected permission denied for pending admin on %v, got %v", objectType, err)
		}
	}
}

func TestGetAccessibleObjectRejectsUnsharedForeignFile(t *testing.T) {
	repository, db := setupAccessibleObjectTest(t)

	ownerID := testutil.InsertUser(t, db, testutil.UserFixture{
		UserID:       1,
		Email:        "unshared-owner-object@ente.com",
		CreationTime: 1,
	})
	actorID := testutil.InsertUser(t, db, testutil.UserFixture{
		UserID:       2,
		Email:        "unshared-actor-object@ente.com",
		CreationTime: 1,
	})
	fileID := insertObjectTestFile(t, db, ownerID)
	insertObjectTestKey(t, db, fileID, ente.FILE, "unshared-file-object", 100, []string{"b2-eu-cen"})

	_, err := repository.GetAccessibleObject(t.Context(), fileID, actorID, ente.FILE)
	if !errors.Is(err, ente.ErrPermissionDenied) {
		t.Fatalf("expected permission denied, got %v", err)
	}
}

func TestGetAccessibleObjectReturnsNoRowsForAllowedFileWithMissingObject(t *testing.T) {
	repository, db := setupAccessibleObjectTest(t)

	ownerID := testutil.InsertUser(t, db, testutil.UserFixture{
		UserID:       1,
		Email:        "missing-object-owner@ente.com",
		CreationTime: 1,
	})
	fileID := insertObjectTestFile(t, db, ownerID)

	_, err := repository.GetAccessibleObject(t.Context(), fileID, ownerID, ente.FILE)
	if !errors.Is(err, sql.ErrNoRows) {
		t.Fatalf("expected sql.ErrNoRows, got %v", err)
	}
}

func TestGetAccessibleObjectReturnsNoRowsForMissingFile(t *testing.T) {
	repository, _ := setupAccessibleObjectTest(t)

	_, err := repository.GetAccessibleObject(t.Context(), 404, 1, ente.FILE)
	if !errors.Is(err, sql.ErrNoRows) {
		t.Fatalf("expected sql.ErrNoRows, got %v", err)
	}
}

func TestGetAccessibleObjectReturnsNoRowsForDeletedObject(t *testing.T) {
	repository, db := setupAccessibleObjectTest(t)

	ownerID := testutil.InsertUser(t, db, testutil.UserFixture{
		UserID:       1,
		Email:        "deleted-object-owner@ente.com",
		CreationTime: 1,
	})
	fileID := insertObjectTestFile(t, db, ownerID)
	insertObjectTestKey(t, db, fileID, ente.FILE, "deleted-file-object", 100, []string{"b2-eu-cen"})
	if _, err := db.Exec(`UPDATE object_keys SET is_deleted = TRUE WHERE file_id = $1 AND o_type = $2`, fileID, ente.FILE); err != nil {
		t.Fatalf("failed to mark object deleted: %v", err)
	}

	_, err := repository.GetAccessibleObject(t.Context(), fileID, ownerID, ente.FILE)
	if !errors.Is(err, sql.ErrNoRows) {
		t.Fatalf("expected sql.ErrNoRows, got %v", err)
	}
}

func TestGetAccessibleObjectWithDCsReturnsDatacenters(t *testing.T) {
	repository, db := setupAccessibleObjectTest(t)

	ownerID := testutil.InsertUser(t, db, testutil.UserFixture{
		UserID:       1,
		Email:        "dcs-owner-object@ente.com",
		CreationTime: 1,
	})
	fileID := insertObjectTestFile(t, db, ownerID)
	wantDCs := []string{"b2-eu-cen", "wasabi-eu-central-2-v3"}
	insertObjectTestKey(t, db, fileID, ente.FILE, "dcs-file-object", 100, wantDCs)

	fileObject, gotDCs, err := repository.GetAccessibleObjectWithDCs(t.Context(), fileID, ownerID, ente.FILE)
	if err != nil {
		t.Fatalf("GetAccessibleObjectWithDCs() error = %v", err)
	}
	if fileObject.ObjectKey != "dcs-file-object" {
		t.Fatalf("unexpected object: %+v", fileObject)
	}
	if len(gotDCs) != len(wantDCs) {
		t.Fatalf("unexpected datacenters: got %v want %v", gotDCs, wantDCs)
	}
	for i := range wantDCs {
		if gotDCs[i] != wantDCs[i] {
			t.Fatalf("unexpected datacenters: got %v want %v", gotDCs, wantDCs)
		}
	}
}

func TestGetOwnedObjectAllowsOwner(t *testing.T) {
	repository, db := setupAccessibleObjectTest(t)

	ownerID := testutil.InsertUser(t, db, testutil.UserFixture{
		UserID:       1,
		Email:        "owned-object-owner@ente.com",
		CreationTime: 1,
	})
	fileID := insertObjectTestFile(t, db, ownerID)
	insertObjectTestKey(t, db, fileID, ente.FILE, "owned-file-object", 100, []string{"b2-eu-cen"})

	fileObject, err := repository.GetOwnedObject(t.Context(), fileID, ownerID, ente.FILE)
	if err != nil {
		t.Fatalf("GetOwnedObject() error = %v", err)
	}
	if fileObject.ObjectKey != "owned-file-object" || fileObject.FileSize != 100 || fileObject.Type != ente.FILE {
		t.Fatalf("unexpected owned file object: %+v", fileObject)
	}
}

func TestGetOwnedObjectRejectsForeignOwner(t *testing.T) {
	repository, db := setupAccessibleObjectTest(t)

	ownerID := testutil.InsertUser(t, db, testutil.UserFixture{
		UserID:       1,
		Email:        "owned-object-real-owner@ente.com",
		CreationTime: 1,
	})
	actorID := testutil.InsertUser(t, db, testutil.UserFixture{
		UserID:       2,
		Email:        "owned-object-actor@ente.com",
		CreationTime: 1,
	})
	fileID := insertObjectTestFile(t, db, ownerID)
	insertObjectTestKey(t, db, fileID, ente.FILE, "foreign-owned-file-object", 100, []string{"b2-eu-cen"})

	_, err := repository.GetOwnedObject(t.Context(), fileID, actorID, ente.FILE)
	if !errors.Is(err, ente.ErrPermissionDenied) {
		t.Fatalf("expected permission denied, got %v", err)
	}
}

func TestGetOwnedObjectReturnsNoRowsForOwnedFileWithMissingObject(t *testing.T) {
	repository, db := setupAccessibleObjectTest(t)

	ownerID := testutil.InsertUser(t, db, testutil.UserFixture{
		UserID:       1,
		Email:        "owned-object-missing-owner@ente.com",
		CreationTime: 1,
	})
	fileID := insertObjectTestFile(t, db, ownerID)

	_, err := repository.GetOwnedObject(t.Context(), fileID, ownerID, ente.FILE)
	if !errors.Is(err, sql.ErrNoRows) {
		t.Fatalf("expected sql.ErrNoRows, got %v", err)
	}
}

func TestGetCollectionObjectAllowsCollectionFile(t *testing.T) {
	repository, db := setupAccessibleObjectTest(t)

	ownerID := testutil.InsertUser(t, db, testutil.UserFixture{
		UserID:       1,
		Email:        "collection-object-owner@ente.com",
		CreationTime: 1,
	})
	collectionID := insertObjectTestCollection(t, db, ownerID)
	fileID := insertObjectTestFile(t, db, ownerID)
	linkObjectTestFileToCollection(t, db, collectionID, fileID, ownerID)
	insertObjectTestKey(t, db, fileID, ente.THUMBNAIL, "collection-thumbnail-object", 10, []string{"b2-eu-cen"})

	thumbnailObject, err := repository.GetCollectionObject(t.Context(), collectionID, fileID, ente.THUMBNAIL, nil)
	if err != nil {
		t.Fatalf("GetCollectionObject() error = %v", err)
	}
	if thumbnailObject.ObjectKey != "collection-thumbnail-object" || thumbnailObject.Type != ente.THUMBNAIL {
		t.Fatalf("unexpected collection thumbnail object: %+v", thumbnailObject)
	}
}

func TestGetCollectionObjectRejectsFileOutsideCollection(t *testing.T) {
	repository, db := setupAccessibleObjectTest(t)

	ownerID := testutil.InsertUser(t, db, testutil.UserFixture{
		UserID:       1,
		Email:        "collection-object-outside-owner@ente.com",
		CreationTime: 1,
	})
	collectionID := insertObjectTestCollection(t, db, ownerID)
	fileID := insertObjectTestFile(t, db, ownerID)
	insertObjectTestKey(t, db, fileID, ente.FILE, "outside-collection-file-object", 100, []string{"b2-eu-cen"})

	_, err := repository.GetCollectionObject(t.Context(), collectionID, fileID, ente.FILE, nil)
	if !errors.Is(err, ente.ErrPermissionDenied) {
		t.Fatalf("expected permission denied, got %v", err)
	}
}

func TestGetCollectionObjectReturnsNoRowsForMissingObject(t *testing.T) {
	repository, db := setupAccessibleObjectTest(t)

	ownerID := testutil.InsertUser(t, db, testutil.UserFixture{
		UserID:       1,
		Email:        "collection-object-missing-owner@ente.com",
		CreationTime: 1,
	})
	collectionID := insertObjectTestCollection(t, db, ownerID)
	fileID := insertObjectTestFile(t, db, ownerID)
	linkObjectTestFileToCollection(t, db, collectionID, fileID, ownerID)

	_, err := repository.GetCollectionObject(t.Context(), collectionID, fileID, ente.FILE, nil)
	if !errors.Is(err, sql.ErrNoRows) {
		t.Fatalf("expected sql.ErrNoRows, got %v", err)
	}
}

func TestGetCollectionObjectRejectsDeletedCollectionFile(t *testing.T) {
	repository, db := setupAccessibleObjectTest(t)

	ownerID := testutil.InsertUser(t, db, testutil.UserFixture{
		UserID:       1,
		Email:        "collection-object-deleted-owner@ente.com",
		CreationTime: 1,
	})
	collectionID := insertObjectTestCollection(t, db, ownerID)
	fileID := insertObjectTestFile(t, db, ownerID)
	linkObjectTestFileToCollection(t, db, collectionID, fileID, ownerID)
	insertObjectTestKey(t, db, fileID, ente.FILE, "deleted-collection-file-object", 100, []string{"b2-eu-cen"})
	if _, err := db.Exec(`UPDATE collection_files SET is_deleted = TRUE WHERE collection_id = $1 AND file_id = $2`, collectionID, fileID); err != nil {
		t.Fatalf("failed to mark collection file deleted: %v", err)
	}

	_, err := repository.GetCollectionObject(t.Context(), collectionID, fileID, ente.FILE, nil)
	if !errors.Is(err, ente.ErrPermissionDenied) {
		t.Fatalf("expected permission denied, got %v", err)
	}
}

func setupAccessibleObjectTest(t *testing.T) (*ObjectRepository, *sql.DB) {
	t.Helper()

	testutil.WithServerRoot(t)
	db := testutil.RequireTestDB(t)
	testutil.ResetTables(t, db)
	t.Cleanup(func() {
		testutil.ResetTables(t, db)
	})

	return &ObjectRepository{DB: db, LatencySensitiveDB: db}, db
}

func insertObjectTestFile(t *testing.T, db *sql.DB, ownerID int64) int64 {
	t.Helper()

	var fileID int64
	err := db.QueryRow(
		`INSERT INTO files(owner_id, file_decryption_header, thumbnail_decryption_header, metadata_decryption_header, encrypted_metadata, updation_time, info)
		 VALUES($1, $2, $3, $4, $5, $6, $7::jsonb)
		 RETURNING file_id`,
		ownerID,
		"file-header",
		"thumbnail-header",
		"metadata-header",
		"encrypted-metadata",
		int64(1),
		"{}",
	).Scan(&fileID)
	if err != nil {
		t.Fatalf("failed to insert file for owner %d: %v", ownerID, err)
	}
	return fileID
}

func insertObjectTestKey(t *testing.T, db *sql.DB, fileID int64, objType ente.ObjectType, objectKey string, size int64, datacenters []string) {
	t.Helper()

	_, err := db.Exec(
		`INSERT INTO object_keys(file_id, o_type, object_key, size, datacenters)
		 VALUES($1, $2, $3, $4, $5)`,
		fileID,
		objType,
		objectKey,
		size,
		pq.StringArray(datacenters),
	)
	if err != nil {
		t.Fatalf("failed to insert object key for file %d: %v", fileID, err)
	}
}

func insertObjectTestCollection(t *testing.T, db *sql.DB, ownerID int64) int64 {
	t.Helper()

	var collectionID int64
	err := db.QueryRow(
		`INSERT INTO collections(owner_id, encrypted_key, key_decryption_nonce, name, type, attributes, updation_time, app)
		 VALUES($1, $2, $3, $4, $5, $6::jsonb, $7, $8)
		 RETURNING collection_id`,
		ownerID,
		"encrypted-key",
		"key-nonce",
		"Test collection",
		"album",
		"{}",
		int64(1),
		string(ente.Photos),
	).Scan(&collectionID)
	if err != nil {
		t.Fatalf("failed to insert collection for owner %d: %v", ownerID, err)
	}
	return collectionID
}

func insertObjectTestCollectionShare(t *testing.T, db *sql.DB, collectionID int64, fromUserID int64, toUserID int64) {
	t.Helper()

	_, err := db.Exec(
		`INSERT INTO collection_shares(collection_id, from_user_id, to_user_id, encrypted_key, updation_time, role_type, shared_at)
		 VALUES($1, $2, $3, $4, $5, $6, $7)`,
		collectionID,
		fromUserID,
		toUserID,
		"share-key",
		int64(1),
		string(ente.VIEWER),
		int64(1),
	)
	if err != nil {
		t.Fatalf("failed to insert collection share for collection %d: %v", collectionID, err)
	}
}

func linkObjectTestFileToCollection(t *testing.T, db *sql.DB, collectionID int64, fileID int64, ownerID int64) {
	t.Helper()

	_, err := db.Exec(
		`INSERT INTO collection_files(collection_id, file_id, encrypted_key, key_decryption_nonce, updation_time, c_owner_id, f_owner_id)
		 VALUES($1, $2, $3, $4, $5, $6, $7)`,
		collectionID,
		fileID,
		"collection-file-key",
		"collection-file-nonce",
		int64(1),
		ownerID,
		ownerID,
	)
	if err != nil {
		t.Fatalf("failed to link file %d to collection %d: %v", fileID, collectionID, err)
	}
}

func TestGetCollectionObjectUploadBucket(t *testing.T) {
	t.Run("active object in collection", func(t *testing.T) {
		repository, db := setupAccessibleObjectTest(t)
		ownerID := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 1, Email: "collection-bucket-owner@ente.com", CreationTime: 1})
		collectionID := insertObjectTestCollection(t, db, ownerID)
		otherCollectionID := insertObjectTestCollection(t, db, ownerID)
		fileID := insertObjectTestFile(t, db, ownerID)
		linkObjectTestFileToCollection(t, db, collectionID, fileID, ownerID)
		insertObjectTestKey(t, db, fileID, ente.FILE, "1/active-object", 100, []string{"b2-eu-cen", "wasabi-eu-central-2-v3"})

		bucket, err := repository.GetCollectionObjectUploadBucket(t.Context(), "1/active-object", ownerID, collectionID, nil)
		if err != nil {
			t.Fatalf("expected nil error, got %v", err)
		}
		if bucket != "b2-eu-cen" {
			t.Fatalf("expected b2-eu-cen, got %q", bucket)
		}

		_, err = repository.GetCollectionObjectUploadBucket(t.Context(), "1/active-object", ownerID, otherCollectionID, nil)
		if !errors.Is(err, sql.ErrNoRows) {
			t.Fatalf("expected sql.ErrNoRows for other collection, got %v", err)
		}
	})

	t.Run("collaborator file owned by another user", func(t *testing.T) {
		repository, db := setupAccessibleObjectTest(t)
		ownerID := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 1, Email: "collection-bucket-cowner@ente.com", CreationTime: 1})
		collaboratorID := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 2, Email: "collection-bucket-collab@ente.com", CreationTime: 1})
		collectionID := insertObjectTestCollection(t, db, ownerID)
		fileID := insertObjectTestFile(t, db, collaboratorID)
		linkObjectTestFileToCollection(t, db, collectionID, fileID, collaboratorID)
		insertObjectTestKey(t, db, fileID, ente.FILE, "2/collab-object", 100, []string{"b2-eu-cen"})

		_, err := repository.GetCollectionObjectUploadBucket(t.Context(), "2/collab-object", ownerID, collectionID, nil)
		if !errors.Is(err, sql.ErrNoRows) {
			t.Fatalf("expected sql.ErrNoRows for collaborator file, got %v", err)
		}
	})

	t.Run("soft deleted object", func(t *testing.T) {
		repository, db := setupAccessibleObjectTest(t)
		ownerID := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 1, Email: "collection-bucket-delobj@ente.com", CreationTime: 1})
		collectionID := insertObjectTestCollection(t, db, ownerID)
		fileID := insertObjectTestFile(t, db, ownerID)
		linkObjectTestFileToCollection(t, db, collectionID, fileID, ownerID)
		insertObjectTestKey(t, db, fileID, ente.FILE, "1/deleted-object", 100, []string{"b2-eu-cen"})
		if _, err := db.Exec(`UPDATE object_keys SET is_deleted = TRUE WHERE object_key = $1`, "1/deleted-object"); err != nil {
			t.Fatalf("failed to soft delete object: %v", err)
		}

		_, err := repository.GetCollectionObjectUploadBucket(t.Context(), "1/deleted-object", ownerID, collectionID, nil)
		if !errors.Is(err, sql.ErrNoRows) {
			t.Fatalf("expected sql.ErrNoRows for deleted object, got %v", err)
		}
	})

	t.Run("deleted and pending remove collection memberships", func(t *testing.T) {
		for _, mutation := range []string{
			`UPDATE collection_files SET is_deleted = TRUE WHERE collection_id = $1 AND file_id = $2`,
			`UPDATE collection_files SET action = 'REMOVE' WHERE collection_id = $1 AND file_id = $2`,
		} {
			t.Run(mutation, func(t *testing.T) {
				repository, db := setupAccessibleObjectTest(t)
				ownerID := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 1, Email: "collection-bucket-inactive@ente.com", CreationTime: 1})
				collectionID := insertObjectTestCollection(t, db, ownerID)
				fileID := insertObjectTestFile(t, db, ownerID)
				linkObjectTestFileToCollection(t, db, collectionID, fileID, ownerID)
				insertObjectTestKey(t, db, fileID, ente.FILE, "1/inactive-object", 100, []string{"b2-eu-cen"})
				if _, err := db.Exec(mutation, collectionID, fileID); err != nil {
					t.Fatalf("failed to update collection membership: %v", err)
				}

				_, err := repository.GetCollectionObjectUploadBucket(t.Context(), "1/inactive-object", ownerID, collectionID, nil)
				if !errors.Is(err, sql.ErrNoRows) {
					t.Fatalf("expected sql.ErrNoRows for inactive membership, got %v", err)
				}
			})
		}
	})

	t.Run("empty datacenters", func(t *testing.T) {
		repository, db := setupAccessibleObjectTest(t)
		ownerID := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 1, Email: "collection-bucket-empty@ente.com", CreationTime: 1})
		collectionID := insertObjectTestCollection(t, db, ownerID)
		fileID := insertObjectTestFile(t, db, ownerID)
		linkObjectTestFileToCollection(t, db, collectionID, fileID, ownerID)
		insertObjectTestKey(t, db, fileID, ente.FILE, "1/empty-dc-object", 100, []string{})

		_, err := repository.GetCollectionObjectUploadBucket(t.Context(), "1/empty-dc-object", ownerID, collectionID, nil)
		var apiErr *ente.ApiError
		if !errors.As(err, &apiErr) || apiErr.Code != ente.BadRequest || apiErr.Message != "object upload bucket not found" {
			t.Fatalf("expected bad request 'object upload bucket not found', got %v", err)
		}
	})

	t.Run("pending object", func(t *testing.T) {
		repository, db := setupAccessibleObjectTest(t)
		ownerID := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 1, Email: "collection-bucket-pending@ente.com", CreationTime: 1})
		collectionID := insertObjectTestCollection(t, db, ownerID)
		fileID := insertObjectTestFile(t, db, ownerID)
		linkObjectTestFileToCollection(t, db, collectionID, fileID, ownerID)
		insertObjectTestKey(t, db, fileID, ente.FILE, "1/pending-object", 100, []string{"b2-eu-cen"})
		if _, err := db.Exec(`UPDATE collection_files SET moderation_status = $1, anon_user_id = $2 WHERE collection_id = $3 AND file_id = $4`,
			ente.ModerationPending, "guest-1", collectionID, fileID); err != nil {
			t.Fatalf("failed to mark object pending: %v", err)
		}

		if _, err := repository.GetCollectionObjectUploadBucket(t.Context(), "1/pending-object", ownerID, collectionID, nil); !errors.Is(err, sql.ErrNoRows) {
			t.Fatalf("expected sql.ErrNoRows for nil anon user, got %v", err)
		}
		otherGuest := "other-guest"
		if _, err := repository.GetCollectionObjectUploadBucket(t.Context(), "1/pending-object", ownerID, collectionID, &otherGuest); !errors.Is(err, sql.ErrNoRows) {
			t.Fatalf("expected sql.ErrNoRows for other guest, got %v", err)
		}
		guest := "guest-1"
		bucket, err := repository.GetCollectionObjectUploadBucket(t.Context(), "1/pending-object", ownerID, collectionID, &guest)
		if err != nil {
			t.Fatalf("expected nil error for owning guest, got %v", err)
		}
		if bucket != "b2-eu-cen" {
			t.Fatalf("expected b2-eu-cen, got %q", bucket)
		}

		if _, err := db.Exec(`UPDATE collection_files SET action = $1 WHERE collection_id = $2 AND file_id = $3`,
			ente.ActionRemove, collectionID, fileID); err != nil {
			t.Fatalf("failed to set action REMOVE: %v", err)
		}
		if _, err := repository.GetCollectionObjectUploadBucket(t.Context(), "1/pending-object", ownerID, collectionID, &guest); !errors.Is(err, sql.ErrNoRows) {
			t.Fatalf("expected sql.ErrNoRows for pending REMOVE object, got %v", err)
		}

		if _, err := db.Exec(`UPDATE collection_files SET action = NULL, anon_user_id = NULL WHERE collection_id = $1 AND file_id = $2`,
			collectionID, fileID); err != nil {
			t.Fatalf("failed to clear anon_user_id: %v", err)
		}
		if _, err := repository.GetCollectionObjectUploadBucket(t.Context(), "1/pending-object", ownerID, collectionID, nil); !errors.Is(err, sql.ErrNoRows) {
			t.Fatalf("expected sql.ErrNoRows for pending object with NULL anon_user_id, got %v", err)
		}
	})

	t.Run("approved object", func(t *testing.T) {
		repository, db := setupAccessibleObjectTest(t)
		ownerID := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 1, Email: "collection-bucket-approved@ente.com", CreationTime: 1})
		collectionID := insertObjectTestCollection(t, db, ownerID)
		fileID := insertObjectTestFile(t, db, ownerID)
		linkObjectTestFileToCollection(t, db, collectionID, fileID, ownerID)
		insertObjectTestKey(t, db, fileID, ente.FILE, "1/approved-object", 100, []string{"b2-eu-cen"})
		if _, err := db.Exec(`UPDATE collection_files SET moderation_status = $1, anon_user_id = $2 WHERE collection_id = $3 AND file_id = $4`,
			ente.ModerationApproved, "guest-1", collectionID, fileID); err != nil {
			t.Fatalf("failed to mark object approved: %v", err)
		}

		bucket, err := repository.GetCollectionObjectUploadBucket(t.Context(), "1/approved-object", ownerID, collectionID, nil)
		if err != nil {
			t.Fatalf("expected nil error for nil anon user on approved object, got %v", err)
		}
		if bucket != "b2-eu-cen" {
			t.Fatalf("expected b2-eu-cen, got %q", bucket)
		}

		otherGuest := "other-guest"
		bucket, err = repository.GetCollectionObjectUploadBucket(t.Context(), "1/approved-object", ownerID, collectionID, &otherGuest)
		if err != nil {
			t.Fatalf("expected nil error for other guest on approved object, got %v", err)
		}
		if bucket != "b2-eu-cen" {
			t.Fatalf("expected b2-eu-cen, got %q", bucket)
		}
	})

	t.Run("rejected and removed pending objects", func(t *testing.T) {
		for _, status := range []string{ente.ModerationRejected, ente.ModerationRemoved} {
			t.Run(status, func(t *testing.T) {
				repository, db := setupAccessibleObjectTest(t)
				ownerID := testutil.InsertUser(t, db, testutil.UserFixture{UserID: 1, Email: "collection-bucket-moderated-del@ente.com", CreationTime: 1})
				collectionID := insertObjectTestCollection(t, db, ownerID)
				fileID := insertObjectTestFile(t, db, ownerID)
				linkObjectTestFileToCollection(t, db, collectionID, fileID, ownerID)
				insertObjectTestKey(t, db, fileID, ente.FILE, "1/moderated-deleted-object", 100, []string{"b2-eu-cen"})
				if _, err := db.Exec(`UPDATE collection_files SET is_deleted = TRUE, moderation_status = $1, anon_user_id = $2 WHERE collection_id = $3 AND file_id = $4`,
					status, "guest-1", collectionID, fileID); err != nil {
					t.Fatalf("failed to mark object deleted: %v", err)
				}

				guest := "guest-1"
				if _, err := repository.GetCollectionObjectUploadBucket(t.Context(), "1/moderated-deleted-object", ownerID, collectionID, &guest); !errors.Is(err, sql.ErrNoRows) {
					t.Fatalf("expected sql.ErrNoRows for %s object, got %v", status, err)
				}
			})
		}
	})
}
