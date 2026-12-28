use ente_collections::ShareableCollection;
use ente_core::{crypto::Key, pq};
use serde::{Deserialize, Serialize};
use serde_wasm_bindgen as swb;
use tsify::{Ts, Tsify};
use wasm_bindgen::prelude::*;

use crate::session::Session;

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error(transparent)]
    Collections(#[from] ente_collections::Error),
    #[error(transparent)]
    Input(#[from] tsify::Error),
    #[error(transparent)]
    Serde(#[from] swb::Error),
}

impl From<ente_core::crypto::Error> for Error {
    fn from(error: ente_core::crypto::Error) -> Self {
        Self::Collections(error.into())
    }
}

impl From<Error> for JsValue {
    fn from(error: Error) -> Self {
        let name = matches!(
            error,
            Error::Collections(ente_collections::Error::KeyNotShareable(_))
        )
        .then_some("CollectionKeyNotShareable");
        crate::js_error(&error, name)
    }
}

#[derive(Deserialize, Tsify)]
#[serde(rename_all = "camelCase")]
pub struct StoredCollectionKey {
    #[serde(rename = "collectionID")]
    collection_id: i64,
    #[serde(rename = "ownerID")]
    owner_id: i64,
    #[tsify(optional)]
    encrypted_key: Option<String>,
    #[tsify(optional)]
    key_decryption_nonce: Option<String>,
    #[tsify(optional)]
    kek_encrypted_key: Option<String>,
    #[tsify(optional)]
    kek_key_decryption_nonce: Option<String>,
    #[tsify(optional)]
    pq_encrypted_key: Option<String>,
    #[tsify(optional)]
    pq_wrapped_encrypted_key: Option<String>,
}

#[wasm_bindgen(js_name = collectionsOpenKey)]
pub fn open_key(session: &Session, stored: Ts<StoredCollectionKey>) -> Result<String, Error> {
    let stored = stored.to_rust()?;
    Ok(ente_core::b64::encode(
        ente_collections::open_collection_key(
            session.inner(),
            ente_collections::StoredCollectionKey {
                collection_id: stored.collection_id,
                owner_id: stored.owner_id,
                encrypted_key: stored.encrypted_key.as_deref(),
                key_decryption_nonce: stored.key_decryption_nonce.as_deref(),
                kek_encrypted_key: stored.kek_encrypted_key.as_deref(),
                kek_key_decryption_nonce: stored.kek_key_decryption_nonce.as_deref(),
                pq_encrypted_key: stored.pq_encrypted_key.as_deref(),
                pq_wrapped_encrypted_key: stored.pq_wrapped_encrypted_key.as_deref(),
            },
        )?
        .as_bytes(),
    ))
}

fn key(collection_key: &str) -> Result<Key, Error> {
    Ok(Key::try_from_slice(
        &ente_core::b64::decode(collection_key).map_err(ente_collections::Error::from)?,
    )?)
}

#[cfg(feature = "photobook-import")]
#[wasm_bindgen(js_name = createPhotobookImportLink)]
pub async fn create_photobook_import_link(
    session: &Session,
    collection_id: i64,
    collection_key: &str,
    encrypted_name: Option<String>,
    name_decryption_nonce: Option<String>,
    editor_origin: &str,
) -> Result<String, JsValue> {
    use ente_photobook::import;
    let url = import::create_link(
        session.inner(),
        ShareableCollection {
            id: collection_id,
            key: &key(collection_key)?,
            encrypted_name: encrypted_name.as_deref(),
            name_decryption_nonce: name_decryption_nonce.as_deref(),
        },
        editor_origin,
    )
    .await
    .map_err(|err| match err {
        import::Error::Collection(error) => JsValue::from(Error::Collections(error)),
        other => crate::js_error(&other, None),
    })?;
    Ok(url.into())
}

#[derive(Serialize, Tsify)]
#[serde(rename_all = "camelCase")]
pub struct LockedCollectionKey {
    encrypted_key: String,
    key_decryption_nonce: String,
    kek_encrypted_key: String,
    kek_key_decryption_nonce: String,
}

#[wasm_bindgen(js_name = collectionsLockKey)]
pub fn lock_key(
    session: &Session,
    collection_key: &str,
) -> Result<<LockedCollectionKey as Tsify>::JsType, Error> {
    let locked = ente_collections::lock_collection_key(session.inner(), &key(collection_key)?)?;
    Ok(LockedCollectionKey {
        encrypted_key: locked.encrypted_key,
        key_decryption_nonce: locked.key_decryption_nonce,
        kek_encrypted_key: locked.kek_encrypted_key,
        kek_key_decryption_nonce: locked.kek_key_decryption_nonce,
    }
    .into_js()?)
}

#[wasm_bindgen(js_name = collectionsEnsureKeyShareable)]
pub fn ensure_key_shareable(
    session: &Session,
    collection_id: i64,
    collection_key: &str,
    encrypted_name: Option<String>,
    name_decryption_nonce: Option<String>,
) -> Result<(), Error> {
    Ok(ente_collections::ensure_collection_key_shareable(
        session.inner(),
        ShareableCollection {
            id: collection_id,
            key: &key(collection_key)?,
            encrypted_name: encrypted_name.as_deref(),
            name_decryption_nonce: name_decryption_nonce.as_deref(),
        },
    )?)
}

#[derive(Serialize, Tsify)]
#[serde(rename_all = "camelCase")]
pub struct SealedCollectionKey {
    #[tsify(optional)]
    encrypted_key: Option<String>,
    #[tsify(optional)]
    pq_encrypted_key: Option<String>,
}

fn sealed(sealed: pq::SealedCopies) -> Result<<SealedCollectionKey as Tsify>::JsType, Error> {
    Ok(SealedCollectionKey {
        encrypted_key: sealed.classical,
        pq_encrypted_key: sealed.pq,
    }
    .into_js()?)
}

#[wasm_bindgen(js_name = collectionsSealKeyForSelf)]
pub fn seal_key_for_self(
    session: &Session,
    collection_id: i64,
    collection_key: &str,
) -> Result<<SealedCollectionKey as Tsify>::JsType, Error> {
    sealed(ente_collections::seal_collection_key_for_self(
        session.inner(),
        collection_id,
        &key(collection_key)?,
    )?)
}

#[wasm_bindgen(js_name = collectionsSealKey)]
pub fn seal_key(
    session: &Session,
    collection_id: i64,
    collection_key: &str,
    encrypted_name: Option<String>,
    name_decryption_nonce: Option<String>,
    recipient_public_key: &str,
    recipient_pq_public_key: Option<String>,
) -> Result<<SealedCollectionKey as Tsify>::JsType, Error> {
    sealed(ente_collections::seal_collection_key(
        session.inner(),
        ShareableCollection {
            id: collection_id,
            key: &key(collection_key)?,
            encrypted_name: encrypted_name.as_deref(),
            name_decryption_nonce: name_decryption_nonce.as_deref(),
        },
        &pq::Recipient::new(recipient_public_key, recipient_pq_public_key.as_deref())?,
    )?)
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

#[cfg(feature = "collections-review")]
#[derive(Serialize, Tsify)]
#[serde(rename_all = "camelCase")]
pub struct DecryptedPendingShare {
    #[serde(rename = "collectionID")]
    collection_id: i64,
    album_name: String,
    is_favorites: bool,
    owner_email: Option<String>,
    #[serde(rename = "inviterID")]
    inviter_id: i64,
    inviter_email: String,
}

#[cfg(feature = "collections-review")]
#[wasm_bindgen(js_name = collectionsDecryptPendingShare)]
pub fn decrypt_pending_share(
    session: &Session,
    #[wasm_bindgen(unchecked_param_type = "unknown")] share: JsValue,
) -> Result<<DecryptedPendingShare as Tsify>::JsType, Error> {
    let share =
        ente_collections::client::decrypt_pending_share(session.inner(), swb::from_value(share)?)?;
    Ok(DecryptedPendingShare {
        collection_id: share.collection_id,
        album_name: share.album_name,
        is_favorites: share.is_favorites,
        owner_email: share.owner_email,
        inviter_id: share.inviter_id,
        inviter_email: share.inviter_email,
    }
    .into_js()?)
}

#[cfg(feature = "collections-review")]
#[wasm_bindgen(js_name = collectionsRespondToShareRequest)]
pub async fn respond_to_collection_share_request(
    session: &Session,
    inviter_user_id: i64,
    collection_id: i64,
    accept: bool,
    auto_accept_future: bool,
) -> Result<(), Error> {
    use ente_collections::client::ShareDecision;

    let decision = if accept {
        ShareDecision::Accept { auto_accept_future }
    } else {
        ShareDecision::Decline
    };
    Ok(
        ente_collections::client::respond_to_collection_share_request(
            session.inner(),
            inviter_user_id,
            collection_id,
            decision,
        )
        .await?,
    )
}
