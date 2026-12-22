use ente_core::crypto::{self, Key, Nonce, SecretVec, secretbox};
use ente_core::{Session, b64, http};
use serde::{Deserialize, Serialize};

#[cfg(feature = "gzip")]
mod entity;
#[cfg(feature = "gzip")]
pub use entity::*;

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error(transparent)]
    Http(#[from] http::Error),
    #[error(transparent)]
    Crypto(#[from] crypto::Error),
    #[error(transparent)]
    Base64(#[from] b64::DecodeError),
    #[cfg(feature = "gzip")]
    #[error("entity data could not be decompressed: {0}")]
    Decompress(std::io::Error),
    #[cfg(feature = "gzip")]
    #[error("entity data could not be compressed: {0}")]
    Compress(std::io::Error),
    #[error("entity data is not valid UTF-8: {0}")]
    InvalidUtf8(std::str::Utf8Error),
    #[error("the account has entities of this type but no entity key")]
    MissingKey,
    #[error("user entity conflict")]
    Conflict,
    #[error("invalid entity diff: {0}")]
    InvalidDiff(&'static str),
}

pub type Result<T> = std::result::Result<T, Error>;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum EntityType {
    #[serde(rename = "location")]
    Location,
    #[serde(rename = "cgroup")]
    CGroup,
    #[serde(rename = "smart_album")]
    SmartAlbum,
    #[serde(rename = "memory")]
    Memory,
    #[serde(rename = "contact")]
    Contact,
    #[serde(rename = "library_share")]
    LibraryShare,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WrappedKey {
    pub encrypted_key: String,
    pub header: String,
}

pub struct ResolvedKey {
    pub key: Key,
    pub wrapped: WrappedKey,
}

pub async fn get_or_create_key(
    session: &Session,
    entity_type: EntityType,
    cached: Option<&WrappedKey>,
) -> Result<ResolvedKey> {
    if let Some(wrapped) = cached {
        let key = open_key(wrapped, &session.master_key)?;
        return Ok(ResolvedKey {
            key,
            wrapped: wrapped.clone(),
        });
    }
    let candidate = wrap_key(&Key::generate(), &session.master_key);
    let wrapped = ensure_key(session, entity_type, &candidate).await?;
    let key = open_key(&wrapped, &session.master_key)?;
    Ok(ResolvedKey { key, wrapped })
}

pub async fn delete(session: &Session, id: &str) -> Result<()> {
    session
        .api
        .delete("/user-entity/entity")
        .query(&[("id", id)])
        .send()
        .await?
        .error_for_code()
        .await?;
    Ok(())
}

fn wrap_key(key: &Key, master_key: &Key) -> WrappedKey {
    let encrypted = secretbox::encrypt(key.as_bytes(), master_key);
    WrappedKey {
        encrypted_key: b64::encode(&encrypted.encrypted_data),
        header: b64::encode(encrypted.nonce.as_bytes()),
    }
}

fn open_key(wrapped: &WrappedKey, master_key: &Key) -> Result<Key> {
    let encrypted_key = b64::decode(&wrapped.encrypted_key)?;
    let header = b64::decode(&wrapped.header)?;
    let plaintext = SecretVec::new(secretbox::decrypt(
        &encrypted_key,
        &Nonce::try_from_slice(&header)?,
        master_key,
    )?);
    Ok(Key::try_from_slice(&plaintext)?)
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct EntityKeyRequest<'a> {
    r#type: EntityType,
    encrypted_key: &'a str,
    header: &'a str,
}

async fn ensure_key(
    session: &Session,
    entity_type: EntityType,
    wrapped: &WrappedKey,
) -> Result<WrappedKey> {
    let request = EntityKeyRequest {
        r#type: entity_type,
        encrypted_key: &wrapped.encrypted_key,
        header: &wrapped.header,
    };
    Ok(session
        .api
        .post("/user-entity/key/ensure")
        .json(&request)
        .send()
        .await?
        .error_for_code()
        .await?
        .json()
        .await?)
}

#[cfg(test)]
mod tests {
    use ente_core::crypto::SecretKey;
    use ente_core::http::{ApiConfig, Auth};
    use mockito::{Matcher, Server};
    use serde_json::json;

    use super::*;

    pub(crate) fn test_session(origin: String, master_key: Key) -> Session {
        Session::new(
            ApiConfig {
                origin,
                client_package: Some("io.ente.photos".to_owned()),
                client_version: None,
                user_agent: Some("ente-user-entity-test".to_owned()),
                auth: Some(Auth::User("token".to_owned())),
            },
            7,
            master_key,
            Key::generate(),
            SecretKey::generate(),
            None,
        )
        .unwrap()
    }

    #[test]
    fn wraps_and_opens_entity_key() {
        let master = Key::generate();
        let entity_key = Key::generate();
        let wrapped = wrap_key(&entity_key, &master);
        let opened = open_key(&wrapped, &master).unwrap();
        assert_eq!(opened.as_bytes(), entity_key.as_bytes());
        assert!(open_key(&wrapped, &Key::generate()).is_err());
    }

    #[tokio::test]
    async fn get_or_create_key_ensures_and_returns_existing_key() {
        let mut server = Server::new_async().await;
        let master = Key::generate();
        let existing_key = Key::generate();
        let existing_wrapped = wrap_key(&existing_key, &master);

        let ensure_mock = server
            .mock("POST", "/user-entity/key/ensure")
            .match_body(Matcher::PartialJson(json!({ "type": "contact" })))
            .with_status(200)
            .with_body(
                json!({
                    "userID": 7,
                    "type": "contact",
                    "encryptedKey": existing_wrapped.encrypted_key,
                    "header": existing_wrapped.header,
                    "createdAt": 1
                })
                .to_string(),
            )
            .expect(1)
            .create_async()
            .await;

        let session = test_session(server.url(), master);
        let resolved = get_or_create_key(&session, EntityType::Contact, None)
            .await
            .unwrap();
        assert_eq!(resolved.key.as_bytes(), existing_key.as_bytes());
        assert_eq!(resolved.wrapped, existing_wrapped);

        ensure_mock.assert_async().await;
    }
}
