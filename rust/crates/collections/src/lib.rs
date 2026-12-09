pub mod client;

use ente_core::{
    Session, b64,
    crypto::{self, Key, Nonce, kdf, secretbox},
    pq,
};
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CollectionFileRef {
    pub file_id: i64,
    pub collection_id: i64,
}

const COLLECTION_KEY_KEK: &str = "ente-collection-key-kek";

#[derive(Debug, Clone, Copy, Default)]
pub struct StoredCollectionKey<'a> {
    pub collection_id: i64,
    pub owner_id: i64,
    pub encrypted_key: Option<&'a str>,
    pub key_decryption_nonce: Option<&'a str>,
    pub kek_encrypted_key: Option<&'a str>,
    pub kek_key_decryption_nonce: Option<&'a str>,
    pub pq_encrypted_key: Option<&'a str>,
    pub pq_wrapped_encrypted_key: Option<&'a str>,
}

pub fn open_collection_key(session: &Session, stored: StoredCollectionKey<'_>) -> Result<Key> {
    let key = if stored.owner_id != session.user_id {
        session.open_sealed(
            pq::SealedCopy {
                classical: stored.encrypted_key,
                pq: stored.pq_encrypted_key,
                pq_wrapped: stored.pq_wrapped_encrypted_key,
            },
            pq::COLLECTION_KEY,
            &pq::aad(stored.collection_id),
        )?
    } else if let Some(encrypted_key) = present(stored.kek_encrypted_key) {
        let nonce =
            present(stored.kek_key_decryption_nonce).ok_or(Error::MissingKeyDecryptionNonce)?;
        open_locked(encrypted_key, nonce, &collection_key_kek(session))?
    } else {
        let encrypted_key = stored.encrypted_key.ok_or(Error::MissingEncryptedKey)?;
        let nonce = stored
            .key_decryption_nonce
            .ok_or(Error::MissingKeyDecryptionNonce)?;
        open_locked(encrypted_key, nonce, &session.master_key)?
    };
    Ok(Key::try_from_slice(&key)?)
}

fn present(value: Option<&str>) -> Option<&str> {
    value.filter(|value| !value.is_empty())
}

fn open_locked(encrypted_key: &str, nonce: &str, key: &Key) -> Result<Vec<u8>> {
    Ok(secretbox::decrypt(
        &b64::decode(encrypted_key)?,
        &Nonce::try_from_slice(&b64::decode(nonce)?)?,
        key,
    )?)
}

fn collection_key_kek(session: &Session) -> Key {
    kdf::hkdf_sha256(&session.master_key, COLLECTION_KEY_KEK)
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LockedCollectionKey {
    pub encrypted_key: String,
    pub key_decryption_nonce: String,
    pub kek_encrypted_key: String,
    pub kek_key_decryption_nonce: String,
}

pub fn lock_collection_key(session: &Session, collection_key: &Key) -> Result<LockedCollectionKey> {
    let classical = secretbox::encrypt(collection_key.as_bytes(), &session.master_key);
    let kek = collection_key_kek(session);
    let locked = secretbox::encrypt(collection_key.as_bytes(), &kek);
    if locked.decrypt(&kek)? != collection_key.as_bytes() {
        return Err(crypto::Error::DecryptionFailed.into());
    }
    Ok(LockedCollectionKey {
        encrypted_key: b64::encode(&classical.encrypted_data),
        key_decryption_nonce: b64::encode(classical.nonce.as_bytes()),
        kek_encrypted_key: b64::encode(&locked.encrypted_data),
        kek_key_decryption_nonce: b64::encode(locked.nonce.as_bytes()),
    })
}

#[derive(Clone, Copy)]
pub struct ShareableCollection<'a> {
    pub id: i64,
    pub key: &'a Key,
    pub encrypted_name: Option<&'a str>,
    pub name_decryption_nonce: Option<&'a str>,
}

pub fn ensure_collection_key_shareable(
    session: &Session,
    collection: ShareableCollection<'_>,
) -> Result<()> {
    if is_account_key(session, collection.key) {
        return Err(Error::KeyNotShareable("it is an account key"));
    }
    let (Some(encrypted_name), Some(nonce)) = (
        present(collection.encrypted_name),
        present(collection.name_decryption_nonce),
    ) else {
        return Err(Error::KeyNotShareable("the album has no encrypted name"));
    };
    let name = open_locked(encrypted_name, nonce, collection.key)
        .map_err(|_| Error::KeyNotShareable("it does not open the album's encrypted name"))?;
    String::from_utf8(name)
        .map_err(|_| Error::KeyNotShareable("the album's encrypted name is not text"))?;
    Ok(())
}

fn is_account_key(session: &Session, key: &Key) -> bool {
    *key == session.master_key
        || *key == session.recovery_key
        || *key == Key::from_bytes(*session.secret_key.as_bytes())
}

#[derive(Clone, Copy)]
pub struct OldFolderPath<'a> {
    pub name: &'a str,
    pub encrypted_path: &'a str,
    pub path_decryption_nonce: &'a str,
}

#[derive(Clone, Copy)]
pub struct LockedFileKey<'a> {
    pub encrypted_key: &'a str,
    pub key_decryption_nonce: &'a str,
}

#[derive(Clone, Copy)]
pub struct PlainNamedAlbum<'a> {
    pub key: &'a Key,
    pub name: Option<&'a str>,
    pub encrypted_name: Option<&'a str>,
    pub old_folders: &'a [OldFolderPath<'a>],
    pub file_keys: &'a [LockedFileKey<'a>],
}

pub fn encrypt_plain_album_name(
    session: &Session,
    album: PlainNamedAlbum<'_>,
) -> Option<secretbox::EncryptedBox> {
    if present(album.encrypted_name).is_some() || is_account_key(session, album.key) {
        return None;
    }
    let name = present(album.name)?;
    let account_is_old = album.old_folders.iter().any(|folder| {
        open_locked(
            folder.encrypted_path,
            folder.path_decryption_nonce,
            &session.master_key,
        )
        .is_ok_and(|path| path == folder.name.as_bytes())
    });
    let key_opens_every_photo = account_is_old
        && !album.file_keys.is_empty()
        && album.file_keys.iter().all(|file| {
            open_locked(file.encrypted_key, file.key_decryption_nonce, album.key)
                .is_ok_and(|key| Key::try_from_slice(&key).is_ok())
        });
    key_opens_every_photo.then(|| secretbox::encrypt(name.as_bytes(), album.key))
}

pub fn seal_collection_key(
    session: &Session,
    collection: ShareableCollection<'_>,
    recipient: &pq::Recipient,
) -> Result<pq::SealedCopies> {
    ensure_collection_key_shareable(session, collection)?;
    seal(collection.id, collection.key, recipient)
}

pub fn seal_collection_key_for_self(
    session: &Session,
    collection_id: i64,
    collection_key: &Key,
) -> Result<pq::SealedCopies> {
    seal(collection_id, collection_key, &session.recipient())
}

fn seal(
    collection_id: i64,
    collection_key: &Key,
    recipient: &pq::Recipient,
) -> Result<pq::SealedCopies> {
    Ok(pq::seal(
        collection_key.as_bytes(),
        recipient,
        pq::COLLECTION_KEY,
        &pq::aad(collection_id),
    )?)
}

pub type Result<T> = std::result::Result<T, Error>;

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error(transparent)]
    Http(#[from] ente_core::http::Error),
    #[error(transparent)]
    Decode(#[from] b64::DecodeError),
    #[error(transparent)]
    Crypto(#[from] crypto::Error),
    #[error("Owned collection is missing its encrypted key")]
    MissingEncryptedKey,
    #[error("Owned collection is missing its key decryption nonce")]
    MissingKeyDecryptionNonce,
    #[error("collection key cannot be shared: {0}")]
    KeyNotShareable(&'static str),
    #[error("invalid collection {id}: {reason}")]
    InvalidCollection { id: i64, reason: &'static str },
    #[error("file changes did not advance the cursor for collection {0}")]
    CursorDidNotAdvance(i64),
    #[error("trash changes did not advance the cursor")]
    TrashCursorDidNotAdvance,
    #[error("invalid source page: {0}")]
    InvalidPage(&'static str),
}

#[cfg(test)]
mod tests {
    use super::*;
    use ente_core::{
        crypto::{SecretKey, hpke},
        http::ApiConfig,
    };

    fn session(pq_secret_key: Option<hpke::SecretKey>) -> Session {
        Session::new(
            ApiConfig {
                origin: "http://localhost".into(),
                client_package: None,
                client_version: None,
                user_agent: None,
                auth: None,
            },
            42,
            Key::generate(),
            Key::generate(),
            SecretKey::generate(),
            pq_secret_key,
        )
        .unwrap()
    }

    fn encrypted_name(name: &[u8], key: &Key) -> (String, String) {
        let encrypted = secretbox::encrypt(name, key);
        (
            b64::encode(&encrypted.encrypted_data),
            b64::encode(encrypted.nonce.as_bytes()),
        )
    }

    #[test]
    fn opens_owned_and_shared_collection_keys() {
        let session = session(None);

        let owned_key = Key::generate();
        let locked = lock_collection_key(&session, &owned_key).unwrap();
        let owned = StoredCollectionKey {
            collection_id: 9,
            owner_id: 42,
            encrypted_key: Some(&locked.encrypted_key),
            key_decryption_nonce: Some(&locked.key_decryption_nonce),
            ..Default::default()
        };
        assert_eq!(open_collection_key(&session, owned).unwrap(), owned_key);
        let with_kek = StoredCollectionKey {
            kek_encrypted_key: Some(&locked.kek_encrypted_key),
            kek_key_decryption_nonce: Some(&locked.kek_key_decryption_nonce),
            ..owned
        };
        assert_eq!(open_collection_key(&session, with_kek).unwrap(), owned_key);
        let kek_only = StoredCollectionKey {
            encrypted_key: None,
            key_decryption_nonce: None,
            ..with_kek
        };
        assert_eq!(open_collection_key(&session, kek_only).unwrap(), owned_key);
        let swapped = StoredCollectionKey {
            kek_encrypted_key: Some(&locked.encrypted_key),
            kek_key_decryption_nonce: Some(&locked.key_decryption_nonce),
            ..owned
        };
        assert!(open_collection_key(&session, swapped).is_err());

        let shared_key = Key::generate();
        let (name, nonce) = encrypted_name("Trip".as_bytes(), &shared_key);
        let collection = ShareableCollection {
            id: 9,
            key: &shared_key,
            encrypted_name: Some(&name),
            name_decryption_nonce: Some(&nonce),
        };
        fn shared(copies: &pq::SealedCopies) -> StoredCollectionKey<'_> {
            StoredCollectionKey {
                collection_id: 9,
                owner_id: 7,
                encrypted_key: copies.classical.as_deref(),
                pq_encrypted_key: copies.pq.as_deref(),
                ..Default::default()
            }
        }

        let copies = seal_collection_key(&session, collection, &session.recipient()).unwrap();
        assert!(copies.pq.is_none());
        assert_eq!(
            open_collection_key(&session, shared(&copies)).unwrap(),
            shared_key
        );

        let session = self::session(Some(hpke::SecretKey::generate()));
        let copies = seal_collection_key(&session, collection, &session.recipient()).unwrap();
        assert!(copies.classical.is_some());
        assert_eq!(
            open_collection_key(&session, shared(&copies)).unwrap(),
            shared_key
        );
        let pq_only = StoredCollectionKey {
            encrypted_key: None,
            ..shared(&copies)
        };
        assert_eq!(open_collection_key(&session, pq_only).unwrap(), shared_key);
        let other_album = StoredCollectionKey {
            collection_id: 10,
            ..pq_only
        };
        assert!(open_collection_key(&session, other_album).is_err());

        let copies = seal_collection_key_for_self(&session, 9, &shared_key).unwrap();
        assert_eq!(
            open_collection_key(&session, shared(&copies)).unwrap(),
            shared_key
        );
        assert!(copies.classical.is_some() && copies.pq.is_some());
    }

    #[test]
    fn seals_only_a_key_that_opens_the_album_name() {
        let session = session(None);
        let recipient = session.recipient();
        let key = Key::generate();
        let (name, nonce) = encrypted_name("Trip".as_bytes(), &key);
        let refused = |key: &Key, name: Option<&str>, nonce: Option<&str>| {
            matches!(
                seal_collection_key(
                    &session,
                    ShareableCollection {
                        id: 9,
                        key,
                        encrypted_name: name,
                        name_decryption_nonce: nonce,
                    },
                    &recipient,
                ),
                Err(Error::KeyNotShareable(_))
            )
        };

        assert!(!refused(&key, Some(&name), Some(&nonce)));

        let secret_key = Key::from_bytes(*session.secret_key.as_bytes());
        for account_key in [&session.master_key, &session.recovery_key, &secret_key] {
            let (name, nonce) = encrypted_name("Trip".as_bytes(), account_key);
            assert!(refused(account_key, Some(&name), Some(&nonce)));
        }

        assert!(refused(&key, None, None));
        assert!(refused(&key, Some(""), Some("")));
        assert!(refused(&key, Some(&name), None));
        assert!(refused(&Key::generate(), Some(&name), Some(&nonce)));
        assert!(refused(&key, Some("not base64"), Some(&nonce)));

        let (name, nonce) = encrypted_name(&[0xff, 0xfe], &key);
        assert!(refused(&key, Some(&name), Some(&nonce)));
    }

    #[test]
    fn encrypts_a_plain_name_only_in_an_old_account_under_the_key_of_the_photos() {
        type Locked = (String, String);
        let session = session(None);
        let key = Key::generate();
        let path = encrypted_name(b"Camera", &session.master_key);
        let camera = [("Camera", &path)];
        let photo = |key: &Key| encrypted_name(Key::generate().as_bytes(), key);
        let photos = [photo(&key), photo(&key)];
        let named = |key, name, encrypted_name, folders: &[(&str, &Locked)], photos: &[Locked]| {
            let old_folders: Vec<_> = folders
                .iter()
                .map(|(name, path)| OldFolderPath {
                    name,
                    encrypted_path: &path.0,
                    path_decryption_nonce: &path.1,
                })
                .collect();
            let file_keys: Vec<_> = photos
                .iter()
                .map(|photo| LockedFileKey {
                    encrypted_key: &photo.0,
                    key_decryption_nonce: &photo.1,
                })
                .collect();
            encrypt_plain_album_name(
                &session,
                PlainNamedAlbum {
                    key,
                    name,
                    encrypted_name,
                    old_folders: &old_folders,
                    file_keys: &file_keys,
                },
            )
        };

        let name = named(&key, Some("Trip"), None, &camera, &photos).unwrap();
        assert_eq!(name.decrypt(&key).unwrap(), b"Trip");

        assert!(named(&key, Some("Trip"), Some(&path.0), &camera, &photos).is_none());
        assert!(named(&key, None, None, &camera, &photos).is_none());
        assert!(named(&key, Some(""), None, &camera, &photos).is_none());

        assert!(named(&key, Some("Trip"), None, &[], &photos).is_none());
        assert!(named(&key, Some("Trip"), None, &[("Other", &path)], &photos).is_none());
        let own_path = encrypted_name(b"Camera", &key);
        assert!(named(&key, Some("Trip"), None, &[("Camera", &own_path)], &photos).is_none());

        assert!(named(&key, Some("Trip"), None, &camera, &[]).is_none());
        for other in [photo(&Key::generate()), encrypted_name(b"not a key", &key)] {
            let photos = [photo(&key), other];
            assert!(named(&key, Some("Trip"), None, &camera, &photos).is_none());
        }

        for account_key in [
            &session.recovery_key,
            &Key::from_bytes(*session.secret_key.as_bytes()),
        ] {
            let photos = [photo(account_key)];
            assert!(named(account_key, Some("Trip"), None, &camera, &photos).is_none());
        }
    }

    #[test]
    fn the_album_kek_is_derived_with_its_own_string() {
        assert_eq!(
            b64::encode(
                kdf::hkdf_sha256(
                    &Key::from_bytes(std::array::from_fn(|i| i as u8)),
                    COLLECTION_KEY_KEK
                )
                .as_bytes()
            ),
            "WLOp65Y15rIQXaq6ITLs0GkTXPmUqixl0nFJBa9lpnY="
        );
    }
}
