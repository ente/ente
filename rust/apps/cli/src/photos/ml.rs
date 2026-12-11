use std::{
    collections::{HashMap, HashSet},
    fs, io,
    num::NonZeroUsize,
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
    memories::{self, CityLookup, MemoriesRequest, Period, SmartMemories},
    ml_data::{self, FETCH_LIMIT, MlData, Outcome},
    ml_db::{CLIP_ML_VERSION, ClipEmbedding, FACE_ML_VERSION, FaceRow},
    ml_store::{self, Index, MlStore, VecDbError},
    people::PersonLinks,
    rewind::{self, RewindRequest, RewindState},
    similar_images::{self, Candidate, Group, People},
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
    CREATE TABLE pending (id INTEGER PRIMARY KEY, size INTEGER NOT NULL);
";
const INDEX_KEY_ID: u64 = 1;
const INDEX_KEY_CONTEXT: &[u8; kdf::CONTEXT_BYTES] = b"mlvecdb1";
const HELD_EMBEDDING_VALUES: usize = 1 << 20;
const VECTOR_REWRITE_BATCH: NonZeroUsize = const { NonZeroUsize::new(10_000).unwrap() };
const NOT_SYNCED: &str = "no local machine learning data; run the command online first";
const CANNOT_OPEN: &str =
    "cannot open the local machine learning data; run the command online to download it again";
const DAMAGED_DATA: &str =
    "the local machine learning data is damaged; run the command online to download it again";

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
        cache.convert_vectors()?;
        return Ok(cache);
    }
    let mut cache = match Cache::open(&directory, key) {
        Ok(cache) => cache,
        Err(error) => {
            eprintln!(
                "cannot open the local machine learning data ({error:#}); downloading it again"
            );
            remove(account_dir)?;
            Cache::open(&directory, key)?
        }
    };
    cache.convert_vectors()?;
    cache.pull(session).await?;
    Ok(cache)
}

pub fn exists(account_dir: &Path) -> bool {
    account_dir.join(DIRECTORY).join(STORE).exists()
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
            "the local machine learning data is damaged"
        );
        let store_path = directory.join(STORE);
        let bookkeeping_path = directory.join(BOOKKEEPING);
        ensure!(
            has_data(&store_path) == bookkeeping_path.exists(),
            "the local machine learning data is incomplete"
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
        self.fill_clip_index("searching the stored data instead")?;
        self.checked(discover::matches(&self.store, queries))
    }

    pub fn rewind(
        &self,
        request: &RewindRequest,
        links: &PersonLinks,
        cities: Option<&dyn CityLookup>,
    ) -> Result<RewindState> {
        self.checked(self.store.replace_person_links(links))?;
        self.fill_clip_index("near-duplicate photos may be picked")?;
        self.checked(rewind::compute_rewind(
            request,
            Some(&self.store),
            cities,
            None,
        ))
    }

    pub fn memories(
        &self,
        request: &MemoriesRequest,
        period: Period,
        links: &PersonLinks,
        cities: Option<&dyn CityLookup>,
    ) -> Result<Option<SmartMemories>> {
        self.checked(self.store.replace_person_links(links))?;
        if !self.fill_clip_index("memories of people and themes are left out")? {
            return Ok(None);
        }
        self.checked(memories::compute_smart_memories_from_store(
            request,
            &[period],
            Some(&self.store),
            cities,
        ))
        .map(Some)
    }

    fn fill_clip_index(&self, fallback: &str) -> Result<bool> {
        let Err(error) = self.store.fill_clip_index(false) else {
            return Ok(true);
        };
        let error = anyhow::Error::from(error);
        if is_damaged(&error, self.clip_index()) {
            return Err(self.damaged(error));
        }
        eprintln!("cannot build the machine learning index ({error:#}); {fallback}");
        Ok(false)
    }

    pub fn similar(
        &self,
        candidates: &[Candidate],
        people: &People,
        max_distance: f64,
        exact: bool,
    ) -> Result<Vec<Group>> {
        self.checked(similar_images::groups(
            &self.store,
            candidates,
            people,
            max_distance,
            exact,
        ))
    }

    pub fn indexed(&self) -> Result<HashSet<i64>> {
        let indexed = self.store.db().clip_indexed_file_with_version();
        Ok(self.checked(indexed)?.into_keys().collect())
    }

    pub fn face_indexed(&self) -> Result<HashSet<i64>> {
        let indexed = self.store.db().face_indexed_file_ids(FACE_ML_VERSION);
        Ok(self.checked(indexed)?.into_keys().collect())
    }

    pub fn faces(&self, file_ids: &[i64]) -> Result<Vec<FaceRow>> {
        let faces = self
            .store
            .db()
            .get_faces_for_file_ids(file_ids, FACE_ML_VERSION);
        self.checked(faces)
    }

    pub fn clip(&self, file_ids: &[i64]) -> Result<Vec<ClipEmbedding>> {
        let embeddings = self
            .store
            .db()
            .get_clip_embeddings_for_file_ids_from_version(file_ids, CLIP_ML_VERSION);
        self.checked(embeddings)
    }

    pub async fn download(
        &mut self,
        replica: &Replica<'_>,
        scope: &HashSet<i64>,
        session: &Session,
        options: &Options,
    ) -> Result<()> {
        if !options.offline {
            let keys = replica.file_keys(&self.pending()?)?;
            self.fetch(&keys, scope, session).await?;
        }
        Ok(())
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
                self.stored(self.store.delete_clip(&deleted))?;
                self.stored(self.store.delete_face_index_for_files(&deleted))?;
            }
            let recorded = self.bookkeeping.write(|tx| {
                let mut queue = tx.prepare_cached(
                    "INSERT INTO pending VALUES(?1,?2) ON CONFLICT(id) DO UPDATE SET size=excluded.size",
                )?;
                let mut forget = tx.prepare_cached("DELETE FROM pending WHERE id=?1")?;
                for change in &page.changes {
                    if change.deleted {
                        forget.execute([change.file_id])?;
                    } else {
                        queue.execute([change.file_id, change.size.cast_signed()])?;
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
        let mut pending: Vec<(i64, u64)> = self
            .pending_sizes()?
            .into_iter()
            .filter(|(file_id, _)| keys.contains_key(file_id))
            .collect();
        pending.sort_unstable();
        if pending.len() > FETCH_LIMIT {
            eprintln!(
                "Downloading machine learning data for {} files.",
                pending.len()
            );
        }
        let (selected, others): (Vec<_>, Vec<_>) = pending
            .into_iter()
            .partition(|(file_id, _)| scope.contains(file_id));
        for batch in ml_data::batches(&selected)
            .into_iter()
            .chain(ml_data::batches(&others))
        {
            let files: Vec<(i64, &Key)> = batch
                .iter()
                .filter_map(|(file_id, _)| Some((*file_id, keys.get(file_id)?)))
                .collect();
            let outcomes = match ml_data::download(session, &files).await {
                Ok(outcomes) => outcomes,
                Err(error) => {
                    eprintln!("cannot download machine learning data: {error:#}");
                    return Ok(());
                }
            };
            let mut opened = Vec::new();
            let mut settled = Vec::new();
            let mut held_values = 0;
            for (file_id, outcome) in outcomes {
                match outcome {
                    Outcome::Downloaded(data) => {
                        held_values += embedding_values(&data);
                        opened.push(data);
                        settled.push(file_id);
                    }
                    Outcome::Absent => settled.push(file_id),
                    Outcome::Unavailable if scope.contains(&file_id) => {
                        eprintln!(
                            "file {file_id}: the server could not return machine learning data"
                        );
                    }
                    Outcome::Unreadable(error) if scope.contains(&file_id) => {
                        eprintln!("file {file_id}: cannot read machine learning data: {error:#}");
                    }
                    Outcome::Unavailable | Outcome::Unreadable(_) => {}
                }
                if held_values >= HELD_EMBEDDING_VALUES {
                    self.save(&mut opened, &mut settled)?;
                    held_values = 0;
                }
            }
            self.save(&mut opened, &mut settled)?;
        }
        Ok(())
    }

    fn save(&mut self, opened: &mut Vec<MlData>, settled: &mut Vec<i64>) -> Result<()> {
        self.stored(self.store.put_ml_data(opened))?;
        let recorded = self.bookkeeping.write(|tx| {
            let mut delete = tx.prepare_cached("DELETE FROM pending WHERE id=?1")?;
            for file_id in settled.iter() {
                delete.execute([file_id])?;
            }
            Ok(())
        });
        self.checked(recorded)?;
        opened.clear();
        settled.clear();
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

    fn pending_sizes(&self) -> Result<HashMap<i64, u64>> {
        let pending: core_db::Result<HashMap<i64, u64>> = self.bookkeeping.read(|db| {
            let mut statement = db.prepare("SELECT id, size FROM pending")?;
            Ok(statement
                .query_map([], |row| {
                    Ok((row.get(0)?, row.get::<_, i64>(1)?.cast_unsigned()))
                })?
                .collect::<SqliteResult<_>>()?)
        });
        self.checked(pending)
    }

    fn convert_vectors(&self) -> Result<()> {
        let Err(error) = self.rewrite_and_compact_vectors() else {
            return Ok(());
        };
        let error = anyhow::Error::from(error);
        if is_damaged(&error, self.clip_index()) {
            return Err(self.damaged(error));
        }
        eprintln!(
            "cannot update the stored machine learning vectors ({error:#}); it will be tried again later"
        );
        Ok(())
    }

    fn rewrite_and_compact_vectors(&self) -> ml_store::Result<()> {
        while !self.store.rewrite_vectors(VECTOR_REWRITE_BATCH)?.done {}
        self.store.compact_rewritten_vectors()?;
        Ok(())
    }

    fn checked<T, E: Into<anyhow::Error>>(&self, result: std::result::Result<T, E>) -> Result<T> {
        result.map_err(|error| {
            let error = error.into();
            if is_damaged(&error, self.clip_index()) {
                self.damaged(error)
            } else {
                error
            }
        })
    }

    fn stored(&self, result: ml_store::Result<()>) -> Result<()> {
        match result {
            Err(error @ ml_store::Error::Index(_))
                if !is_unusable_index(&error, self.clip_index()) =>
            {
                eprintln!("cannot update the machine learning index ({error}); it will be rebuilt");
                Ok(())
            }
            result => self.checked(result),
        }
    }

    fn clip_index(&self) -> &Path {
        self.store.index_path(Index::Clip)
    }

    fn damaged(&self, error: anyhow::Error) -> anyhow::Error {
        if let Err(marking) = fs::write(self.directory.join(DAMAGED), []) {
            eprintln!("cannot mark the local machine learning data as damaged: {marking}");
        }
        error.context(DAMAGED_DATA)
    }
}

pub fn report_missing(missing: usize, options: &Options) -> bool {
    if missing > 0 {
        if options.offline {
            eprintln!(
                "machine learning data for some selected files has not been downloaded ({missing}); run the command online to download it"
            );
        } else {
            eprintln!(
                "machine learning data for some selected files could not be downloaded ({missing})"
            );
        }
    }
    missing > 0
}

fn has_data(path: &Path) -> bool {
    fs::metadata(path).is_ok_and(|metadata| metadata.len() > 0)
}

fn embedding_values(data: &MlData) -> usize {
    data.clip.as_ref().map_or(0, |clip| clip.embedding.len())
        + data
            .faces
            .iter()
            .flatten()
            .map(|face| face.embedding.len())
            .sum::<usize>()
}

fn is_damaged(error: &anyhow::Error, index: &Path) -> bool {
    error.chain().any(|cause| {
        cause.downcast_ref::<ffi::Error>().is_some_and(|error| {
            matches!(
                error.code,
                ErrorCode::DatabaseCorrupt | ErrorCode::NotADatabase
            )
        }) || cause
            .downcast_ref::<ml_store::Error>()
            .is_some_and(|error| is_unusable_index(error, index))
    })
}

fn is_unusable_index(error: &ml_store::Error, index: &Path) -> bool {
    match error {
        ml_store::Error::Index(VecDbError::Corrupt(_)) => true,
        ml_store::Error::Index(VecDbError::Io { path, .. }) => {
            path.is_dir() && same_path(path, index)
        }
        _ => false,
    }
}

fn same_path(a: &Path, b: &Path) -> bool {
    matches!((fs::canonicalize(a), fs::canonicalize(b)), (Ok(a), Ok(b)) if a == b)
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

#[cfg(test)]
mod tests {
    use std::{fs, io, path::Path};

    use ente_photos::ml_store::{self, VecDbError};

    use super::is_unusable_index;

    fn io_error(path: &Path, kind: io::ErrorKind) -> ml_store::Error {
        ml_store::Error::Index(VecDbError::Io {
            path: path.to_owned(),
            source: io::Error::from(kind),
        })
    }

    #[test]
    fn only_a_directory_in_place_of_the_index_or_corruption_is_unusable() {
        let directory = tempfile::tempdir().unwrap();
        let store = directory.path();
        let canonical = fs::canonicalize(store).unwrap();
        let index = store.join("ml.vecdb.clip");
        fs::create_dir(&index).unwrap();
        let other = store.join("ml.vecdb.cluster_centroid");
        fs::create_dir(&other).unwrap();

        for kind in [io::ErrorKind::IsADirectory, io::ErrorKind::PermissionDenied] {
            for squatted in [index.clone(), canonical.join("ml.vecdb.clip")] {
                assert!(
                    is_unusable_index(&io_error(&squatted, kind), &index),
                    "{kind:?}"
                );
            }
        }
        for kind in [
            io::ErrorKind::PermissionDenied,
            io::ErrorKind::StorageFull,
            io::ErrorKind::Other,
        ] {
            for path in [
                store.to_path_buf(),
                canonical.clone(),
                other.clone(),
                store.join("missing"),
            ] {
                assert!(
                    !is_unusable_index(&io_error(&path, kind), &index),
                    "{path:?} {kind:?}"
                );
            }
        }
        assert!(is_unusable_index(
            &ml_store::Error::Index(VecDbError::Corrupt("bad frame".to_owned())),
            &index
        ));
        assert!(!is_unusable_index(
            &ml_store::Error::Index(VecDbError::Locked(index.clone())),
            &index
        ));
    }

    #[test]
    fn a_store_named_like_its_index_is_not_mistaken_for_it() {
        let directory = tempfile::tempdir().unwrap();
        let store = directory.path().join("ml.vecdb.clip");
        fs::create_dir(&store).unwrap();
        let index = store.join("ml.vecdb.clip");
        fs::write(&index, b"").unwrap();

        assert!(!is_unusable_index(
            &io_error(&store, io::ErrorKind::Other),
            &index
        ));
        assert!(!is_unusable_index(
            &io_error(&index, io::ErrorKind::Other),
            &index
        ));
    }

    #[cfg(unix)]
    #[test]
    fn a_symlink_in_place_of_the_index_is_followed() {
        let directory = tempfile::tempdir().unwrap();
        let store = directory.path().join("ml");
        fs::create_dir(&store).unwrap();
        let elsewhere = directory.path().join("elsewhere");
        fs::create_dir(&elsewhere).unwrap();
        let index = store.join("ml.vecdb.clip");
        std::os::unix::fs::symlink(&elsewhere, &index).unwrap();
        let reported = fs::canonicalize(&index).unwrap();

        assert!(is_unusable_index(
            &io_error(&reported, io::ErrorKind::IsADirectory),
            &index
        ));
        assert!(!is_unusable_index(
            &io_error(&store, io::ErrorKind::Other),
            &index
        ));
    }
}
