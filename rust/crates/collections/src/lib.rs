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
    if *collection.key == session.recovery_key
        || *collection.key == Key::from_bytes(*session.secret_key.as_bytes())
    {
        return Err(Error::KeyNotShareable("it is an account key"));
    }
    let (Some(encrypted_name), Some(nonce)) = (
        present(collection.encrypted_name),
        present(collection.name_decryption_nonce),
    ) else {
        return Err(Error::KeyNotShareable("the album has no encrypted name"));
    };
    let name = b64::decode(encrypted_name)
        .ok()
        .zip(
            b64::decode(nonce)
                .ok()
                .and_then(|nonce| Nonce::try_from_slice(&nonce).ok()),
        )
        .and_then(|(name, nonce)| secretbox::decrypt(&name, &nonce, collection.key).ok())
        .ok_or(Error::KeyNotShareable(
            "it does not open the album's encrypted name",
        ))?;
    String::from_utf8(name)
        .map_err(|_| Error::KeyNotShareable("the album's encrypted name is not text"))?;
    Ok(())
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

    fn session() -> Session {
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

    fn recipient(session: &Session) -> pq::Recipient {
        pq::Recipient::new(
            &b64::encode(session.secret_key.public_key().as_bytes()),
            session
                .pq_secret_key()
                .map(|key| b64::encode(key.public_key().as_bytes()))
                .as_deref(),
        )
        .unwrap()
    }

    #[test]
    fn opens_owned_and_shared_collection_keys() {
        let session = session();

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

        let copies = seal_collection_key(&session, collection, &recipient(&session)).unwrap();
        assert!(copies.pq.is_none());
        assert_eq!(
            open_collection_key(&session, shared(&copies)).unwrap(),
            shared_key
        );

        session.set_pq_secret_key(Some(hpke::SecretKey::generate()));
        let copies = seal_collection_key(&session, collection, &recipient(&session)).unwrap();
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
        let session = session();
        let recipient = recipient(&session);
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
        for account_key in [&session.recovery_key, &secret_key] {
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
