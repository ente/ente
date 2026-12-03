use ente_collections::ShareableCollection;
use ente_core::crypto::Key;
use wasm_bindgen::prelude::*;

use crate::session::Session;

#[derive(Debug, thiserror::Error)]
#[error(transparent)]
pub struct Error(#[from] ente_collections::Error);

impl From<Error> for JsValue {
    fn from(error: Error) -> Self {
        let name = matches!(error.0, ente_collections::Error::KeyNotShareable(_))
            .then_some("CollectionKeyNotShareable");
        crate::js_error(&error, name)
    }
}

#[wasm_bindgen(js_name = collectionsOpenKey)]
pub fn open_key(
    session: &Session,
    owner_id: i64,
    encrypted_key: &str,
    key_decryption_nonce: Option<String>,
) -> Result<String, Error> {
    Ok(ente_core::b64::encode(
        ente_collections::open_collection_key(
            session.inner(),
            owner_id,
            encrypted_key,
            key_decryption_nonce.as_deref(),
        )?
        .as_bytes(),
    ))
}

fn key(collection_key: &str) -> Result<Key, Error> {
    Ok(Key::try_from_slice(
        &ente_core::b64::decode(collection_key).map_err(ente_collections::Error::from)?,
    )
    .map_err(ente_collections::Error::from)?)
}

#[wasm_bindgen(js_name = collectionsEnsureKeyShareable)]
pub fn ensure_key_shareable(
    session: &Session,
    collection_key: &str,
    encrypted_name: Option<String>,
    name_decryption_nonce: Option<String>,
) -> Result<(), Error> {
    Ok(ente_collections::ensure_collection_key_shareable(
        session.inner(),
        ShareableCollection {
            key: &key(collection_key)?,
            encrypted_name: encrypted_name.as_deref(),
            name_decryption_nonce: name_decryption_nonce.as_deref(),
        },
    )?)
}

#[wasm_bindgen(js_name = collectionsSealKeyForSelf)]
pub fn seal_key_for_self(session: &Session, collection_key: &str) -> Result<String, Error> {
    Ok(ente_collections::seal_collection_key_for_self(
        session.inner(),
        &key(collection_key)?,
    )?)
}

#[wasm_bindgen(js_name = collectionsSealKey)]
pub fn seal_key(
    session: &Session,
    collection_key: &str,
    encrypted_name: Option<String>,
    name_decryption_nonce: Option<String>,
    recipient_public_key: &str,
) -> Result<String, Error> {
    Ok(ente_collections::seal_collection_key(
        session.inner(),
        ShareableCollection {
            key: &key(collection_key)?,
            encrypted_name: encrypted_name.as_deref(),
            name_decryption_nonce: name_decryption_nonce.as_deref(),
        },
        recipient_public_key,
    )?)
}
