BEGIN;

SET LOCAL lock_timeout = '2s';

CREATE TABLE IF NOT EXISTS file_blobs (
    file_id        BIGINT PRIMARY KEY,
    encrypted_data BYTEA  NOT NULL,
    header         BYTEA  NOT NULL,
    version        BIGINT NOT NULL DEFAULT 1 CHECK (version >= 1),
    size           BIGINT NOT NULL CHECK (size >= 0),
    updated_at     BIGINT NOT NULL DEFAULT now_utc_micro_seconds(),
    CONSTRAINT fk_file_blobs_file_id
        FOREIGN KEY (file_id) REFERENCES files (file_id) ON DELETE CASCADE
);

ALTER TABLE file_blobs
    ALTER COLUMN encrypted_data SET STORAGE EXTERNAL;

CREATE OR REPLACE TRIGGER update_file_blobs_updated_at
    BEFORE UPDATE ON file_blobs
    FOR EACH ROW
EXECUTE PROCEDURE trigger_updated_at_microseconds_column();

CREATE TABLE IF NOT EXISTS app_usage (
    user_id      BIGINT NOT NULL,
    app          app    NOT NULL,
    object_count BIGINT NOT NULL DEFAULT 0 CHECK (object_count >= 0),
    blob_count   BIGINT NOT NULL DEFAULT 0 CHECK (blob_count >= 0),
    object_bytes BIGINT NOT NULL DEFAULT 0 CHECK (object_bytes >= 0),
    blob_bytes   BIGINT NOT NULL DEFAULT 0 CHECK (blob_bytes >= 0),
    updated_at   BIGINT NOT NULL DEFAULT now_utc_micro_seconds(),
    PRIMARY KEY (user_id, app),
    CONSTRAINT fk_app_usage_user_id
        FOREIGN KEY (user_id) REFERENCES users (user_id) ON DELETE CASCADE
);

CREATE OR REPLACE TRIGGER update_app_usage_updated_at
    BEFORE UPDATE ON app_usage
    FOR EACH ROW
EXECUTE PROCEDURE trigger_updated_at_microseconds_column();

CREATE TABLE IF NOT EXISTS apps (
    app_id           app    PRIMARY KEY,
    package_prefixes TEXT[] NOT NULL CHECK (cardinality(package_prefixes) > 0),
    config           JSONB  NOT NULL DEFAULT '{}'::jsonb CHECK (jsonb_typeof(config) = 'object'),
    created_at       BIGINT NOT NULL DEFAULT now_utc_micro_seconds(),
    updated_at       BIGINT NOT NULL DEFAULT now_utc_micro_seconds()
);

CREATE OR REPLACE TRIGGER update_apps_updated_at
    BEFORE UPDATE ON apps
    FOR EACH ROW
EXECUTE PROCEDURE trigger_updated_at_microseconds_column();

COMMIT;
