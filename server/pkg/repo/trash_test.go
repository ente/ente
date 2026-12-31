package repo

import (
	"database/sql"
	"testing"
	"time"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/internal/testutil"
	"github.com/ente/museum/pkg/repo/public"
	"github.com/stretchr/testify/require"
)

func TestRestoreTrashedPendingUpload(t *testing.T) {
	trash, db := setupTrashTest(t)
	ctx := t.Context()
	owner := testutil.InsertUser(t, db, testutil.UserFixture{Email: "pending-trash@example.com", CreationTime: 1})
	testutil.InsertUsage(t, db, owner, 0)
	album := insertObjectTestCollection(t, db, owner)
	file := insertObjectTestFile(t, db, owner)
	linkObjectTestFileToCollection(t, db, album, file, owner)
	_, err := db.Exec(`UPDATE collection_files SET moderation_status = 'PENDING' WHERE file_id = $1`, file)
	require.NoError(t, err)

	err = trash.TrashFiles(ctx, owner, ente.TrashRequest{
		OwnerID: owner, TrashItems: []ente.TrashItemRequest{{CollectionID: album, FileID: file}},
	}, ente.ModerationRejected)
	require.NoError(t, err)
	collections := &CollectionRepository{DB: db, TrashRepo: trash}
	require.NoError(t, collections.RestoreFiles(ctx, owner, album, []ente.CollectionFileItem{collectionMembershipTestItem(file)}))
	state, err := collections.GetCollectionFileState(ctx, album, file)
	require.NoError(t, err)
	require.Equal(t, CollectionFileActive, state)
}

func TestTrashFilesUsesRequestItemsAsItsScope(t *testing.T) {
	repository, db := setupTrashTest(t)
	repository.FileLinkRepo.Cache = public.NewLinkCache(time.Minute, time.Minute)
	repository.FileLinkRepo.Cache.Set("requested-token", true, time.Now())
	repository.FileLinkRepo.Cache.Set("untouched-token", true, time.Now())
	ownerID := testutil.InsertUser(t, db, testutil.UserFixture{
		UserID:       1,
		Email:        "trash-owner@ente.com",
		CreationTime: 1,
	})
	testutil.InsertUsage(t, db, ownerID, 0)
	collectionID := insertObjectTestCollection(t, db, ownerID)
	requestedFileID := insertObjectTestFile(t, db, ownerID)
	untouchedFileID := insertObjectTestFile(t, db, ownerID)
	linkObjectTestFileToCollection(t, db, collectionID, requestedFileID, ownerID)
	linkObjectTestFileToCollection(t, db, collectionID, untouchedFileID, ownerID)
	insertTrashTestFileLink(t, db, "pft_requested", "requested-token", requestedFileID, ownerID)
	insertTrashTestFileLink(t, db, "pft_untouched", "untouched-token", untouchedFileID, ownerID)

	err := repository.TrashFiles(t.Context(), ownerID, ente.TrashRequest{
		OwnerID: ownerID,
		TrashItems: []ente.TrashItemRequest{{
			FileID:       requestedFileID,
			CollectionID: collectionID,
		}},
	}, ente.ModerationRejected)
	if err != nil {
		t.Fatalf("TrashFiles() error = %v", err)
	}

	var requestedDeleted, untouchedDeleted bool
	err = db.QueryRow(
		`SELECT requested.is_deleted, untouched.is_deleted
		 FROM collection_files AS requested
		 JOIN collection_files AS untouched ON untouched.collection_id = requested.collection_id
		 WHERE requested.collection_id = $1
		   AND requested.file_id = $2
		   AND untouched.file_id = $3`,
		collectionID,
		requestedFileID,
		untouchedFileID,
	).Scan(&requestedDeleted, &untouchedDeleted)
	if err != nil {
		t.Fatalf("failed to read collection file states: %v", err)
	}
	if !requestedDeleted || untouchedDeleted {
		t.Fatalf("unexpected collection file states: requested deleted=%t, untouched deleted=%t", requestedDeleted, untouchedDeleted)
	}

	var trashCount, trashedFileID int64
	if err := db.QueryRow(`SELECT COUNT(*), COALESCE(MAX(file_id), 0) FROM trash`).Scan(&trashCount, &trashedFileID); err != nil {
		t.Fatalf("failed to read trash state: %v", err)
	}
	if trashCount != 1 || trashedFileID != requestedFileID {
		t.Fatalf("unexpected trash state: count=%d file=%d, want count=1 file=%d", trashCount, trashedFileID, requestedFileID)
	}

	var requestedLinkDisabled, untouchedLinkDisabled bool
	err = db.QueryRow(
		`SELECT requested.is_disabled, untouched.is_disabled
		 FROM public_file_tokens AS requested
		 JOIN public_file_tokens AS untouched ON untouched.id = $2
		 WHERE requested.id = $1`,
		"pft_requested",
		"pft_untouched",
	).Scan(&requestedLinkDisabled, &untouchedLinkDisabled)
	if err != nil {
		t.Fatalf("failed to read public file link states: %v", err)
	}
	if !requestedLinkDisabled || untouchedLinkDisabled {
		t.Fatalf("unexpected public file link states: requested disabled=%t, untouched disabled=%t", requestedLinkDisabled, untouchedLinkDisabled)
	}
	if _, cached := repository.FileLinkRepo.Cache.Get("requested-token", "requested-token"); cached {
		t.Fatal("trashed file link cache entry was not invalidated")
	}
	if _, cached := repository.FileLinkRepo.Cache.Get("untouched-token", "untouched-token"); !cached {
		t.Fatal("untouched file link cache entry was invalidated")
	}
}

func TestTrashFilesRollsBackWhenFileLinkCleanupFails(t *testing.T) {
	repository, db := setupTrashTest(t)
	repository.FileLinkRepo.Cache = public.NewLinkCache(time.Minute, time.Minute)
	repository.FileLinkRepo.Cache.Set("failure-token", true, time.Now())
	ownerID := testutil.InsertUser(t, db, testutil.UserFixture{
		UserID:       1,
		Email:        "trash-owner@ente.com",
		CreationTime: 1,
	})
	testutil.InsertUsage(t, db, ownerID, 0)
	collectionID := insertObjectTestCollection(t, db, ownerID)
	fileID := insertObjectTestFile(t, db, ownerID)
	linkObjectTestFileToCollection(t, db, collectionID, fileID, ownerID)
	insertTrashTestFileLink(t, db, "pft_failure", "failure-token", fileID, ownerID)

	if _, err := db.Exec(`ALTER TABLE public_file_tokens
		ADD CONSTRAINT test_public_file_tokens_disable_failure CHECK (is_disabled = FALSE)`); err != nil {
		t.Fatalf("failed to install public file link failure constraint: %v", err)
	}
	t.Cleanup(func() {
		if _, err := db.Exec(`ALTER TABLE public_file_tokens
			DROP CONSTRAINT IF EXISTS test_public_file_tokens_disable_failure`); err != nil {
			t.Errorf("failed to remove public file link failure constraint: %v", err)
		}
	})

	err := repository.TrashFiles(t.Context(), ownerID, ente.TrashRequest{
		OwnerID: ownerID,
		TrashItems: []ente.TrashItemRequest{{
			FileID:       fileID,
			CollectionID: collectionID,
		}},
	}, ente.ModerationRejected)
	if err == nil {
		t.Fatal("TrashFiles() succeeded despite public file link cleanup failure")
	}

	var membershipDeleted bool
	if err := db.QueryRow(
		`SELECT is_deleted FROM collection_files WHERE collection_id = $1 AND file_id = $2`,
		collectionID,
		fileID,
	).Scan(&membershipDeleted); err != nil {
		t.Fatalf("failed to read collection file state: %v", err)
	}
	if membershipDeleted {
		t.Fatal("collection membership remained deleted after transaction rollback")
	}

	var trashCount int64
	if err := db.QueryRow(`SELECT COUNT(*) FROM trash WHERE file_id = $1`, fileID).Scan(&trashCount); err != nil {
		t.Fatalf("failed to read trash state: %v", err)
	}
	if trashCount != 0 {
		t.Fatalf("trash row remained after transaction rollback: count=%d", trashCount)
	}

	var linkDisabled bool
	if err := db.QueryRow(`SELECT is_disabled FROM public_file_tokens WHERE id = $1`, "pft_failure").Scan(&linkDisabled); err != nil {
		t.Fatalf("failed to read public file link state: %v", err)
	}
	if linkDisabled {
		t.Fatal("public file link changed despite transaction rollback")
	}
	if _, cached := repository.FileLinkRepo.Cache.Get("failure-token", "failure-token"); !cached {
		t.Fatal("rolled-back file link invalidated its cache entry")
	}
}

func TestStaleCleanupUpdatesOwnedFileCountsWithoutInvalidating(t *testing.T) {
	for _, tc := range []struct {
		name            string
		collectionOwner int64
		app             ente.App
		ready           bool
		wantPhotos      sql.NullInt64
		wantLocker      sql.NullInt64
		wantVersion     int64
	}{
		{"ready owned photos", 1, ente.Photos, true, sql.NullInt64{Int64: 0, Valid: true}, sql.NullInt64{Int64: 1, Valid: true}, 1},
		{"ready owned locker", 1, ente.Locker, true, sql.NullInt64{Int64: 1, Valid: true}, sql.NullInt64{Int64: 0, Valid: true}, 1},
		{"legacy owned", 1, ente.Photos, false, sql.NullInt64{}, sql.NullInt64{}, 1},
		{"shared only", 2, ente.Photos, true, sql.NullInt64{Int64: 1, Valid: true}, sql.NullInt64{Int64: 1, Valid: true}, 0},
	} {
		t.Run(tc.name, func(t *testing.T) {
			repository, db, userID := setupCollectionMembershipTest(t)
			if tc.collectionOwner != userID {
				testutil.InsertUser(t, db, testutil.UserFixture{UserID: tc.collectionOwner, Email: "collection-owner@ente.com", CreationTime: 1})
			}
			if tc.ready {
				setReadyFileCounts(t, db, userID, 1, 1)
			}
			if _, err := db.Exec(`UPDATE usage SET storage_consumed = 123 WHERE user_id = $1`, userID); err != nil {
				t.Fatal(err)
			}
			collectionID := insertObjectTestCollection(t, db, tc.collectionOwner)
			if tc.app != ente.Photos {
				if _, err := db.Exec(`UPDATE collections SET app = $2 WHERE collection_id = $1`, collectionID, tc.app); err != nil {
					t.Fatal(err)
				}
			}
			fileID := insertObjectTestFile(t, db, userID)
			if tc.app != ente.Photos {
				if _, err := db.Exec(`UPDATE files SET app = $2 WHERE file_id = $1`, fileID, tc.app); err != nil {
					t.Fatal(err)
				}
			}
			linkObjectTestFileToCollection(t, db, collectionID, fileID, userID)
			// Legacy owner columns can be NULL, and soft-deleted collections still count.
			if _, err := db.Exec(`UPDATE collection_files SET c_owner_id = NULL, f_owner_id = NULL;
				UPDATE collections SET is_deleted = TRUE`); err != nil {
				t.Fatal(err)
			}
			if _, err := db.Exec(`INSERT INTO trash(file_id, collection_id, user_id, delete_by, updated_at, is_deleted)
				VALUES ($1, $2, $3, 1, 1, TRUE)`, fileID, collectionID, userID); err != nil {
				t.Fatal(err)
			}

			for attempt := range 2 {
				if err := repository.TrashRepo.CleanUpDeletedFilesFromCollection(t.Context(), []int64{fileID}, userID); err != nil {
					t.Fatal(err)
				}
				photos, locker, version := readFileCountState(t, db, userID)
				if photos != tc.wantPhotos || locker != tc.wantLocker || version != tc.wantVersion {
					t.Fatalf("attempt %d: counts = (%v, %v, %d), want (%v, %v, %d)", attempt, photos, locker, version, tc.wantPhotos, tc.wantLocker, tc.wantVersion)
				}
			}
			var deleted bool
			var storage int64
			if err := db.QueryRow(`SELECT cf.is_deleted, u.storage_consumed
				FROM collection_files cf JOIN usage u ON u.user_id = $1
				WHERE cf.file_id = $2`, userID, fileID).Scan(&deleted, &storage); err != nil {
				t.Fatal(err)
			}
			if !deleted || storage != 123 {
				t.Fatalf("deleted = %t, storage = %d, want true, 123", deleted, storage)
			}
		})
	}
}

func TestStaleCleanupSerializesConcurrentCallsOnFile(t *testing.T) {
	repository, db, userID := setupCollectionMembershipTest(t)
	setReadyFileCounts(t, db, userID, 2, 1)
	collectionID := insertObjectTestCollection(t, db, userID)
	fileID := insertObjectTestFile(t, db, userID)
	linkObjectTestFileToCollection(t, db, collectionID, fileID, userID)
	if _, err := db.Exec(`INSERT INTO trash(file_id, collection_id, user_id, delete_by, updated_at, is_deleted)
		VALUES ($1, $2, $3, 1, 1, TRUE)`, fileID, collectionID, userID); err != nil {
		t.Fatal(err)
	}

	firstResult := make(chan error, 1)
	secondResult := make(chan error, 1)
	runFileLockRace(t, db, fileID, func() {
		go func() {
			firstResult <- repository.TrashRepo.CleanUpDeletedFilesFromCollection(t.Context(), []int64{fileID}, userID)
		}()
		go func() {
			secondResult <- repository.TrashRepo.CleanUpDeletedFilesFromCollection(t.Context(), []int64{fileID}, userID)
		}()
	})

	if err := <-firstResult; err != nil {
		t.Fatalf("first CleanUpDeletedFilesFromCollection() error = %v", err)
	}
	if err := <-secondResult; err != nil {
		t.Fatalf("second CleanUpDeletedFilesFromCollection() error = %v", err)
	}
	assertReadyFileCounts(t, db, userID, 1, 1, 1)

	var deleted bool
	if err := db.QueryRow(`SELECT is_deleted FROM collection_files WHERE collection_id = $1 AND file_id = $2`, collectionID, fileID).Scan(&deleted); err != nil {
		t.Fatal(err)
	}
	if !deleted {
		t.Fatal("collection membership was not marked deleted")
	}
}

func TestStaleDeletedFileCleanupRejectsLiveObject(t *testing.T) {
	repository, db, userID := setupCollectionMembershipTest(t)
	collectionID := insertObjectTestCollection(t, db, userID)
	fileID := insertObjectTestFile(t, db, userID)
	linkObjectTestFileToCollection(t, db, collectionID, fileID, userID)
	insertObjectTestKey(t, db, fileID, ente.FILE, "live-zero-byte-object", 0, []string{"b2-eu-cen"})
	if _, err := db.Exec(`INSERT INTO trash(file_id, collection_id, user_id, delete_by, updated_at, is_deleted)
		VALUES ($1, $2, $3, 1, 1, TRUE)`, fileID, collectionID, userID); err != nil {
		t.Fatal(err)
	}

	fileIDs, err := repository.TrashRepo.GetStaleDeletedFileIDs(t.Context(), userID)
	if err != nil {
		t.Fatal(err)
	}
	if len(fileIDs) != 1 || fileIDs[0] != fileID {
		t.Fatalf("GetStaleDeletedFileIDs() = %v, want [%d]", fileIDs, fileID)
	}
	if err := repository.TrashRepo.CleanUpDeletedFilesFromCollection(t.Context(), fileIDs, userID); err == nil {
		t.Fatal("CleanUpDeletedFilesFromCollection() succeeded with a live object")
	}
	var deleted bool
	if err := db.QueryRow(`SELECT is_deleted FROM collection_files WHERE file_id = $1`, fileID).Scan(&deleted); err != nil {
		t.Fatal(err)
	}
	if deleted {
		t.Fatal("collection membership was deleted")
	}
}

func setupTrashTest(t *testing.T) (*TrashRepository, *sql.DB) {
	t.Helper()

	_, db := setupAccessibleObjectTest(t)
	if _, err := db.Exec(`TRUNCATE TABLE public_file_tokens_access_history, public_file_tokens RESTART IDENTITY CASCADE`); err != nil {
		t.Fatalf("failed to reset public file link tables: %v", err)
	}
	t.Cleanup(func() {
		if _, err := db.Exec(`TRUNCATE TABLE public_file_tokens_access_history, public_file_tokens RESTART IDENTITY CASCADE`); err != nil {
			t.Errorf("failed to reset public file link tables: %v", err)
		}
	})

	return &TrashRepository{
		DB:           db,
		FileLinkRepo: public.NewFileLinkRepo(db),
	}, db
}

func insertTrashTestFileLink(t *testing.T, db *sql.DB, id string, token string, fileID int64, ownerID int64) {
	t.Helper()

	_, err := db.Exec(
		`INSERT INTO public_file_tokens(id, file_id, owner_id, app, access_token)
		 VALUES($1, $2, $3, $4, $5)`,
		id,
		fileID,
		ownerID,
		string(ente.Photos),
		token,
	)
	if err != nil {
		t.Fatalf("failed to insert public file link %q: %v", id, err)
	}
}

func TestGetFileIdsForDroppingMetadataExactLimit(t *testing.T) {
	trashRepo, db := setupTrashTest(t)
	userID := testutil.InsertUser(t, db, testutil.UserFixture{Email: "dropmeta@example.com", CreationTime: 1})
	collectionID := insertObjectTestCollection(t, db, userID)
	oldTime := time.Now().Add(-60 * 24 * time.Hour).UnixMicro()

	_, err := db.Exec(`
		WITH ins_files AS (
			INSERT INTO files (owner_id, file_decryption_header, thumbnail_decryption_header, metadata_decryption_header, encrypted_metadata, updation_time)
			SELECT $1, 'fh', 'th', 'mh', 'meta', $3 FROM generate_series(1, $4)
			RETURNING file_id
		), ins_cf AS (
			INSERT INTO collection_files (file_id, collection_id, encrypted_key, key_decryption_nonce, updation_time, c_owner_id, f_owner_id)
			SELECT file_id, $2, 'k', 'n', $3, $1, $1 FROM ins_files
			RETURNING file_id
		)
		INSERT INTO trash (file_id, user_id, collection_id, is_deleted, is_restored, created_at, updated_at, delete_by)
		SELECT file_id, $1, $2, true, false, $3, $3, $3 FROM ins_cf`,
		userID, collectionID, oldTime, TrashDiffLimit,
	)
	require.NoError(t, err)

	// Exact TrashDiffLimit rows all sharing oldTime: no +1 row exists, so none may be trimmed.
	got, err := trashRepo.GetFileIdsForDroppingMetadata(0)
	require.NoError(t, err)
	require.Len(t, got, TrashDiffLimit)

	// Add 1 earlier row so total becomes TrashDiffLimit+1: trailing oldTime tie group must be trimmed.
	earlierFileID := insertObjectTestFile(t, db, userID)
	earlierTime := oldTime - 1
	_, err = db.Exec(`INSERT INTO collection_files (file_id, collection_id, encrypted_key, key_decryption_nonce, updation_time, c_owner_id, f_owner_id) VALUES ($1, $2, 'k', 'n', $3, $4, $4)`, earlierFileID, collectionID, earlierTime, userID)
	require.NoError(t, err)
	_, err = db.Exec(`INSERT INTO trash (file_id, user_id, collection_id, is_deleted, is_restored, created_at, updated_at, delete_by) VALUES ($1, $2, $3, true, false, $4, $4, $4)`, earlierFileID, userID, collectionID, earlierTime)
	require.NoError(t, err)

	got, err = trashRepo.GetFileIdsForDroppingMetadata(0)
	require.NoError(t, err)
	require.Len(t, got, 1)
	require.Equal(t, earlierFileID, got[0].FileID)
}
