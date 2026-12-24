package repo

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"sync/atomic"

	"github.com/ente/museum/ente"
	"github.com/ente/stacktrace"
)

type ObjectCopiesRepository struct {
	DB *sql.DB

	nextReplicationDestination atomic.Uint32
}

func (repo *ObjectCopiesRepository) GetAndLockUnreplicatedObject(ctx context.Context, includeScaleway bool) (*ente.ObjectCopies, error) {
	tx, err := repo.DB.BeginTx(ctx, nil)
	if err != nil {
		return nil, stacktrace.Propagate(err, "")
	}
	defer tx.Rollback()

	type destination struct {
		column    string
		predicate string
	}
	destinations := []destination{
		{column: "b2", predicate: "b2 IS NULL AND want_b2 = true"},
		{column: "wasabi", predicate: "wasabi IS NULL AND want_wasabi = true"},
	}
	if includeScaleway {
		destinations = append(destinations, destination{
			column:    "scw",
			predicate: "scw IS NULL AND want_scw = true",
		})
	}
	start := (repo.nextReplicationDestination.Add(1) - 1) % uint32(len(destinations))
	for i := range destinations {
		destination := destinations[(int(start)+i)%len(destinations)]
		row := tx.QueryRowContext(ctx, fmt.Sprintf(`
	SELECT object_key, want_b2, b2, want_wasabi, wasabi, want_scw, scw
	FROM object_copies
	WHERE %s
		AND last_attempt < (now_utc_micro_seconds() - (24::BIGINT * 60 * 60 * 1000 * 1000))
	ORDER BY %s DESC
	LIMIT 1
	FOR UPDATE SKIP LOCKED
	`, destination.predicate, destination.column))

		var r ente.ObjectCopies
		err = row.Scan(&r.ObjectKey, &r.WantB2, &r.B2, &r.WantWasabi, &r.Wasabi,
			&r.WantSCW, &r.SCW)

		if errors.Is(err, sql.ErrNoRows) {
			continue
		}
		if err != nil {
			return nil, stacktrace.Propagate(err, "")
		}

		err = repo.RegisterReplicationAttempt(tx, ctx, r.ObjectKey)
		if err != nil {
			return nil, stacktrace.Propagate(err, "failed to register replication attempt")
		}

		err = tx.Commit()
		if err != nil {
			return nil, stacktrace.Propagate(err, "")
		}
		return &r, nil
	}
	return nil, sql.ErrNoRows
}

func (repo *ObjectCopiesRepository) CreateNewB2Object(ctx context.Context, tx *sql.Tx, objectKey string, wantWasabi bool, wantScaleway bool) error {
	_, err := tx.ExecContext(ctx, `
	INSERT INTO object_copies (object_key, want_b2, b2, want_wasabi, want_scw)
	VALUES ($1, true, now_utc_micro_seconds(), $2, $3)
	`, objectKey, wantWasabi, wantScaleway)
	return stacktrace.Propagate(err, "")
}

func (repo *ObjectCopiesRepository) CreateNewWasabiObject(ctx context.Context, tx *sql.Tx, objectKey string, wantB2 bool, wantScaleway bool) error {
	_, err := tx.ExecContext(ctx, `
	INSERT INTO object_copies (object_key, want_wasabi, wasabi, want_b2, want_scw)
	VALUES ($1, true, now_utc_micro_seconds(), $2, $3)
	`, objectKey, wantB2, wantScaleway)
	return stacktrace.Propagate(err, "")
}

func (repo *ObjectCopiesRepository) RegisterReplicationAttempt(tx *sql.Tx, ctx context.Context, objectKey string) error {
	_, err := tx.ExecContext(ctx, `
	UPDATE object_copies
	SET last_attempt = now_utc_micro_seconds()
	WHERE object_key = $1
	`, objectKey)
	return stacktrace.Propagate(err, "")
}

func (repo *ObjectCopiesRepository) DelayNextAttemptByDays(ctx context.Context, objectKey string, days int) error {
	_, err := repo.DB.ExecContext(ctx, `
	UPDATE object_copies
	SET last_attempt = last_attempt + ($2 * 24::BIGINT * 60 * 60 * 1000 * 1000)
	WHERE object_key = $1
	`, objectKey, days)
	return stacktrace.Propagate(err, "")
}

func (repo *ObjectCopiesRepository) ResetReplication(objectKey string, sourceIsB2 bool, wantScaleway bool) error {
	_, err := repo.DB.Exec(`
	INSERT INTO object_copies (object_key, b2, wasabi, want_b2, want_wasabi, want_scw)
	VALUES ($1, CASE WHEN $2 THEN now_utc_micro_seconds() END,
		CASE WHEN NOT $2 THEN now_utc_micro_seconds() END, true, true, $3)
	ON CONFLICT (object_key) DO UPDATE SET
		b2 = EXCLUDED.b2,
		wasabi = EXCLUDED.wasabi,
		scw = NULL,
		want_b2 = true,
		want_wasabi = true,
		want_scw = EXCLUDED.want_scw,
		last_attempt = 0
	`, objectKey, sourceIsB2, wantScaleway)
	return stacktrace.Propagate(err, "")
}

func (repo *ObjectCopiesRepository) UnmarkFromReplication(objectKey string) error {
	_, err := repo.DB.Exec(`
	UPDATE object_copies
	SET want_b2 = false, want_wasabi = false, want_scw = false
	WHERE object_key = $1
	`, objectKey)
	return stacktrace.Propagate(err, "")
}

func (repo *ObjectCopiesRepository) MarkObjectReplicatedB2(objectKey string) error {
	return repo.markObjectReplicated(`
	UPDATE object_copies SET b2 = now_utc_micro_seconds()
	WHERE object_key = $1
	`, objectKey)
}

func (repo *ObjectCopiesRepository) MarkObjectReplicatedWasabi(objectKey string) error {
	return repo.markObjectReplicated(`
	UPDATE object_copies SET wasabi = now_utc_micro_seconds()
	WHERE object_key = $1
	`, objectKey)
}

func (repo *ObjectCopiesRepository) MarkObjectReplicatedScaleway(objectKey string) error {
	return repo.markObjectReplicated(`
	UPDATE object_copies SET scw = now_utc_micro_seconds()
	WHERE object_key = $1
	`, objectKey)
}

func (repo *ObjectCopiesRepository) markObjectReplicated(query string, objectKey string) error {
	tx, err := repo.DB.Begin()
	if err != nil {
		return stacktrace.Propagate(err, "")
	}
	defer tx.Rollback()

	result, err := tx.Exec(query, objectKey)
	if err != nil {
		return stacktrace.Propagate(err, "")
	}
	c, err := result.RowsAffected()
	if err != nil {
		return stacktrace.Propagate(err, "")
	}
	if c != 1 {
		return stacktrace.Propagate(fmt.Errorf("expected 1 row to be updated, but got %d", c), "")
	}
	_, err = tx.Exec(`DELETE FROM object_copies
	WHERE object_key = $1
		AND (want_b2 = false OR b2 IS NOT NULL)
		AND (want_wasabi = false OR wasabi IS NOT NULL)
		AND (want_scw = false OR scw IS NOT NULL)
	`, objectKey)
	if err != nil {
		return stacktrace.Propagate(err, "")
	}
	return stacktrace.Propagate(tx.Commit(), "")
}
