pub use ente_collections::ShareableCollection;
use ente_core::{
    Session, b64,
    crypto::{Key, secretbox},
    http,
};
use serde::Deserialize;
use serde_json::json;
use url::{Url, form_urlencoded};

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error(transparent)]
    Collection(#[from] ente_collections::Error),
    #[error(transparent)]
    Http(#[from] http::Error),
    #[error(transparent)]
    Url(#[from] url::ParseError),
}

pub async fn create_link(
    session: &Session,
    collection: ShareableCollection<'_>,
    editor_origin: &str,
) -> Result<Url, Error> {
    #[derive(Deserialize)]
    struct Response {
        code: String,
    }

    ente_collections::ensure_collection_key_shareable(session, collection)?;
    let mut url = Url::parse(editor_origin)?.join("/app")?;
    let key = Key::generate();
    let wrapped = secretbox::encrypt(collection.key.as_bytes(), &key);
    let response: Response = session
        .api
        .post("/photobook/import")
        .json(&json!({
            "collectionID": collection.id,
            "encryptedKey": b64::encode(&wrapped.encrypted_data),
            "keyDecryptionNonce": b64::encode(wrapped.nonce.as_bytes()),
        }))
        .send()
        .await?
        .error_for_status()?
        .json()
        .await?;
    let fragment = form_urlencoded::Serializer::new(String::new())
        .append_pair("code", &response.code)
        .append_pair("key", &b64::encode(key.as_bytes()))
        .finish();
    url.set_fragment(Some(&fragment));
    Ok(url)
}
