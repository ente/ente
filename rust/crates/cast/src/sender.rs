pub use ente_collections::ShareableCollection;
use ente_core::{Session, b64, http};
use serde::Deserialize;
use serde_json::json;
use thiserror::Error;
use uuid::Uuid;

#[derive(Debug, Error)]
pub enum PairError {
    #[error("Cast device not found")]
    DeviceNotFound,
    #[error("Cast device IP mismatch")]
    IpMismatch,
    #[error(transparent)]
    Http(#[from] http::Error),
    #[error(transparent)]
    Collection(#[from] ente_collections::Error),
    #[error(transparent)]
    Payload(#[from] crate::Error),
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CastSession {
    #[serde(rename = "collectionID")]
    pub collection_id: i64,
    #[serde(rename = "deviceID")]
    pub device_id: Uuid,
    #[serde(rename = "deviceIP")]
    pub device_ip: String,
    pub device_name: Option<String>,
    pub last_used_at: i64,
}

pub async fn pair(
    session: &Session,
    code: &str,
    collection: ShareableCollection<'_>,
) -> Result<Option<Uuid>, PairError> {
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct Device {
        public_key: String,
        pq_public_key: Option<String>,
    }

    #[derive(Deserialize)]
    struct Paired {
        #[serde(rename = "deviceID")]
        device_id: Option<String>,
    }

    if code.len() != 6 || !code.bytes().all(|c| c.is_ascii_alphanumeric()) {
        return Err(PairError::DeviceNotFound);
    }
    ente_collections::ensure_collection_key_shareable(session, collection)?;
    let response = session
        .api
        .get(&format!("/cast/device-info/{code}"))
        .send()
        .await?;
    let device: Device = match response.status() {
        404 => return Err(PairError::DeviceNotFound),
        403 => return Err(PairError::IpMismatch),
        _ => response.error_for_code().await?.json().await?,
    };
    let payload = crate::prepare_payload(
        &device.public_key,
        device.pq_public_key.as_deref(),
        collection.id,
        &b64::encode(collection.key.as_bytes()),
    )?;
    let paired: Paired = session
        .api
        .post("/cast/cast-data")
        .json(&json!({
            "deviceCode": code,
            "encPayload": payload.encrypted_payload,
            "collectionID": collection.id,
            "castToken": payload.cast_token,
        }))
        .send()
        .await?
        .error_for_code()
        .await?
        .json()
        .await?;
    Ok(paired.device_id.and_then(|id| id.parse().ok()))
}

pub async fn list(session: &Session) -> Result<Vec<CastSession>, http::Error> {
    #[derive(Deserialize)]
    struct Response {
        devices: Vec<CastSession>,
    }

    let response: Response = session
        .api
        .get("/cast/device-info")
        .send()
        .await?
        .error_for_code()
        .await?
        .json()
        .await?;
    Ok(response.devices)
}

pub async fn revoke(session: &Session, device_id: Uuid) -> Result<(), http::Error> {
    session
        .api
        .delete(&format!("/cast/device-info/{device_id}"))
        .send()
        .await?
        .error_for_code()
        .await?;
    Ok(())
}

pub async fn revoke_all(session: &Session) -> Result<(), http::Error> {
    session
        .api
        .delete("/cast/revoke-all-tokens")
        .send()
        .await?
        .error_for_code()
        .await?;
    Ok(())
}
