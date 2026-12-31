use std::{
    collections::HashMap,
    fs,
    io::{self, ErrorKind},
    path::{Path, PathBuf},
    sync::{Mutex, MutexGuard, PoisonError},
};

use ente_core::crypto::{Key, Nonce, aead, hash, kdf};
use serde::{Serialize, de::DeserializeOwned};
use uuid::Uuid;
use zeroize::Zeroizing;

pub(crate) struct SpaceStore {
    folder: PathBuf,
    unsaved: Mutex<HashMap<String, Vec<u8>>>,
    key: Key,
}

impl SpaceStore {
    pub(crate) fn open(root: &Path, login_id: Uuid, master_key: &Key) -> io::Result<Self> {
        let folder = folder(root, login_id);
        fs::create_dir_all(&folder)?;
        Ok(Self {
            folder,
            unsaved: Mutex::default(),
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
            let mut unsaved = self.unsaved();
            if write_sealed(&self.folder.join("rows"), &hashed(name), &sealed).is_ok() {
                unsaved.remove(name);
            } else {
                unsaved.insert(name.to_owned(), sealed);
            }
        }
    }

    pub(crate) fn is_unsaved(&self, name: &str) -> bool {
        self.unsaved().contains_key(name)
    }

    pub(crate) fn get<T: DeserializeOwned>(&self, name: &str) -> Option<T> {
        let sealed = self
            .unsaved()
            .get(name)
            .cloned()
            .or_else(|| fs::read(self.row_path(name)).ok())?;
        let text = self.unseal(&row_context(name), sealed)?;
        serde_json::from_slice(&text).ok()
    }

    pub(crate) fn put_picture(&self, id: &str, bytes: &[u8]) {
        if let Ok(sealed) = self.seal(&picture_context(id), Zeroizing::new(bytes.to_vec())) {
            let _ = write_sealed(&self.folder.join("pictures"), &hashed(id), &sealed);
        }
    }

    pub(crate) fn remove_picture(&self, id: &str) {
        let _ = absent(fs::remove_file(self.picture_path(id)));
    }

    pub(crate) fn picture(&self, id: &str) -> Option<Vec<u8>> {
        let sealed = fs::read(self.picture_path(id)).ok()?;
        let mut bytes = self.unseal(&picture_context(id), sealed)?;
        Some(std::mem::take(&mut *bytes))
    }

    fn row_path(&self, name: &str) -> PathBuf {
        self.folder.join("rows").join(hashed(name))
    }

    fn picture_path(&self, id: &str) -> PathBuf {
        self.folder.join("pictures").join(hashed(id))
    }

    fn seal(
        &self,
        context: &str,
        mut text: Zeroizing<Vec<u8>>,
    ) -> ente_core::crypto::Result<Vec<u8>> {
        let (nonce, tag) = aead::encrypt_detached(&mut text, context.as_bytes(), &self.key)?;
        Ok([nonce.as_bytes().as_slice(), &tag, text.as_slice()].concat())
    }

    fn unseal(&self, context: &str, sealed: Vec<u8>) -> Option<Zeroizing<Vec<u8>>> {
        let mut bytes = Zeroizing::new(sealed);
        let (nonce, rest) = bytes.split_first_chunk_mut::<{ Nonce::BYTES }>()?;
        let (tag, text) = rest.split_first_chunk_mut::<{ aead::TAG_BYTES }>()?;
        aead::decrypt_detached(
            text,
            context.as_bytes(),
            tag,
            &Nonce::from_bytes(*nonce),
            &self.key,
        )
        .ok()?;
        bytes.drain(..Nonce::BYTES + aead::TAG_BYTES);
        Some(bytes)
    }

    fn unsaved(&self) -> MutexGuard<'_, HashMap<String, Vec<u8>>> {
        self.unsaved.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

fn write_sealed(dir: &Path, file_name: &str, bytes: &[u8]) -> io::Result<()> {
    match fs::create_dir(dir) {
        Ok(()) => {}
        Err(error) if error.kind() == ErrorKind::AlreadyExists => {}
        Err(error) => return Err(error),
    }
    let temp = dir.join(format!("{file_name}.{}.tmp", Uuid::new_v4()));
    let result = fs::write(&temp, bytes).and_then(|()| fs::rename(&temp, dir.join(file_name)));
    if result.is_err() {
        let _ = fs::remove_file(&temp);
    }
    result
}

fn hashed(value: &str) -> String {
    hex::encode(hash::sha256(value.as_bytes()))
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

fn absent(result: io::Result<()>) -> io::Result<()> {
    match result {
        Err(error) if error.kind() != ErrorKind::NotFound => Err(error),
        _ => Ok(()),
    }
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
            .unwrap_or_else(|error| panic!("store dir: {error}"))
            .any(|entry| {
                let path = entry
                    .unwrap_or_else(|error| panic!("entry: {error}"))
                    .path();
                if path.is_dir() {
                    holds(&path, needle)
                } else {
                    fs::read(path)
                        .unwrap_or_else(|error| panic!("store file: {error}"))
                        .windows(needle.len())
                        .any(|window| window == needle)
                }
            })
    }

    #[test]
    fn a_saved_cache_survives_a_relaunch_and_stays_sealed_on_disk() {
        let root = tempfile::tempdir().expect("root");
        let login = Uuid::new_v4();
        let master_key = Key::generate();
        let dir = folder(root.path(), login);

        let store = SpaceStore::open(root.path(), login, &master_key).expect("open");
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
        let other_rows = folder(root.path(), other).join("rows");
        fs::create_dir_all(&other_rows).expect("other rows");
        fs::copy(
            dir.join("rows").join(hashed(OWNED)),
            other_rows.join(hashed(OWNED)),
        )
        .expect("copy");
        let moved = SpaceStore::open(root.path(), other, &master_key).expect("moved");
        assert!(moved.get::<Vec<SpaceKeyResponse>>(OWNED).is_none());
    }

    #[test]
    fn damaged_cache_files_are_ignored_and_overwritten() {
        let root = tempfile::tempdir().expect("root");
        let login = Uuid::new_v4();
        let master_key = Key::generate();
        let store = SpaceStore::open(root.path(), login, &master_key).expect("open");
        store.put(OWNED, &owned());
        let row = store.row_path(OWNED);
        let whole = fs::read(&row).expect("row");

        for bad in [&b"not sealed"[..], &whole[..whole.len() - 1]] {
            fs::write(&row, bad).expect("damage");
            assert!(store.get::<Vec<SpaceKeyResponse>>(OWNED).is_none());
        }

        store.put(OWNED, &owned());
        let reopened = SpaceStore::open(root.path(), login, &master_key).expect("reopen");
        assert_eq!(
            reopened.get::<Vec<SpaceKeyResponse>>(OWNED).expect("cache")[0].space_slug,
            SLUG
        );
    }

    #[test]
    fn a_cache_the_disk_refuses_lasts_until_the_store_closes() {
        let root = tempfile::tempdir().expect("root");
        let login = Uuid::new_v4();
        let master_key = Key::generate();
        let dir = folder(root.path(), login);
        let open = || SpaceStore::open(root.path(), login, &master_key).expect("open");
        let store = open();
        fs::write(dir.join("rows"), b"in the way").expect("refuse rows");
        fs::write(dir.join("pictures"), b"in the way").expect("refuse pictures");
        store.put(OWNED, &"after");
        store.put_picture("one", b"one");
        assert_eq!(store.get::<String>(OWNED).as_deref(), Some("after"));
        assert!(store.picture("one").is_none());
        drop(store);
        assert!(open().get::<String>(OWNED).is_none());
    }

    #[test]
    fn a_late_write_does_not_bring_a_removed_login_back() {
        let root = tempfile::tempdir().expect("root");
        let master_key = Key::generate();
        for _ in 0..20 {
            let login = Uuid::new_v4();
            let dir = folder(root.path(), login);
            let store = SpaceStore::open(root.path(), login, &master_key).expect("open");
            std::thread::scope(|scope| {
                scope.spawn(|| {
                    for count in 0..200 {
                        store.put(&count.to_string(), &count);
                        store.put_picture(&count.to_string(), b"picture");
                    }
                });
                SpaceStore::remove(root.path(), login).expect("remove");
            });
            store.put(OWNED, &"late");
            store.put_picture("late", b"picture");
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

        let first = reopened.picture_path("one");
        let second = reopened.picture_path("two");
        fs::copy(&first, &second).expect("swap");
        fs::write(&first, b"damaged").expect("damage");
        assert!(reopened.picture("one").is_none());
        assert!(reopened.picture("two").is_none());

        SpaceStore::remove(root.path(), login).expect("remove");
        assert!(!pictures.exists());
    }

    #[test]
    fn a_cache_row_does_not_open_as_a_picture_or_another_row() {
        let root = tempfile::tempdir().expect("root");
        let login = Uuid::new_v4();
        let dir = folder(root.path(), login);
        let store = SpaceStore::open(root.path(), login, &Key::generate()).expect("open");
        store.put("picture/1:one", &SLUG);
        let row = fs::read(store.row_path("picture/1:one")).expect("row");
        fs::create_dir(dir.join("pictures")).expect("pictures");
        fs::write(store.picture_path("one"), &row).expect("copy picture");
        fs::write(store.row_path("other"), &row).expect("copy row");
        assert!(store.picture("one").is_none());
        assert!(store.get::<String>("other").is_none());
    }

    #[test]
    fn removing_pictures_deletes_cached_entries() {
        let root = tempfile::tempdir().expect("root");
        let login = Uuid::new_v4();
        let store = SpaceStore::open(root.path(), login, &Key::generate()).expect("open");
        store.put_picture("one", b"bytes");
        assert_eq!(store.picture("one").as_deref(), Some(&b"bytes"[..]));
        store.remove_picture("one");
        store.remove_picture("one");
        assert!(store.picture("one").is_none());
    }
}
