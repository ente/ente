DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_constraint c
        WHERE c.conrelid = 'files'::regclass
          AND c.conname = 'files_app_supported'
    ) THEN
        SET LOCAL lock_timeout = '2s';
        ALTER TABLE files
            ADD CONSTRAINT files_app_supported
                CHECK (app IN ('photos', 'locker'))
                NOT VALID;
    END IF;
END
$$;
