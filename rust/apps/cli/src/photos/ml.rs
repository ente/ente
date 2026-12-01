use std::{
    collections::{HashMap, HashSet},
    fs, io,
    path::{Path, PathBuf},
};

use anyhow::{Context, Result, ensure};
use ente_core::{
    Session,
    crypto::{Key, kdf},
};
use ente_photos::{
    db::{self as photos_db, Connection},
    discover::{self, DiscoverQuery},
    ml_data::{self, FETCH_LIMIT},
    ml_store::MlStore,
};
use rusqlite::{ErrorCode, ffi};

use crate::{
    args::Options,
    core_db::{self, Db, OptionalExtension, SqliteResult},
    db, home,
    vault::DbKey,
};

use super::replica::Replica;

const DIRECTORY: &str = "ml";
const STORE: &str = "ml.db";
const BOOKKEEPING: &str = "sync.db";
const DAMAGED: &str = "damaged";
const BOOKKEEPING_SCHEMA: &str = "
    CREATE TABLE sync (id INTEGER PRIMARY KEY CHECK(id=1), cursor INTEGER NOT NULL);
    CREATE TABLE pending (id INTEGER PRIMARY KEY);
";
const INDEX_KEY_ID: u64 = 1;
const INDEX_KEY_CONTEXT: &[u8; kdf::CONTEXT_BYTES] = b"mlvecdb1";
const NOT_SYNCED: &str = "no local Discover data; run the command online first";
const CANNOT_OPEN: &str =
    "cannot open the local Discover data; run the command online to download it again";
const DAMAGED_DATA: &str =
    "the local Discover data is damaged; run the command online to download it again";

pub struct Cache {
    store: MlStore,
    bookkeeping: Db,
    directory: PathBuf,
}

pub async fn sync(
    account_dir: &Path,
    key: &DbKey,
    session: &Session,
    options: &Options,
) -> Result<Cache> {
    let directory = account_dir.join(DIRECTORY);
    if options.offline {
        ensure!(directory.join(STORE).exists(), NOT_SYNCED);
        let cache = Cache::open(&directory, key).context(CANNOT_OPEN)?;
        ensure!(cache.cursor()?.is_some(), NOT_SYNCED);
        return Ok(cache);
    }
    let mut cache = match Cache::open(&directory, key) {
        Ok(cache) => cache,
        Err(error) => {
            eprintln!("cannot open the local Discover data ({error:#}); downloading it again");
            remove(account_dir)?;
            Cache::open(&directory, key)?
        }
    };
    cache.pull(session).await?;
    Ok(cache)
}

pub fn remove(account_dir: &Path) -> Result<()> {
    let directory = account_dir.join(DIRECTORY);
    match fs::remove_dir_all(&directory) {
        Ok(()) => Ok(()),
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(()),
        Err(error) => Err(error).with_context(|| format!("cannot remove {}", directory.display())),
    }
}

impl Cache {
    fn open(directory: &Path, key: &DbKey) -> Result<Self> {
        ensure!(
            !directory.join(DAMAGED).exists(),
            "the local Discover data is damaged"
        );
        let store_path = directory.join(STORE);
        let bookkeeping_path = directory.join(BOOKKEEPING);
        ensure!(
            store_path.exists() == bookkeeping_path.exists(),
            "the local Discover data is incomplete"
        );
        home::create(directory)
            .with_context(|| format!("cannot create {}", directory.display()))?;
        let mut bookkeeping = Db::new(db::connect(&bookkeeping_path, key, true)?);
        bookkeeping.migrate(&[BOOKKEEPING_SCHEMA])?;
        let unlock = db::sqlcipher_key(key);
        let index_key = Key::try_from_slice(&kdf::derive_subkey(
            &Key::from_bytes(key.0),
            Key::BYTES,
            INDEX_KEY_ID,
            INDEX_KEY_CONTEXT,
        )?)?;
        let store = MlStore::open_encrypted(
            store_path,
            move |connection| apply_key(connection, &unlock),
            index_key,
        )?;
        store.db().sync_every_commit()?;
        Ok(Self {
            store,
            bookkeeping,
            directory: directory.to_owned(),
        })
    }

    pub fn matches(&self, queries: &[DiscoverQuery]) -> Result<Vec<Vec<i64>>> {
        self.checked(discover::matches(&self.store, queries))
    }

    pub async fn download(
        &mut self,
        replica: &Replica<'_>,
        scope: &HashSet<i64>,
        session: &Session,
        options: &Options,
    ) -> Result<bool> {
        if !options.offline {
            let keys = replica.file_keys(&self.pending()?)?;
            self.fetch(&keys, scope, session).await?;
        }
        let missing = self
            .pending()?
            .iter()
            .filter(|file_id| scope.contains(file_id))
            .count();
        if missing > 0 {
            if options.offline {
                eprintln!(
                    "Discover data for some selected files has not been downloaded ({missing}); run the command online to download it"
                );
            } else {
                eprintln!(
                    "Discover data for some selected files could not be downloaded ({missing})"
                );
            }
        }
        Ok(missing > 0)
    }

    async fn pull(&mut self, session: &Session) -> Result<()> {
        let synced_before = self.cursor()?;
        let mut since = synced_before.unwrap_or(0);
        loop {
            let page = ml_data::diff(session, since).await?;
            let deleted: Vec<i64> = page
                .changes
                .iter()
                .filter(|change| change.deleted)
                .map(|change| change.file_id)
                .collect();
            if !deleted.is_empty() {
                let removed = self.store.delete_clip(&deleted);
                self.checked(removed)?;
                let removed = self.store.db().delete_face_index_for_files(&deleted);
                self.checked(removed)?;
            }
            let recorded = self.bookkeeping.write(|tx| {
                let mut queue = tx.prepare_cached("INSERT OR IGNORE INTO pending VALUES(?1)")?;
                let mut forget = tx.prepare_cached("DELETE FROM pending WHERE id=?1")?;
                for change in &page.changes {
                    if change.deleted {
                        forget.execute([change.file_id])?;
                    } else {
                        queue.execute([change.file_id])?;
                    }
                }
                if synced_before.is_some() || !page.has_more {
                    tx.execute(
                        "INSERT INTO sync VALUES(1,?1) ON CONFLICT(id) DO UPDATE SET cursor=excluded.cursor",
                        [page.cursor],
                    )?;
                }
                Ok(())
            });
            self.checked(recorded)?;
            if !page.has_more {
                return Ok(());
            }
            since = page.cursor;
        }
    }

    async fn fetch(
        &mut self,
        keys: &HashMap<i64, Key>,
        scope: &HashSet<i64>,
        session: &Session,
    ) -> Result<()> {
        let mut file_ids: Vec<i64> = keys.keys().copied().collect();
        file_ids.sort_unstable();
        if file_ids.len() > FETCH_LIMIT {
            eprintln!("Downloading Discover data for {} files.", file_ids.len());
        }
        let (selected, others): (Vec<i64>, Vec<i64>) = file_ids
            .into_iter()
            .partition(|file_id| scope.contains(file_id));
        for batch in selected
            .chunks(FETCH_LIMIT)
            .chain(others.chunks(FETCH_LIMIT))
        {
            let fetched = match ml_data::fetch(session, batch).await {
                Ok(fetched) => fetched,
                Err(error) => {
                    eprintln!("cannot download Discover data: {error:#}");
                    return Ok(());
                }
            };
            let answered: HashSet<i64> = fetched
                .found
                .iter()
                .map(|sealed| sealed.file_id)
                .chain(fetched.missing.iter().copied())
                .chain(fetched.failed.iter().copied())
                .collect();
            let mut done: Vec<i64> = batch
                .iter()
                .copied()
                .filter(|file_id| !answered.contains(file_id))
                .chain(fetched.missing.iter().copied())
                .collect();
            let mut opened = Vec::new();
            for sealed in &fetched.found {
                let Some(key) = keys.get(&sealed.file_id) else {
                    continue;
                };
                match sealed.open(key) {
                    Ok(data) => {
                        done.push(sealed.file_id);
                        opened.push(data);
                    }
                    Err(error) if scope.contains(&sealed.file_id) => {
                        eprintln!(
                            "file {}: cannot read Discover data: {error:#}",
                            sealed.file_id
                        );
                    }
                    Err(_) => {}
                }
            }
            for file_id in fetched.failed.iter().filter(|id| scope.contains(id)) {
                eprintln!("file {file_id}: the server could not return Discover data");
            }
            let stored = self.store.put_ml_data(&opened);
            self.checked(stored)?;
            let recorded = self.bookkeeping.write(|tx| {
                let mut delete = tx.prepare_cached("DELETE FROM pending WHERE id=?1")?;
                for file_id in &done {
                    delete.execute([file_id])?;
                }
                Ok(())
            });
            self.checked(recorded)?;
        }
        Ok(())
    }

    fn cursor(&self) -> Result<Option<i64>> {
        let cursor = self.bookkeeping.read(|db| {
            Ok(db
                .query_row("SELECT cursor FROM sync WHERE id=1", [], |r| r.get(0))
                .optional()?)
        });
        self.checked(cursor)
    }

    pub fn pending(&self) -> Result<HashSet<i64>> {
        let pending: core_db::Result<HashSet<i64>> = self.bookkeeping.read(|db| {
            let mut statement = db.prepare("SELECT id FROM pending")?;
            Ok(statement
                .query_map([], |row| row.get(0))?
                .collect::<SqliteResult<_>>()?)
        });
        self.checked(pending)
    }

    fn checked<T, E: Into<anyhow::Error>>(&self, result: std::result::Result<T, E>) -> Result<T> {
        result.map_err(|error| {
            let error = error.into();
            if !is_corrupt(&error) {
                return error;
            }
            if let Err(marking) = fs::write(self.directory.join(DAMAGED), []) {
                eprintln!("cannot mark the local Discover data as damaged: {marking}");
            }
            error.context(DAMAGED_DATA)
        })
    }
}

fn is_corrupt(error: &anyhow::Error) -> bool {
    error.chain().any(|cause| {
        cause.downcast_ref::<ffi::Error>().is_some_and(|error| {
            matches!(
                error.code,
                ErrorCode::DatabaseCorrupt | ErrorCode::NotADatabase
            )
        })
    })
}

fn apply_key(connection: &Connection, key: &str) -> photos_db::Result<()> {
    connection.query_row("PRAGMA cipher_version", [], |row| {
        Ok(row.get::<_, String>(0)?)
    })?;
    connection.pragma_update("key", key)?;
    connection.query_row("SELECT count(*) FROM sqlite_master", [], |row| {
        Ok(row.get::<_, i64>(0)?)
    })?;
    Ok(())
}
