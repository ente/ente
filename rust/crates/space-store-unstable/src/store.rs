use std::{
    collections::HashMap,
    fs,
    io::{self, ErrorKind},
    path::{Path, PathBuf},
    sync::{Mutex, MutexGuard, PoisonError},
};

use ente_core::crypto::{Key, Nonce, aead, hash, kdf};
use rusqlite::{Connection, ErrorCode};
use serde::{Serialize, de::DeserializeOwned};
use uuid::Uuid;
use zeroize::Zeroizing;

const SCHEMA: &str = "CREATE TABLE cache (
    name TEXT PRIMARY KEY,
    sealed BLOB NOT NULL
) STRICT, WITHOUT ROWID;";

pub(crate) struct SpaceStore {
    folder: PathBuf,
    cache: Mutex<Cache>,
    key: Key,
}

struct Cache {
    path: PathBuf,
    conn: Option<Connection>,
    unsaved: HashMap<String, Vec<u8>>,
}

impl SpaceStore {
    pub(crate) fn open(root: &Path, login_id: Uuid, master_key: &Key) -> io::Result<Self> {
        let folder = folder(root, login_id);
        fs::create_dir_all(&folder)?;
        let path = db_path(root, login_id);
        let conn = match current(&path) {
            Ok(Some(conn)) => Some(conn),
            Ok(None) => rebuild(&path).ok(),
            Err(error) if damaged(&error) => rebuild(&path).ok(),
            Err(_) => None,
        };
        Ok(Self {
            folder,
            cache: Mutex::new(Cache {
                path,
                conn,
                unsaved: HashMap::new(),
            }),
            key: kdf::hkdf_sha256(master_key, &format!("ente-space-store-v1:{login_id}")),
        })
    }

    pub(crate) fn remove(root: &Path, login_id: Uuid) -> io::Result<()> {
        let folder = folder(root, login_id);
        loop {
            match fs::remove_dir_all(&folder) {
                Err(error) if error.kind() == ErrorKind::DirectoryNotEmpty => {}
                result => return absent(result),
            }
        }
    }

    pub(crate) fn put(&self, name: &str, value: &impl Serialize) {
        let sealed = serde_json::to_vec(value)
            .ok()
            .and_then(|text| self.seal(&row_context(name), Zeroizing::new(text)).ok());
        if let Some(sealed) = sealed {
            self.cache().put(name, sealed);
        }
    }

    pub(crate) fn get<T: DeserializeOwned>(&self, name: &str) -> Option<T> {
        let sealed = self.cache().get(name)?;
        let text = self.unseal(&row_context(name), &sealed)?;
        serde_json::from_slice(&text).ok()
    }

    pub(crate) fn put_picture(&self, id: &str, bytes: &[u8]) {
        let _ = fs::create_dir(self.folder.join("pictures"));
        if let Ok(sealed) = self.seal(&picture_context(id), Zeroizing::new(bytes.to_vec())) {
            let _ = fs::write(self.picture_path(id), sealed);
        }
    }

    pub(crate) fn picture(&self, id: &str) -> Option<Vec<u8>> {
        let sealed = fs::read(self.picture_path(id)).ok()?;
        let mut bytes = self.unseal(&picture_context(id), &sealed)?;
        Some(std::mem::take(&mut *bytes))
    }

    fn picture_path(&self, id: &str) -> PathBuf {
        self.folder
            .join("pictures")
            .join(hex::encode(hash::sha256(id.as_bytes())))
    }

    fn seal(
        &self,
        context: &str,
        mut text: Zeroizing<Vec<u8>>,
    ) -> ente_core::crypto::Result<Vec<u8>> {
        let (nonce, tag) = aead::encrypt_detached(&mut text, context.as_bytes(), &self.key)?;
        Ok([nonce.as_bytes().as_slice(), &tag, text.as_slice()].concat())
    }

    fn unseal(&self, context: &str, sealed: &[u8]) -> Option<Zeroizing<Vec<u8>>> {
        let (nonce, rest) = sealed.split_first_chunk::<{ Nonce::BYTES }>()?;
        let (tag, text) = rest.split_first_chunk::<{ aead::TAG_BYTES }>()?;
        let mut text = Zeroizing::new(text.to_vec());
        aead::decrypt_detached(
            &mut text,
            context.as_bytes(),
            tag,
            &Nonce::from_bytes(*nonce),
            &self.key,
        )
        .ok()?;
        Some(text)
    }

    fn cache(&self) -> MutexGuard<'_, Cache> {
        self.cache.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

impl Cache {
    fn get(&mut self, name: &str) -> Option<Vec<u8>> {
        if let Some(sealed) = self.unsaved.get(name) {
            return Some(sealed.clone());
        }
        self.run(|conn| {
            conn.query_row("SELECT sealed FROM cache WHERE name = ?1", [name], |row| {
                row.get(0)
            })
        })
    }

    fn put(&mut self, name: &str, sealed: Vec<u8>) {
        let saved = self.run(|conn| {
            conn.execute(
                "INSERT INTO cache (name, sealed) VALUES (?1, ?2)
                 ON CONFLICT (name) DO UPDATE SET sealed = excluded.sealed",
                (name, &sealed),
            )
        });
        if saved.is_some() {
            self.unsaved.remove(name);
        } else {
            self.unsaved.insert(name.to_owned(), sealed);
        }
    }

    fn run<T>(&mut self, work: impl Fn(&Connection) -> rusqlite::Result<T>) -> Option<T> {
        match work(self.conn.as_ref()?) {
            Err(error) if damaged(&error) => {
                // Drop old connection first so its close cannot delete the rebuilt DB's WAL.
                self.conn = None;
                self.conn = rebuild(&self.path).ok();
                work(self.conn.as_ref()?).ok()
            }
            done => done.ok(),
        }
    }
}

fn row_context(name: &str) -> String {
    format!("cache/1:{name}")
}

fn picture_context(id: &str) -> String {
    format!("picture/1:{id}")
}

fn folder(root: &Path, login_id: Uuid) -> PathBuf {
    root.join("sessions").join(login_id.to_string())
}

fn db_path(root: &Path, login_id: Uuid) -> PathBuf {
    folder(root, login_id).join("space.db")
}

fn absent(result: io::Result<()>) -> io::Result<()> {
    match result {
        Err(error) if error.kind() != ErrorKind::NotFound => Err(error),
        _ => Ok(()),
    }
}

fn connect(path: &Path) -> rusqlite::Result<Connection> {
    let conn = Connection::open(path)?;
    // `busy_timeout` must precede `journal_mode = WAL` so concurrent opens wait.
    conn.execute_batch(
        "PRAGMA busy_timeout = 5000;
         PRAGMA journal_mode = WAL;
         PRAGMA synchronous = NORMAL;
         PRAGMA temp_store = MEMORY;
         PRAGMA secure_delete = ON;",
    )?;
    Ok(conn)
}

fn current(path: &Path) -> rusqlite::Result<Option<Connection>> {
    let conn = connect(path)?;
    let version: i64 = conn.pragma_query_value(None, "user_version", |row| row.get(0))?;
    Ok((version == fingerprint()).then_some(conn))
}

fn rebuild(path: &Path) -> rusqlite::Result<Connection> {
    for suffix in ["", "-wal", "-shm"] {
        let mut file = path.as_os_str().to_owned();
        file.push(suffix);
        let _ = absent(fs::remove_file(file));
    }
    let conn = connect(path)?;
    conn.execute_batch(&format!(
        "BEGIN IMMEDIATE; {SCHEMA} PRAGMA user_version = {}; COMMIT;",
        fingerprint()
    ))?;
    Ok(conn)
}

fn damaged(error: &rusqlite::Error) -> bool {
    matches!(
        error.sqlite_error_code(),
        Some(ErrorCode::NotADatabase | ErrorCode::DatabaseCorrupt)
    )
}

fn fingerprint() -> i64 {
    let hash = SCHEMA.bytes().fold(0x811c_9dc5_u32, |hash, byte| {
        (hash ^ u32::from(byte)).wrapping_mul(0x0100_0193)
    });
    i64::from(hash % 0x7fff_fffe) + 1
}

#[cfg(test)]
mod tests {
    use super::*;
    use ente_space::SpaceKeyResponse;

    const SLUG: &str = "a-slug-that-must-not-leak";
    const OWNED: &str = "owned-spaces";

    fn owned() -> Vec<SpaceKeyResponse> {
        vec![SpaceKeyResponse {
            space_id: "space-1".to_owned(),
            space_slug: SLUG.to_owned(),
            root_wrapped_space_key: "wrapped".to_owned(),
            public_key: "public".to_owned(),
            encrypted_secret_key: "secret".to_owned(),
            pq_encrypted_secret_key: String::new(),
            encrypted_profile: "profile".to_owned(),
            key_version: 1,
        }]
    }

    fn holds(dir: &Path, needle: &[u8]) -> bool {
        fs::read_dir(dir)
            .unwrap_or_else(|error| panic!("login folder: {error}"))
            .map(|entry| {
                entry
                    .and_then(|entry| fs::read(entry.path()))
                    .unwrap_or_else(|error| panic!("store file: {error}"))
            })
            .any(|bytes| bytes.windows(needle.len()).any(|window| window == needle))
    }

    #[test]
    fn a_saved_cache_survives_a_relaunch_and_stays_sealed_on_disk() {
        let root = tempfile::tempdir().expect("root");
        let login = Uuid::new_v4();
        let master_key = Key::generate();
        let dir = folder(root.path(), login);

        let store = SpaceStore::open(root.path(), login, &master_key).expect("open");
        assert_eq!(db_path(root.path(), login), dir.join("space.db"));
        assert!(store.get::<Vec<SpaceKeyResponse>>(OWNED).is_none());
        store.put(OWNED, &owned());
        assert!(!holds(&dir, SLUG.as_bytes()));
        drop(store);
        assert!(!holds(&dir, SLUG.as_bytes()));

        let reopened = SpaceStore::open(root.path(), login, &master_key).expect("reopen");
        let spaces = reopened.get::<Vec<SpaceKeyResponse>>(OWNED).expect("cache");
        assert_eq!(spaces[0].space_slug, SLUG);

        let wrong_key = SpaceStore::open(root.path(), login, &Key::generate()).expect("wrong key");
        assert!(wrong_key.get::<Vec<SpaceKeyResponse>>(OWNED).is_none());

        let other = Uuid::new_v4();
        let other_dir = folder(root.path(), other);
        fs::create_dir_all(&other_dir).expect("other dir");
        fs::copy(dir.join("space.db"), other_dir.join("space.db")).expect("copy");
        let moved = SpaceStore::open(root.path(), other, &master_key).expect("moved");
        assert!(moved.get::<Vec<SpaceKeyResponse>>(OWNED).is_none());
    }

    #[test]
    fn a_changed_or_damaged_database_starts_again() {
        let root = tempfile::tempdir().expect("root");
        let login = Uuid::new_v4();
        let master_key = Key::generate();
        let path = db_path(root.path(), login);
        let fill = || {
            let store = SpaceStore::open(root.path(), login, &master_key).expect("open");
            store.put(OWNED, &owned());
            assert!(store.get::<Vec<SpaceKeyResponse>>(OWNED).is_some());
        };
        let reopened_empty = || {
            let store = SpaceStore::open(root.path(), login, &master_key).expect("reopen");
            assert!(store.get::<Vec<SpaceKeyResponse>>(OWNED).is_none());
        };

        fill();
        Connection::open(&path)
            .expect("raw")
            .pragma_update(None, "user_version", 7)
            .expect("another schema");
        reopened_empty();

        fill();
        fs::write(&path, b"not a database").expect("damage");
        reopened_empty();

        fill();
        let whole = fs::read(&path).expect("database");
        let mut overwritten = whole.clone();
        overwritten[4096..].fill(0xff);
        for damage in [&whole[..4096], &overwritten] {
            fs::write(&path, damage).expect("damage");
            reopened_empty();
            fs::write(&path, damage).expect("damage");
            fill();
            let refilled = SpaceStore::open(root.path(), login, &master_key).expect("reopen");
            assert!(refilled.get::<Vec<SpaceKeyResponse>>(OWNED).is_some());
        }
    }

    #[test]
    fn a_cache_the_disk_refuses_lasts_until_the_store_closes() {
        let root = tempfile::tempdir().expect("root");
        let login = Uuid::new_v4();
        let master_key = Key::generate();
        let dir = folder(root.path(), login);
        let open = || SpaceStore::open(root.path(), login, &master_key).expect("open");
        let store = open();
        store.put(OWNED, &"before");

        let raw = Connection::open(db_path(root.path(), login)).expect("raw");
        raw.execute_batch(
            "CREATE TABLE tries (name TEXT);
             CREATE TRIGGER full BEFORE INSERT ON cache BEGIN
                 INSERT INTO tries VALUES (new.name);
                 SELECT RAISE(FAIL, 'full');
             END",
        )
        .expect("refuse writes");
        fs::write(dir.join("pictures"), b"in the way").expect("refuse pictures");
        store.put(OWNED, &"after");
        store.put_picture("one", b"one");
        assert_eq!(store.get::<String>(OWNED).as_deref(), Some("after"));
        assert!(store.picture("one").is_none());
        let tries: i64 = raw
            .query_row("SELECT count(*) FROM tries", [], |row| row.get(0))
            .expect("tries");
        assert_eq!(tries, 1);
        drop((store, raw));
        assert_eq!(open().get::<String>(OWNED).as_deref(), Some("before"));

        let database = db_path(root.path(), login);
        fs::remove_file(&database).expect("remove");
        fs::create_dir(&database).expect("in the way");
        let store = open();
        store.put(OWNED, &"memory");
        assert_eq!(store.get::<String>(OWNED).as_deref(), Some("memory"));
    }

    #[test]
    fn a_picture_that_arrives_late_does_not_bring_a_removed_login_back() {
        let root = tempfile::tempdir().expect("root");
        let master_key = Key::generate();
        for _ in 0..20 {
            let login = Uuid::new_v4();
            let dir = folder(root.path(), login);
            let store = SpaceStore::open(root.path(), login, &master_key).expect("open");
            std::thread::scope(|scope| {
                scope.spawn(|| {
                    for count in 0..200 {
                        store.put_picture(&count.to_string(), b"picture");
                    }
                });
                SpaceStore::remove(root.path(), login).expect("remove");
            });
            store.put_picture("late", b"picture");
            store.put(OWNED, &"late");
            assert!(!dir.exists());
        }
    }

    #[test]
    fn pictures_survive_a_relaunch_and_stay_sealed_on_disk() {
        let root = tempfile::tempdir().expect("root");
        let login = Uuid::new_v4();
        let master_key = Key::generate();
        let pictures = folder(root.path(), login).join("pictures");
        let store = SpaceStore::open(root.path(), login, &master_key).expect("open");
        assert!(store.picture("one").is_none());
        store.put_picture("one", SLUG.as_bytes());
        store.put_picture("two", b"two");
        assert!(!holds(&pictures, SLUG.as_bytes()));
        drop(store);

        let reopened = SpaceStore::open(root.path(), login, &master_key).expect("reopen");
        assert_eq!(reopened.picture("one").as_deref(), Some(SLUG.as_bytes()));

        let files: Vec<_> = fs::read_dir(&pictures)
            .expect("pictures")
            .map(|entry| entry.expect("picture").path())
            .collect();
        let [first, second] = files.as_slice() else {
            panic!("expected two pictures");
        };
        fs::copy(first, second).expect("swap");
        fs::write(first, b"damaged").expect("damage");
        assert!(reopened.picture("one").is_none());
        assert!(reopened.picture("two").is_none());

        SpaceStore::remove(root.path(), login).expect("remove");
        assert!(!pictures.exists());
    }

    #[test]
    fn a_cache_row_does_not_open_as_a_picture() {
        let root = tempfile::tempdir().expect("root");
        let login = Uuid::new_v4();
        let dir = folder(root.path(), login);
        let store = SpaceStore::open(root.path(), login, &Key::generate()).expect("open");
        store.put("picture/1:one", &SLUG);
        let raw = Connection::open(db_path(root.path(), login)).expect("raw");
        let row: Vec<u8> = raw
            .query_row(
                "SELECT sealed FROM cache WHERE name = ?1",
                ["picture/1:one"],
                |row| row.get(0),
            )
            .expect("row");
        fs::create_dir(dir.join("pictures")).expect("pictures");
        let picture = dir.join("pictures").join(hex::encode(hash::sha256(b"one")));
        fs::write(picture, row).expect("copy");
        assert!(store.picture("one").is_none());
    }
}
