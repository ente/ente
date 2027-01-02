DO $$
BEGIN
    IF EXISTS (
        SELECT 1
        FROM pg_catalog.pg_constraint c
        WHERE c.conrelid = 'files'::regclass
          AND c.conname = 'files_app_supported'
    ) THEN
        SET LOCAL lock_timeout = '2s';
        ALTER TABLE files DROP CONSTRAINT files_app_supported;
    END IF;
END
$$;
