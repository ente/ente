pub mod client;

use ente_core::{
    Session, b64,
    crypto::{self, Key, Nonce, PublicKey, sealed, secretbox},
};
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CollectionFileRef {
    pub file_id: i64,
    pub collection_id: i64,
}

pub fn open_collection_key(
    session: &Session,
    owner_id: i64,
    encrypted_key: &str,
    key_decryption_nonce: Option<&str>,
) -> Result<Key> {
    let encrypted_key = b64::decode(encrypted_key)?;
    let key = if owner_id == session.user_id {
        let nonce = key_decryption_nonce.ok_or(Error::MissingKeyDecryptionNonce)?;
        secretbox::decrypt(
            &encrypted_key,
            &Nonce::try_from_slice(&b64::decode(nonce)?)?,
            &session.master_key,
        )?
    } else {
        sealed::open(
            &encrypted_key,
            &session.secret_key.public_key(),
            &session.secret_key,
        )?
    };
    Ok(Key::try_from_slice(&key)?)
}

#[derive(Clone, Copy)]
pub struct ShareableCollection<'a> {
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
        collection.encrypted_name.filter(|name| !name.is_empty()),
        collection
            .name_decryption_nonce
            .filter(|nonce| !nonce.is_empty()),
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
    recipient_public_key: &str,
) -> Result<String> {
    ensure_collection_key_shareable(session, collection)?;
    let recipient_public_key = PublicKey::try_from_slice(&b64::decode(recipient_public_key)?)?;
    Ok(b64::encode(&sealed::seal(
        collection.key.as_bytes(),
        &recipient_public_key,
    )?))
}

pub fn seal_collection_key_for_self(session: &Session, collection_key: &Key) -> Result<String> {
    Ok(b64::encode(&sealed::seal(
        collection_key.as_bytes(),
        &session.secret_key.public_key(),
    )?))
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
    use ente_core::{crypto::SecretKey, http::ApiConfig};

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

    #[test]
    fn opens_owned_and_shared_collection_keys() {
        let session = session();

        let owned_key = Key::generate();
        let encrypted_owned_key = secretbox::encrypt(owned_key.as_bytes(), &session.master_key);
        assert_eq!(
            open_collection_key(
                &session,
                42,
                &b64::encode(&encrypted_owned_key.encrypted_data),
                Some(&b64::encode(encrypted_owned_key.nonce.as_bytes())),
            )
            .unwrap(),
            owned_key,
        );

        let shared_key = Key::generate();
        let encrypted_shared_key =
            sealed::seal(shared_key.as_bytes(), &session.secret_key.public_key()).unwrap();
        assert_eq!(
            open_collection_key(&session, 7, &b64::encode(&encrypted_shared_key), None).unwrap(),
            shared_key,
        );

        let (name, nonce) = encrypted_name("Trip".as_bytes(), &shared_key);
        let collection = ShareableCollection {
            key: &shared_key,
            encrypted_name: Some(&name),
            name_decryption_nonce: Some(&nonce),
        };
        let sealed_key = seal_collection_key(
            &session,
            collection,
            &b64::encode(session.secret_key.public_key().as_bytes()),
        )
        .unwrap();
        assert_eq!(
            open_collection_key(&session, 7, &sealed_key, None).unwrap(),
            shared_key,
        );
        assert!(seal_collection_key(&session, collection, &b64::encode(&[0u8; 31])).is_err());

        let sealed_key = seal_collection_key_for_self(&session, &shared_key).unwrap();
        assert_eq!(
            open_collection_key(&session, 7, &sealed_key, None).unwrap(),
            shared_key,
        );
    }

    #[test]
    fn seals_only_a_key_that_opens_the_album_name() {
        let session = session();
        let recipient = b64::encode(SecretKey::generate().public_key().as_bytes());
        let key = Key::generate();
        let (name, nonce) = encrypted_name("Trip".as_bytes(), &key);
        let refused = |key: &Key, name: Option<&str>, nonce: Option<&str>| {
            matches!(
                seal_collection_key(
                    &session,
                    ShareableCollection {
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
}
