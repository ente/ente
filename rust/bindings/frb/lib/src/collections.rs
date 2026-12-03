use ente_core::crypto::Key;
use flutter_rust_bridge::frb;

use crate::session::Session;

#[frb(non_opaque)]
pub enum CollectionsError {
    Other { message: String },
}

impl From<ente_collections::Error> for CollectionsError {
    fn from(error: ente_collections::Error) -> Self {
        Self::Other {
            message: ente_core::error::chain(&error),
        }
    }
}

#[frb(sync)]
pub fn open_collection_key(
    session: &Session,
    owner_id: i64,
    encrypted_key: String,
    key_decryption_nonce: Option<String>,
) -> Result<Vec<u8>, CollectionsError> {
    Ok(ente_collections::open_collection_key(
        session.as_ref(),
        owner_id,
        &encrypted_key,
        key_decryption_nonce.as_deref(),
    )?
    .as_bytes()
    .to_vec())
}

#[frb(sync)]
pub fn seal_collection_key(
    collection_key: Vec<u8>,
    recipient_public_key: String,
) -> Result<String, CollectionsError> {
    let collection_key =
        Key::try_from_slice(&collection_key).map_err(ente_collections::Error::from)?;
    Ok(ente_collections::seal_collection_key(
        &collection_key,
        &recipient_public_key,
    )?)
}
