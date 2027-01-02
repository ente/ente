CREATE UNIQUE INDEX CONCURRENTLY IF NOT EXISTS idx_files_owner_app_idempotency_key
    ON files (owner_id, app, idempotency_key) NULLS NOT DISTINCT
    WHERE idempotency_key IS NOT NULL;
