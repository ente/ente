use ente_core::{crypto::Key, pq};
use flutter_rust_bridge::frb;

use crate::session::Session;

#[frb(non_opaque)]
pub enum LockerError {
    Other { message: String },
}

impl From<ente_locker::Error> for LockerError {
    fn from(error: ente_locker::Error) -> Self {
        Self::Other {
            message: ente_core::error::chain(&error),
        }
    }
}

#[frb(non_opaque)]
pub struct PreparedFileLink {
    pub fragment: String,
    pub encrypted_file_key: String,
    pub encrypted_file_key_nonce: String,
    pub kdf_nonce: String,
    pub kdf_mem_limit: u64,
    pub kdf_ops_limit: u32,
    pub encrypted_share_key: Option<String>,
    pub pq_encrypted_share_key: Option<String>,
}

pub fn prepare_file_link(
    session: &Session,
    file_id: i64,
    file_key: Vec<u8>,
) -> Result<PreparedFileLink, LockerError> {
    let file_key = Key::try_from_slice(&file_key).map_err(ente_locker::Error::from)?;
    let (fragment, payload) = ente_locker::prepare_file_link_payload(&file_key)?;
    let sealed = ente_locker::seal_file_link_secret(session.as_ref(), file_id, &fragment)?;
    Ok(PreparedFileLink {
        fragment,
        encrypted_file_key: payload.encrypted_file_key,
        encrypted_file_key_nonce: payload.encrypted_file_key_nonce,
        kdf_nonce: payload.kdf_nonce,
        kdf_mem_limit: payload.kdf_mem_limit,
        kdf_ops_limit: payload.kdf_ops_limit,
        encrypted_share_key: sealed.classical,
        pq_encrypted_share_key: sealed.pq,
    })
}

pub fn open_file_link_secret(
    session: &Session,
    file_id: i64,
    encrypted_share_key: Option<String>,
    pq_encrypted_share_key: Option<String>,
    pq_wrapped_encrypted_share_key: Option<String>,
) -> Result<String, LockerError> {
    ente_locker::open_file_link_secret(
        session.as_ref(),
        file_id,
        pq::SealedCopy {
            classical: encrypted_share_key.as_deref(),
            pq: pq_encrypted_share_key.as_deref(),
            pq_wrapped: pq_wrapped_encrypted_share_key.as_deref(),
        },
    )
    .map_err(Into::into)
}
