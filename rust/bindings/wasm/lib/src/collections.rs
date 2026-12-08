use wasm_bindgen::prelude::*;

use crate::session::Session;

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error(transparent)]
    Collections(#[from] ente_collections::Error),
    #[cfg(feature = "collections-review")]
    #[error(transparent)]
    Serde(#[from] serde_wasm_bindgen::Error),
}

impl From<Error> for JsValue {
    fn from(error: Error) -> Self {
        crate::js_error(&error, None)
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

#[cfg(feature = "collections-review")]
#[wasm_bindgen(js_name = collectionsPendingFiles, unchecked_return_type = "unknown[]")]
pub async fn pending_files(session: &Session, collection_id: i64) -> Result<JsValue, Error> {
    use serde::Serialize;

    let files = ente_collections::client::pending_files(session.inner(), collection_id).await?;
    Ok(files.serialize(&serde_wasm_bindgen::Serializer::json_compatible())?)
}

#[cfg(feature = "collections-review")]
#[wasm_bindgen(js_name = collectionsReviewPendingFiles)]
pub async fn review_pending_files(
    session: &Session,
    collection_id: i64,
    approve: bool,
    file_ids: Vec<i64>,
) -> Result<(), Error> {
    use ente_collections::client::Review;

    let review = if approve {
        Review::Approve
    } else {
        Review::Reject
    };
    Ok(ente_collections::client::review_pending_files(
        session.inner(),
        collection_id,
        review,
        &file_ids,
    )
    .await?)
}
