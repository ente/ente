use ente_collections::ShareableCollection;
use ente_core::crypto::Key;
use flutter_rust_bridge::frb;

use crate::session::Session;

#[frb(non_opaque)]
pub enum CollectionsError {
    KeyNotShareable { message: String },
    Other { message: String },
}

impl From<ente_collections::Error> for CollectionsError {
    fn from(error: ente_collections::Error) -> Self {
        let message = ente_core::error::chain(&error);
        match error {
            ente_collections::Error::KeyNotShareable(_) => Self::KeyNotShareable { message },
            _ => Self::Other { message },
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

fn key(collection_key: &[u8]) -> Result<Key, CollectionsError> {
    Ok(Key::try_from_slice(collection_key).map_err(ente_collections::Error::from)?)
}

#[frb(sync)]
pub fn ensure_collection_key_shareable(
    session: &Session,
    collection_key: Vec<u8>,
    encrypted_name: Option<String>,
    name_decryption_nonce: Option<String>,
) -> Result<(), CollectionsError> {
    Ok(ente_collections::ensure_collection_key_shareable(
        session.as_ref(),
        ShareableCollection {
            key: &key(&collection_key)?,
            encrypted_name: encrypted_name.as_deref(),
            name_decryption_nonce: name_decryption_nonce.as_deref(),
        },
    )?)
}

#[frb(sync)]
pub fn seal_collection_key(
    session: &Session,
    collection_key: Vec<u8>,
    encrypted_name: Option<String>,
    name_decryption_nonce: Option<String>,
    recipient_public_key: String,
) -> Result<String, CollectionsError> {
    Ok(ente_collections::seal_collection_key(
        session.as_ref(),
        ShareableCollection {
            key: &key(&collection_key)?,
            encrypted_name: encrypted_name.as_deref(),
            name_decryption_nonce: name_decryption_nonce.as_deref(),
        },
        &recipient_public_key,
    )?)
}

#[frb(sync)]
pub fn seal_collection_key_for_self(
    session: &Session,
    collection_key: Vec<u8>,
) -> Result<String, CollectionsError> {
    Ok(ente_collections::seal_collection_key_for_self(
        session.as_ref(),
        &key(&collection_key)?,
    )?)
}
