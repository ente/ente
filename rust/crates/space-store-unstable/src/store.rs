use std::{
    collections::HashMap,
    fs,
    io::{self, ErrorKind, Write},
    path::{Path, PathBuf},
    sync::{Mutex, MutexGuard, PoisonError},
};

use ente_core::crypto::{Key, Nonce, aead, hash, kdf};
use ente_space::SpaceCredential;
use rusqlite::{Connection, ErrorCode};
use serde::{Serialize, de::DeserializeOwned};
use uuid::Uuid;
use zeroize::Zeroizing;

const SCHEMA: &str = "CREATE TABLE cache (
    name TEXT PRIMARY KEY,
    sealed BLOB NOT NULL
) STRICT, WITHOUT ROWID;";

const VAULT: &str = "vault/1";

// Held while `vault`, `vault.new` or `ended` changes. One for the whole process, because an ended login and
// the sign-in that replaces it each have a store for the same folder.
static VAULT_FILES: Mutex<()> = Mutex::new(());

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("sqlite error: {0}")]
    Sqlite(#[from] rusqlite::Error),
    #[error("io error: {0}")]
    Io(#[from] io::Error),
    #[error("crypto error: {0}")]
    Crypto(#[from] ente_core::crypto::Error),
    #[error("saved Space credential cannot be opened with this key")]
    Unreadable,
}

pub type Result<T> = std::result::Result<T, Error>;

// One folder per saved login. `vault` holds the credential and is kept for as long as the login
// is. `space.db` and `pictures` only hold what the server can give back, so nothing that goes wrong
// with them is an error: what cannot be read is missing, and what cannot be written is dropped.
pub struct SpaceStore {
    folder: PathBuf,
    cache: Mutex<Cache>,
    key: Key,
}

struct Cache {
    path: PathBuf,
    conn: Option<Connection>,
    // Rows the disk did not take. Pictures are found through them, so they last until the app ends.
    unsaved: HashMap<String, Vec<u8>>,
}

impl SpaceStore {
    pub fn path(root: &Path, login_id: Uuid) -> PathBuf {
        folder(root, login_id).join("space.db")
    }

    pub fn open(root: &Path, login_id: Uuid, vault_key: &Key) -> Result<Self> {
        let folder = folder(root, login_id);
        fs::create_dir_all(&folder)?;
        let path = Self::path(root, login_id);
        let conn = match current(&path) {
            Ok(Some(conn)) => Some(conn),
            Ok(None) => rebuild(&path).ok(),
            Err(Error::Sqlite(error)) if damaged(&error) => rebuild(&path).ok(),
            Err(_) => None,
        };
        Ok(Self {
            folder,
            cache: Mutex::new(Cache {
                path,
                conn,
                unsaved: HashMap::new(),
            }),
            key: kdf::hkdf_sha256(vault_key, &format!("ente-space-store-v1:{login_id}")),
        })
    }

    pub fn has_credential(root: &Path, login_id: Uuid) -> Result<bool> {
        Ok(folder(root, login_id).join("vault").try_exists()?)
    }

    // Whether the last session of this login is known to be over, rather than there never having
    // been one.
    pub fn has_ended(root: &Path, login_id: Uuid) -> Result<bool> {
        Ok(folder(root, login_id).join("ended").try_exists()?)
    }

    pub fn remove(root: &Path, login_id: Uuid) -> Result<()> {
        let folder = folder(root, login_id);
        // First, so that the login cannot come back if the app ends before the rest is gone.
        absent(fs::remove_file(folder.join("vault")))?;
        loop {
            match fs::remove_dir_all(&folder) {
                // A picture arrived while the folder was being emptied.
                Err(error) if error.kind() == ErrorKind::DirectoryNotEmpty => {}
                result => return absent(result),
            }
        }
    }

    // Fails if a credential could not be saved now.
    pub fn check_writable(&self) -> Result<()> {
        let _held = vault_files();
        Ok(fs::remove_file(self.write_new(&[0; 512])?)?)
    }

    pub fn save_credential(&self, credential: &SpaceCredential) -> Result<()> {
        let token = credential.session_token.as_bytes();
        // Growing would leave a copy of the key in the buffer it grew out of.
        let mut text = Zeroizing::new(Vec::with_capacity(Key::BYTES + token.len()));
        text.extend_from_slice(credential.root_key.as_bytes());
        text.extend_from_slice(token);
        let sealed = self.seal(VAULT, text)?;
        let _held = vault_files();
        let new = self.write_new(&sealed)?;
        absent(fs::remove_file(self.folder.join("ended")))?;
        fs::rename(new, self.folder.join("vault"))?;
        // A rename is on disk only once its folder is.
        let _ = fs::File::open(&self.folder).and_then(|folder| folder.sync_all());
        Ok(())
    }

    fn write_new(&self, bytes: &[u8]) -> Result<PathBuf> {
        let path = self.folder.join("vault.new");
        let mut file = fs::File::create(&path)?;
        file.write_all(bytes)?;
        file.sync_all()?;
        Ok(path)
    }

    pub fn credential(&self) -> Result<Option<SpaceCredential>> {
        let sealed = match fs::read(self.folder.join("vault")) {
            Ok(sealed) => sealed,
            Err(error) if error.kind() == ErrorKind::NotFound => return Ok(None),
            Err(error) => return Err(error.into()),
        };
        let text = self.unseal(VAULT, &sealed)?;
        let (root_key, session_token) = text
            .split_first_chunk::<{ Key::BYTES }>()
            .ok_or(Error::Unreadable)?;
        Ok(Some(SpaceCredential {
            session_token: String::from_utf8(session_token.to_vec())
                .map_err(|_| Error::Unreadable)?,
            root_key: Key::from_bytes(*root_key),
        }))
    }

    // Leaves a credential alone that a later sign-in saved in place of this one.
    pub fn forget_credential(&self, credential: &SpaceCredential) {
        let _held = vault_files();
        if let Ok(Some(saved)) = self.credential()
            && saved.session_token == credential.session_token
        {
            let _ = fs::write(self.folder.join("ended"), []);
            let _ = fs::remove_file(self.folder.join("vault"));
        }
    }

    pub fn put(&self, name: &str, value: &impl Serialize) {
        let sealed = serde_json::to_vec(value)
            .ok()
            .and_then(|text| self.seal(&row_context(name), Zeroizing::new(text)).ok());
        if let Some(sealed) = sealed {
            self.cache().put(name, sealed);
        }
    }

    // A row that no longer opens or parses is a cache miss, the same as a missing one.
    pub fn get<T: DeserializeOwned>(&self, name: &str) -> Option<T> {
        let sealed = self.cache().get(name)?;
        let text = self.unseal(&row_context(name), &sealed).ok()?;
        serde_json::from_slice(&text).ok()
    }

    pub fn put_picture(&self, id: &str, bytes: &[u8]) {
        // Not `create_dir_all`: a picture can arrive after its login was removed, and must not
        // bring the folder back.
        let _ = fs::create_dir(self.folder.join("pictures"));
        if let Ok(sealed) = self.seal(&picture_context(id), Zeroizing::new(bytes.to_vec())) {
            let _ = fs::write(self.picture_path(id), sealed);
        }
    }

    // A file that cannot be read or no longer opens is a cache miss, the same as a missing one.
    pub fn picture(&self, id: &str) -> Option<Vec<u8>> {
        let sealed = fs::read(self.picture_path(id)).ok()?;
        let mut bytes = self.unseal(&picture_context(id), &sealed).ok()?;
        Some(std::mem::take(&mut *bytes))
    }

    fn picture_path(&self, id: &str) -> PathBuf {
        self.folder
            .join("pictures")
            .join(hex::encode(hash::sha256(id.as_bytes())))
    }

    fn seal(&self, context: &str, mut text: Zeroizing<Vec<u8>>) -> Result<Vec<u8>> {
        let (nonce, tag) = aead::encrypt_detached(&mut text, context.as_bytes(), &self.key)?;
        Ok([nonce.as_bytes().as_slice(), &tag, text.as_slice()].concat())
    }

    fn unseal(&self, context: &str, sealed: &[u8]) -> Result<Zeroizing<Vec<u8>>> {
        let (nonce, rest) = sealed
            .split_first_chunk::<{ Nonce::BYTES }>()
            .ok_or(Error::Unreadable)?;
        let (tag, text) = rest
            .split_first_chunk::<{ aead::TAG_BYTES }>()
            .ok_or(Error::Unreadable)?;
        let mut text = Zeroizing::new(text.to_vec());
        aead::decrypt_detached(
            &mut text,
            context.as_bytes(),
            tag,
            &Nonce::from_bytes(*nonce),
            &self.key,
        )
        .map_err(|_| Error::Unreadable)?;
        Ok(text)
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
                // Closed first: closing deletes the log file by its name, which the new database
                // shares.
                self.conn = None;
                self.conn = rebuild(&self.path).ok();
                work(self.conn.as_ref()?).ok()
            }
            done => done.ok(),
        }
    }
}

fn vault_files() -> MutexGuard<'static, ()> {
    VAULT_FILES.lock().unwrap_or_else(PoisonError::into_inner)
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

fn absent(result: io::Result<()>) -> Result<()> {
    match result {
        Err(error) if error.kind() != ErrorKind::NotFound => Err(error.into()),
        _ => Ok(()),
    }
}

fn connect(path: &Path) -> Result<Connection> {
    let conn = Connection::open(path)?;
    // busy_timeout comes first so switching to WAL waits for another connection instead of
    // failing.
    conn.execute_batch(
        "PRAGMA busy_timeout = 5000;
         PRAGMA journal_mode = WAL;
         PRAGMA synchronous = NORMAL;
         PRAGMA temp_store = MEMORY;
         PRAGMA secure_delete = ON;",
    )?;
    Ok(conn)
}

fn current(path: &Path) -> Result<Option<Connection>> {
    let conn = connect(path)?;
    let version: i64 = conn.pragma_query_value(None, "user_version", |row| row.get(0))?;
    Ok((version == fingerprint()).then_some(conn))
}

fn rebuild(path: &Path) -> Result<Connection> {
    for suffix in ["", "-wal", "-shm"] {
        let mut file = path.as_os_str().to_owned();
        file.push(suffix);
        absent(fs::remove_file(file))?;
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

// The schema's own hash is its version, so any change to it starts the cache again.
fn fingerprint() -> i64 {
    let hash = SCHEMA.bytes().fold(0x811c_9dc5_u32, |hash, byte| {
        (hash ^ u32::from(byte)).wrapping_mul(0x0100_0193)
    });
    i64::from(hash % 0x7fff_fffe) + 1
}
