use rusqlite::{Connection, OptionalExtension};
use uuid::Uuid;

use crate::{Error, LocalStoreIdentity, Result};

pub const SCHEMA_VERSION: i64 = 1;

/// Included in `ddl_hash()` so enum/value-encoding revisions trigger an
/// automatic `-unstable` index rebuild alongside DDL text changes.
const VALUE_ENCODING_FINGERPRINT: &str = "source_kind=photokit|media_store;media_type=0..3;playback=0..6;avail=0..5;cap=os_capture|exif_dto|none;disp=capture|modified|added|first_seen";

const DDL: &str = r#"
CREATE TABLE IF NOT EXISTS local_library_meta (
    singleton       INTEGER PRIMARY KEY CHECK (singleton = 1),
    store_id        TEXT NOT NULL,
    schema_version  INTEGER NOT NULL,
    ddl_hash        TEXT NOT NULL,
    next_change_seq INTEGER NOT NULL DEFAULT 1,
    scan_seq        INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE IF NOT EXISTS local_library_state (
    scope_key              TEXT PRIMARY KEY,
    source_kind            TEXT NOT NULL CHECK (source_kind IN ('photokit', 'media_store')),
    library_epoch          INTEGER NOT NULL DEFAULT 1,
    visibility_epoch       INTEGER NOT NULL DEFAULT 1,
    media_store_version    TEXT,
    checkpoint_blob        BLOB,
    active_scan_id         TEXT,
    scan_seq               INTEGER NOT NULL DEFAULT 0,
    active_scan_kind       TEXT,
    last_full_reconcile_at INTEGER,
    updated_at             INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE IF NOT EXISTS local_sources (
    source_id                 INTEGER PRIMARY KEY AUTOINCREMENT,
    change_seq                INTEGER NOT NULL,
    scope_key                 TEXT NOT NULL,
    library_epoch             INTEGER NOT NULL,
    source_kind               TEXT NOT NULL CHECK (source_kind IN ('photokit', 'media_store')),
    photokit_local_id         TEXT,
    volume_name               TEXT,
    media_store_id            INTEGER,
    generation_added          INTEGER,
    last_seen_scan_seq        INTEGER NOT NULL,
    verified_visibility_epoch INTEGER NOT NULL DEFAULT 0,
    media_type                INTEGER NOT NULL,
    subtypes_mask             INTEGER NOT NULL DEFAULT 0,
    playback_style            INTEGER NOT NULL DEFAULT 0,
    source_type               INTEGER NOT NULL DEFAULT 0,
    is_icloud_shared          INTEGER NOT NULL DEFAULT 0,
    is_hidden                 INTEGER NOT NULL DEFAULT 0,
    is_favorite               INTEGER NOT NULL DEFAULT 0,
    is_drm                    INTEGER NOT NULL DEFAULT 0,
    capture_time_us           INTEGER,
    capture_time_source       TEXT NOT NULL DEFAULT 'none',
    display_time_us           INTEGER NOT NULL,
    first_seen_us             INTEGER NOT NULL,
    display_time_source       TEXT NOT NULL DEFAULT 'first_seen',
    modified_at_us            INTEGER,
    added_at_us               INTEGER,
    pixel_w                   INTEGER,
    pixel_h                   INTEGER,
    orientation               INTEGER,
    duration_ms               INTEGER,
    capture_fps_milli         INTEGER,
    relative_path             TEXT,
    mime_type                 TEXT,
    document_id               TEXT,
    original_document_id      TEXT,
    instance_id               TEXT,
    revision_stamp            TEXT,
    generation_modified       INTEGER,
    burst_id                  TEXT,
    represents_burst          INTEGER NOT NULL DEFAULT 0,
    has_adjustments           INTEGER NOT NULL DEFAULT 0,
    display_name              TEXT,
    size_bytes                INTEGER,
    cloud_id                  TEXT,
    adjustment_hash           TEXT,
    content_hash              TEXT,
    image_hash                TEXT,
    video_hash                TEXT,
    hash_obs_gen              INTEGER,
    observation_gen           INTEGER NOT NULL DEFAULT 1,
    availability              INTEGER NOT NULL DEFAULT 0,
    pending_sweep_seq         INTEGER,
    CHECK (
        (source_kind = 'photokit'
            AND photokit_local_id IS NOT NULL
            AND volume_name IS NULL
            AND media_store_id IS NULL
            AND generation_added IS NULL)
        OR
        (source_kind = 'media_store'
            AND photokit_local_id IS NULL
            AND volume_name IS NOT NULL
            AND media_store_id IS NOT NULL
            AND generation_added IS NOT NULL)
    )
);

CREATE UNIQUE INDEX IF NOT EXISTS idx_ls_photokit
    ON local_sources(scope_key, library_epoch, photokit_local_id)
    WHERE photokit_local_id IS NOT NULL;

CREATE UNIQUE INDEX IF NOT EXISTS idx_ls_android
    ON local_sources(library_epoch, volume_name, media_store_id, generation_added)
    WHERE media_store_id IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_ls_android_id
    ON local_sources(scope_key, library_epoch, media_store_id)
    WHERE media_store_id IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_ls_pending_sweep
    ON local_sources(pending_sweep_seq) WHERE pending_sweep_seq IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_ls_change_seq
    ON local_sources(change_seq);

CREATE INDEX IF NOT EXISTS idx_ls_scope_scan
    ON local_sources(scope_key, library_epoch, last_seen_scan_seq);

CREATE INDEX IF NOT EXISTS idx_ls_timeline
    ON local_sources(display_time_us DESC, source_id DESC)
    WHERE availability = 0;

CREATE INDEX IF NOT EXISTS idx_ls_relative_path
    ON local_sources(scope_key, relative_path)
    WHERE relative_path IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_ls_cloud
    ON local_sources(cloud_id)
    WHERE cloud_id IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_ls_android_orig_doc
    ON local_sources(scope_key, original_document_id)
    WHERE original_document_id IS NOT NULL;

CREATE VIEW IF NOT EXISTS visible_scopes AS
    SELECT scope_key, library_epoch, visibility_epoch FROM local_library_state
    WHERE visibility_epoch = 1 OR checkpoint_blob IS NOT NULL;

CREATE VIEW IF NOT EXISTS visible_sources AS
    SELECT ls.* FROM local_sources ls JOIN visible_scopes st USING (scope_key, library_epoch)
    WHERE ls.availability = 0 AND ls.verified_visibility_epoch = st.visibility_epoch;

CREATE TABLE IF NOT EXISTS device_albums (
    album_key                 TEXT PRIMARY KEY,
    scope_key                 TEXT NOT NULL,
    source_kind               TEXT NOT NULL CHECK (source_kind IN ('photokit', 'media_store')),
    title                     TEXT NOT NULL,
    album_kind                TEXT NOT NULL,
    relative_path             TEXT,
    bucket_id                 TEXT,
    is_cloud_shared           INTEGER NOT NULL DEFAULT 0,
    last_seen_scan_seq        INTEGER NOT NULL,
    verified_visibility_epoch INTEGER NOT NULL DEFAULT 0,
    change_seq                INTEGER NOT NULL,
    is_deleted                INTEGER NOT NULL DEFAULT 0
);

CREATE INDEX IF NOT EXISTS idx_da_scope
    ON device_albums(scope_key, is_deleted);

CREATE INDEX IF NOT EXISTS idx_da_change_seq
    ON device_albums(change_seq);

CREATE TABLE IF NOT EXISTS device_album_memberships (
    album_key        TEXT NOT NULL REFERENCES device_albums(album_key) ON DELETE CASCADE,
    source_id        INTEGER NOT NULL REFERENCES local_sources(source_id) ON DELETE RESTRICT,
    last_seen_scan_seq INTEGER NOT NULL,
    PRIMARY KEY (album_key, source_id)
) WITHOUT ROWID;

CREATE INDEX IF NOT EXISTS idx_dam_source
    ON device_album_memberships(source_id);
"#;

pub fn configure_connection(conn: &Connection) -> Result<()> {
    // Set busy_timeout first so journal_mode = WAL waits instead of failing immediately
    // when another connection is opening or checkpointing the database.
    conn.execute_batch(
        "PRAGMA busy_timeout = 5000;\n\
         PRAGMA foreign_keys = ON;\n\
         PRAGMA journal_mode = WAL;\n\
         PRAGMA synchronous = FULL;\n\
         PRAGMA temp_store = MEMORY;\n\
         PRAGMA secure_delete = ON;",
    )?;
    Ok(())
}

fn ddl_hash() -> String {
    let mut hash: u64 = 0xcbf2_9ce4_8422_2325;
    for &byte in DDL
        .as_bytes()
        .iter()
        .chain(VALUE_ENCODING_FINGERPRINT.as_bytes())
    {
        hash ^= u64::from(byte);
        hash = hash.wrapping_mul(0x0000_0100_0000_01b3);
    }
    format!("{hash:016x}")
}

pub fn init_or_validate(conn: &mut Connection) -> Result<LocalStoreIdentity> {
    configure_connection(conn)?;
    let expected_hash = ddl_hash();

    let has_meta: bool = conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'local_library_meta')",
        [],
        |row| row.get(0),
    )?;

    if has_meta {
        let has_ddl_hash: bool = conn.query_row(
            "SELECT EXISTS(SELECT 1 FROM pragma_table_info('local_library_meta') WHERE name = 'ddl_hash')",
            [],
            |row| row.get(0),
        )?;
        if !has_ddl_hash {
            return Err(Error::SchemaResetRequired {
                reason: "missing ddl_hash column".to_owned(),
            });
        }
        let existing: Option<(String, i64, String)> = conn
            .query_row(
                "SELECT store_id, schema_version, ddl_hash FROM local_library_meta WHERE singleton = 1",
                [],
                |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
            )
            .optional()?;
        if let Some((store_id, found_version, found_hash)) = existing {
            if found_version != SCHEMA_VERSION || found_hash != expected_hash {
                return Err(Error::SchemaResetRequired {
                    reason: format!(
                        "found version {found_version} ({found_hash}), expected {SCHEMA_VERSION} ({expected_hash})"
                    ),
                });
            }
            return Ok(LocalStoreIdentity {
                store_id,
                schema_version: found_version,
            });
        }
    }

    let tx = conn.transaction()?;
    tx.execute_batch(DDL)?;
    let store_id = Uuid::new_v4().to_string();
    tx.execute(
        "INSERT INTO local_library_meta (singleton, store_id, schema_version, ddl_hash, next_change_seq) \
         VALUES (1, ?1, ?2, ?3, 1)",
        (&store_id, SCHEMA_VERSION, &expected_hash),
    )?;
    tx.commit()?;

    Ok(LocalStoreIdentity {
        store_id,
        schema_version: SCHEMA_VERSION,
    })
}
