use std::fs;
use std::path::Path;

use ente_accounts::store::{LoginStore, OpenedSession};
use ente_collections::client::{CollectionPage, FilePage, TrashPage};
use rusqlite::{Connection, OptionalExtension, Transaction, TransactionBehavior, params};
use uuid::Uuid;

use crate::{Result, SyncError};

const PRAGMAS: &str = "
    PRAGMA foreign_keys = ON;
    PRAGMA journal_mode = WAL;
    PRAGMA synchronous = NORMAL;
    PRAGMA secure_delete = ON;
    PRAGMA temp_store = MEMORY;
";

const SCHEMA: &str = "
    CREATE TABLE IF NOT EXISTS sync_state (
        id INTEGER PRIMARY KEY CHECK (id = 1),
        collections_cursor INTEGER NOT NULL DEFAULT 0,
        trash_cursor INTEGER NOT NULL DEFAULT 0,
        generation INTEGER NOT NULL DEFAULT 0
    );
    CREATE TABLE IF NOT EXISTS collections (
        id INTEGER PRIMARY KEY,
        remote_json TEXT NOT NULL,
        files_cursor INTEGER NOT NULL DEFAULT 0,
        sync_pending INTEGER NOT NULL DEFAULT 1
    );
    CREATE INDEX IF NOT EXISTS collections_pending
        ON collections(id) WHERE sync_pending = 1;
    CREATE TABLE IF NOT EXISTS collection_files (
        collection_id INTEGER NOT NULL REFERENCES collections(id) ON DELETE CASCADE,
        file_id INTEGER NOT NULL,
        remote_json TEXT NOT NULL,
        PRIMARY KEY (collection_id, file_id)
    );
    CREATE TABLE IF NOT EXISTS trash_items (
        file_id INTEGER PRIMARY KEY,
        remote_json TEXT NOT NULL
    );
";

pub(super) struct Catalog {
    pub(super) login: OpenedSession,
    conn: Connection,
    generation: i64,
}

impl Catalog {
    pub(super) fn open(logins: &LoginStore, id: Uuid, root: &Path) -> Result<Self> {
        let login = logins.session(id)?;
        let (conn, generation) = login.while_active(|| -> Result<_> {
            let dir = root.join("sessions").join(id.to_string());
            fs::create_dir_all(&dir)?;
            let mut conn = Connection::open(dir.join("catalog.db"))?;
            conn.execute_batch(PRAGMAS)?;
            let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
            tx.execute_batch(SCHEMA)?;
            let generation = tx.query_row(
                "INSERT INTO sync_state (id, generation) VALUES (1, 1)
                 ON CONFLICT(id) DO UPDATE SET generation = generation + 1
                 RETURNING generation",
                [],
                |row| row.get(0),
            )?;
            tx.commit()?;
            Ok((conn, generation))
        })??;
        Ok(Self {
            login,
            conn,
            generation,
        })
    }

    pub(super) fn cursors(&self) -> Result<(i64, i64)> {
        Ok(self.conn.query_row(
            "SELECT collections_cursor, trash_cursor FROM sync_state",
            [],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )?)
    }

    pub(super) fn next_collection(&self) -> Result<Option<(i64, i64)>> {
        Ok(self
            .conn
            .query_row(
                "SELECT id, files_cursor FROM collections
                 WHERE sync_pending = 1 ORDER BY id LIMIT 1",
                [],
                |row| Ok((row.get(0)?, row.get(1)?)),
            )
            .optional()?)
    }

    pub(super) fn finish(self) -> Result<()> {
        self.login
            .while_active(|| check_generation(&self.conn, self.generation))?
    }

    fn write_page(&mut self, apply: impl FnOnce(&Transaction<'_>) -> Result<()>) -> Result<()> {
        self.login.while_active(|| {
            let tx = self
                .conn
                .transaction_with_behavior(TransactionBehavior::Immediate)?;
            check_generation(&tx, self.generation)?;
            apply(&tx)?;
            tx.commit()?;
            Ok(())
        })?
    }

    pub(super) fn apply_collections(&mut self, page: CollectionPage) -> Result<()> {
        let user_id = self.login.session.user_id;
        self.write_page(|tx| {
            let mut upsert = tx.prepare(
                "INSERT INTO collections (id, remote_json, sync_pending) VALUES (?, ?, ?)
                 ON CONFLICT(id) DO UPDATE SET remote_json = excluded.remote_json, sync_pending = excluded.sync_pending"
            )?;
            let mut delete = tx.prepare("DELETE FROM collections WHERE id = ?")?;
            for album in page.collections {
                if album.is_deleted() {
                    delete.execute([album.id])?;
                    if album.owner.id != user_id {
                        continue;
                    }
                }
                upsert.execute(params![album.id, serde_json::to_string(&album)?, !album.is_deleted()])?;
            }
            tx.execute(
                "UPDATE sync_state SET collections_cursor = ?",
                [page.cursor],
            )?;
            Ok(())
        })
    }

    pub(super) fn apply_files(&mut self, collection_id: i64, page: FilePage) -> Result<()> {
        self.write_page(|tx| {
            let mut upsert = tx.prepare(
                "INSERT INTO collection_files (collection_id, file_id, remote_json) VALUES (?, ?, ?)
                 ON CONFLICT(collection_id, file_id) DO UPDATE SET remote_json = excluded.remote_json"
            )?;
            let mut delete = tx.prepare(
                "DELETE FROM collection_files WHERE collection_id = ? AND file_id = ?"
            )?;
            for file in page.files {
                if file.is_deleted() {
                    delete.execute([collection_id, file.id])?;
                } else {
                    upsert.execute(params![collection_id, file.id, serde_json::to_string(&file)?])?;
                }
            }
            tx.execute(
                "UPDATE collections SET files_cursor = ?, sync_pending = ? WHERE id = ?",
                params![page.cursor, page.has_more, collection_id],
            )?;
            Ok(())
        })
    }

    pub(super) fn apply_trash(&mut self, page: TrashPage) -> Result<()> {
        self.write_page(|tx| {
            let mut upsert = tx.prepare(
                "INSERT INTO trash_items (file_id, remote_json) VALUES (?, ?)
                 ON CONFLICT(file_id) DO UPDATE SET remote_json = excluded.remote_json",
            )?;
            let mut delete = tx.prepare("DELETE FROM trash_items WHERE file_id = ?")?;
            for entry in page.entries {
                if entry.is_deleted || entry.is_restored {
                    delete.execute([entry.file.id])?;
                } else {
                    upsert.execute(params![entry.file.id, serde_json::to_string(&entry)?])?;
                }
            }
            tx.execute("UPDATE sync_state SET trash_cursor = ?", [page.cursor])?;
            Ok(())
        })
    }
}

fn check_generation(conn: &Connection, expected: i64) -> Result<()> {
    let current: i64 = conn.query_row("SELECT generation FROM sync_state", [], |row| row.get(0))?;
    if current != expected {
        return Err(SyncError::Superseded);
    }
    Ok(())
}
