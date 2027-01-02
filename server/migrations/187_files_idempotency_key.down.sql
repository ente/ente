DO $$
BEGIN
    IF EXISTS (
        SELECT 1
        FROM pg_catalog.pg_attribute a
        WHERE a.attrelid = 'files'::regclass
          AND a.attname = 'idempotency_key'
          AND NOT a.attisdropped
    ) THEN
        SET LOCAL lock_timeout = '2s';
        ALTER TABLE files DROP COLUMN idempotency_key;
    END IF;
END
$$;
