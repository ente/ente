pub mod backup;
pub mod code;
#[cfg(feature = "import")]
pub mod import;
pub mod record;

use ente_core::{
    Session, b64,
    crypto::{self, Key, Nonce, secretbox},
    http, otp,
};
use serde::{Deserialize, Serialize};
use serde_json::json;
use uuid::Uuid;
use zeroize::Zeroizing;

pub const PAGE_SIZE: usize = 5000;

#[derive(thiserror::Error, Debug)]
pub enum Error {
    #[error(transparent)]
    Http(#[from] http::Error),
    #[error(transparent)]
    Crypto(#[from] crypto::Error),
    #[error(transparent)]
    Otp(#[from] otp::Error),
    #[error("invalid Auth base64 encoding")]
    Base64(#[from] b64::DecodeError),
    #[error("unreadable Auth record")]
    InvalidRecord,
    #[error("invalid Auth code parameters")]
    InvalidCodeParameters,
    #[error("HOTP code generation is not supported yet")]
    UnsupportedHotp,
    #[error("invalid encrypted Auth export")]
    InvalidBackup,
    #[error("unsupported Auth export version")]
    UnsupportedVersion,
}

pub type Result<T> = std::result::Result<T, Error>;

#[derive(Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct WrappedKey {
    pub encrypted_key: String,
    pub header: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Entity {
    pub id: Uuid,
    pub created_at: i64,
    pub updated_at: i64,
    pub is_deleted: bool,
    pub encrypted_data: Option<String>,
    pub header: Option<String>,
}

pub async fn fetch_key(session: &Session) -> Result<Option<WrappedKey>> {
    Ok(http::retry(|| async {
        let response = session.api.get("/authenticator/key").send().await?;
        if response.status() == 404 {
            return Ok(None);
        }
        response.error_for_code().await?.json().await.map(Some)
    })
    .await?)
}

pub struct DiffPage {
    pub entities: Vec<Entity>,
    pub next_cursor: i64,
    pub has_more: bool,
    pub server_time: Option<i64>,
}

pub async fn create_key(session: &Session, key: &WrappedKey) -> Result<()> {
    session
        .api
        .post("/authenticator/key")
        .json(key)
        .send()
        .await?
        .error_for_code()
        .await?;
    Ok(())
}

pub async fn diff(session: &Session, since: i64) -> Result<DiffPage> {
    #[derive(Deserialize)]
    struct Response {
        diff: Vec<Entity>,
        timestamp: Option<i64>,
    }
    let response: Response = http::retry(|| async {
        session
            .api
            .get("/authenticator/entity/diff")
            .query(&[("sinceTime", since), ("limit", PAGE_SIZE as i64)])
            .send()
            .await?
            .error_for_code()
            .await?
            .json()
            .await
    })
    .await?;
    Ok(DiffPage {
        next_cursor: response
            .diff
            .last()
            .map_or(since, |entity| entity.updated_at),
        has_more: response.diff.len() == PAGE_SIZE,
        entities: response.diff,
        server_time: response.timestamp,
    })
}

pub async fn create_entity(session: &Session, encrypted_data: &str, header: &str) -> Result<Uuid> {
    #[derive(Deserialize)]
    struct Created {
        id: Uuid,
    }
    let created: Created = session
        .api
        .post("/authenticator/entity")
        .json(&json!({"encryptedData": encrypted_data, "header": header}))
        .send()
        .await?
        .error_for_code()
        .await?
        .json()
        .await?;
    Ok(created.id)
}

pub async fn update_entity(
    session: &Session,
    id: Uuid,
    encrypted_data: &str,
    header: &str,
) -> Result<()> {
    Ok(http::retry(|| async {
        session
            .api
            .put("/authenticator/entity")
            .json(&json!({"id": id, "encryptedData": encrypted_data, "header": header}))
            .send()
            .await?
            .error_for_code()
            .await
            .map(drop)
    })
    .await?)
}

pub async fn delete_entity(session: &Session, id: Uuid) -> Result<()> {
    Ok(http::retry(|| async {
        session
            .api
            .delete("/authenticator/entity")
            .query(&[("id", id)])
            .send()
            .await?
            .error_for_code()
            .await
            .map(drop)
    })
    .await?)
}

pub fn open_key(wrapped: &WrappedKey, master_key: &Key) -> Result<Key> {
    let nonce = Nonce::try_from_slice(&b64::decode(&wrapped.header)?)?;
    let plaintext = Zeroizing::new(secretbox::decrypt(
        &b64::decode(&wrapped.encrypted_key)?,
        &nonce,
        master_key,
    )?);
    Ok(Key::try_from_slice(&plaintext)?)
}
