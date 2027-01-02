DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_attribute a
        WHERE a.attrelid = 'files'::regclass
          AND a.attname = 'idempotency_key'
          AND NOT a.attisdropped
    ) THEN
        SET LOCAL lock_timeout = '2s';
        ALTER TABLE files ADD COLUMN idempotency_key TEXT;
    END IF;
END
$$;
