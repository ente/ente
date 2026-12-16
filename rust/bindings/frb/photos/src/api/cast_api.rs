use ente_cast::sender::{self, PairError, ShareableCollection};
use ente_core::crypto::Key;
use ente_frb_lib::session::{Session, SessionError};
use flutter_rust_bridge::frb;

#[frb(non_opaque)]
pub struct CastSession {
    pub collection_id: i64,
    pub device_id: String,
    pub device_ip: String,
    pub device_name: Option<String>,
    pub last_used_at: i64,
}

impl From<sender::CastSession> for CastSession {
    fn from(session: sender::CastSession) -> Self {
        Self {
            collection_id: session.collection_id,
            device_id: session.device_id.to_string(),
            device_ip: session.device_ip,
            device_name: session.device_name,
            last_used_at: session.last_used_at,
        }
    }
}

#[frb(non_opaque)]
pub enum CastPairError {
    DeviceNotFound,
    IpMismatch,
    Other { message: String },
}

impl From<PairError> for CastPairError {
    fn from(error: PairError) -> Self {
        match error {
            PairError::DeviceNotFound => Self::DeviceNotFound,
            PairError::IpMismatch => Self::IpMismatch,
            _ => Self::Other {
                message: ente_core::error::chain(&error),
            },
        }
    }
}

pub async fn pair_cast(
    session: &Session,
    code: String,
    collection_id: i64,
    collection_key: Vec<u8>,
    encrypted_name: Option<String>,
    name_decryption_nonce: Option<String>,
) -> Result<Option<String>, CastPairError> {
    let key = Key::try_from_slice(&collection_key).map_err(|e| CastPairError::Other {
        message: e.to_string(),
    })?;
    Ok(sender::pair(
        session.as_ref(),
        &code,
        ShareableCollection {
            id: collection_id,
            key: &key,
            encrypted_name: encrypted_name.as_deref(),
            name_decryption_nonce: name_decryption_nonce.as_deref(),
        },
    )
    .await?
    .map(|id| id.to_string()))
}

pub async fn list_cast_sessions(session: &Session) -> Result<Vec<CastSession>, SessionError> {
    Ok(sender::list(session.as_ref())
        .await?
        .into_iter()
        .map(Into::into)
        .collect())
}

pub async fn revoke_cast_session(session: &Session, device_id: String) -> Result<(), SessionError> {
    Ok(sender::revoke(session.as_ref(), device_id.parse()?).await?)
}

pub async fn revoke_all_cast_sessions(session: &Session) -> Result<(), SessionError> {
    Ok(sender::revoke_all(session.as_ref()).await?)
}
