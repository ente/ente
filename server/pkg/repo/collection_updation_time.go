package repo

import (
	"context"
	"database/sql"
	"errors"
	"slices"

	"github.com/ente/museum/ente"
	"github.com/ente/stacktrace"
	"github.com/lib/pq"
)

type collectionFileKey struct {
	collectionID int64
	fileID       int64
}

func advanceCreatedFileCollectionUpdationTime(
	ctx context.Context,
	tx *sql.Tx,
	collectionID int64,
	fileID int64,
	candidateTime int64,
) (int64, error) {
	var committedTime int64
	err := tx.QueryRowContext(ctx, `UPDATE collections
		SET updation_time = GREATEST(updation_time + 1, $1)
		WHERE collection_id = $2 AND is_deleted = FALSE
		RETURNING updation_time`, candidateTime, collectionID).Scan(&committedTime)
	if errors.Is(err, sql.ErrNoRows) {
		return 0, ente.ErrCollectionDeleted
	}
	if err != nil {
		return 0, stacktrace.Propagate(err, "")
	}
	if committedTime != candidateTime {
		if _, err := tx.ExecContext(ctx, `WITH _ AS (
				UPDATE files SET updation_time = $1 WHERE file_id = $2
			)
			UPDATE collection_files SET updation_time = $1
			WHERE collection_id = $3 AND file_id = $2`,
			committedTime, fileID, collectionID); err != nil {
			return 0, stacktrace.Propagate(err, "")
		}
	}
	return committedTime, nil
}

func advanceCollectionsUpdationTime(
	ctx context.Context,
	tx *sql.Tx,
	collectionIDs []int64,
	updatedFiles []collectionFileKey,
	candidateTime int64,
	reconcileFiles bool,
) (int64, error) {
	if len(collectionIDs) == 0 {
		return candidateTime, nil
	}
	uniqueIDs := slices.Clone(collectionIDs)
	slices.Sort(uniqueIDs)
	uniqueIDs = slices.Compact(uniqueIDs)
	// Lock collections in ascending ID order so concurrent writers cannot deadlock
	// or backdate collections.updation_time. FOR NO KEY UPDATE avoids conflicting
	// with foreign-key KEY SHARE locks held by concurrent collection_files inserts.
	// Advance each collection independently so an ahead-of-clock timestamp on one
	// collection cannot propagate into another user's account-wide sync cursor.
	rows, err := tx.QueryContext(ctx, `WITH locked AS (
			SELECT collection_id
			FROM collections
			WHERE collection_id = ANY($1)
			ORDER BY collection_id
			FOR NO KEY UPDATE
		)
		UPDATE collections c
		SET updation_time = GREATEST(c.updation_time + 1, $2)
		FROM locked
		WHERE c.collection_id = locked.collection_id
		RETURNING c.collection_id, c.updation_time`, pq.Array(uniqueIDs), candidateTime)
	if err != nil {
		return 0, stacktrace.Propagate(err, "failed to advance collections updation_time")
	}
	defer rows.Close()
	maxCommitted := candidateTime
	bumpedTimes := make(map[int64]int64)
	for rows.Next() {
		var cID, committedTime int64
		if err := rows.Scan(&cID, &committedTime); err != nil {
			return 0, stacktrace.Propagate(err, "failed to scan collection updation_time")
		}
		if committedTime > maxCommitted {
			maxCommitted = committedTime
		}
		if committedTime != candidateTime {
			bumpedTimes[cID] = committedTime
		}
	}
	if err := rows.Err(); err != nil {
		return 0, stacktrace.Propagate(err, "failed to iterate collection updation_time rows")
	}
	if err := rows.Close(); err != nil {
		return 0, stacktrace.Propagate(err, "failed to close collection updation_time rows")
	}
	if len(updatedFiles) > 0 && len(bumpedTimes) > 0 {
		seen := make(map[collectionFileKey]struct{}, len(updatedFiles))
		var pairCIDs, pairFIDs, pairTimes []int64
		var bumpedFileTimes map[int64]int64
		if reconcileFiles {
			bumpedFileTimes = make(map[int64]int64)
		}
		for _, pair := range updatedFiles {
			committedTime, ok := bumpedTimes[pair.collectionID]
			if !ok {
				continue
			}
			if _, dup := seen[pair]; dup {
				continue
			}
			seen[pair] = struct{}{}
			pairCIDs = append(pairCIDs, pair.collectionID)
			pairFIDs = append(pairFIDs, pair.fileID)
			pairTimes = append(pairTimes, committedTime)
			if reconcileFiles && committedTime > bumpedFileTimes[pair.fileID] {
				bumpedFileTimes[pair.fileID] = committedTime
			}
		}
		if len(pairCIDs) > 0 {
			if reconcileFiles && len(bumpedFileTimes) > 0 {
				fileIDs := make([]int64, 0, len(bumpedFileTimes))
				for fID := range bumpedFileTimes {
					fileIDs = append(fileIDs, fID)
				}
				slices.Sort(fileIDs)
				fileTimes := make([]int64, len(fileIDs))
				for i, fID := range fileIDs {
					fileTimes[i] = bumpedFileTimes[fID]
				}
				if _, err := tx.ExecContext(ctx, `WITH _ AS (
						UPDATE files f
						SET updation_time = input.updation_time
						FROM unnest($4::bigint[], $5::bigint[]) AS input(file_id, updation_time)
						WHERE f.file_id = input.file_id
					)
					UPDATE collection_files cf
					SET updation_time = input.updation_time
					FROM unnest($1::bigint[], $2::bigint[], $3::bigint[]) AS input(collection_id, file_id, updation_time)
					WHERE cf.collection_id = input.collection_id AND cf.file_id = input.file_id`,
					pq.Array(pairCIDs), pq.Array(pairFIDs), pq.Array(pairTimes),
					pq.Array(fileIDs), pq.Array(fileTimes)); err != nil {
					return 0, stacktrace.Propagate(err, "failed to reconcile files and collection_files updation_time")
				}
			} else if _, err := tx.ExecContext(ctx, `UPDATE collection_files cf
				SET updation_time = input.updation_time
				FROM unnest($1::bigint[], $2::bigint[], $3::bigint[]) AS input(collection_id, file_id, updation_time)
				WHERE cf.collection_id = input.collection_id AND cf.file_id = input.file_id`,
				pq.Array(pairCIDs), pq.Array(pairFIDs), pq.Array(pairTimes)); err != nil {
				return 0, stacktrace.Propagate(err, "failed to reconcile collection_files updation_time")
			}
		}
	}
	return maxCommitted, nil
}

func advanceUpdatedCollectionFiles(
	ctx context.Context,
	tx *sql.Tx,
	updatedFiles []collectionFileKey,
	candidateTime int64,
	reconcileFiles bool,
) (int64, error) {
	if len(updatedFiles) == 0 {
		return candidateTime, nil
	}
	collectionIDs := make([]int64, len(updatedFiles))
	for i, pair := range updatedFiles {
		collectionIDs[i] = pair.collectionID
	}
	return advanceCollectionsUpdationTime(ctx, tx, collectionIDs, updatedFiles, candidateTime, reconcileFiles)
}

func queryInt64s(ctx context.Context, tx *sql.Tx, query string, args ...any) ([]int64, error) {
	rows, err := tx.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, err
	}
	return convertRowsToFileId(rows)
}

func queryCollectionFileKeys(ctx context.Context, tx *sql.Tx, query string, args ...any) ([]collectionFileKey, error) {
	rows, err := tx.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	keys := make([]collectionFileKey, 0)
	for rows.Next() {
		var k collectionFileKey
		if err := rows.Scan(&k.collectionID, &k.fileID); err != nil {
			return nil, err
		}
		keys = append(keys, k)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	if err := rows.Close(); err != nil {
		return nil, err
	}
	return keys, nil
}

func collectionFileKeys(collectionID int64, fileIDs []int64) []collectionFileKey {
	keys := make([]collectionFileKey, 0, len(fileIDs))
	for _, fID := range fileIDs {
		keys = append(keys, collectionFileKey{collectionID: collectionID, fileID: fID})
	}
	return keys
}
