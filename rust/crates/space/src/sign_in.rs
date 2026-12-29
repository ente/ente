use ente_core::{
    Session, b64,
    crypto::{Key, Nonce, secretbox},
};
use serde::Deserialize;
use zeroize::Zeroizing;

use crate::Result;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct EntityKey {
    encrypted_key: String,
    header: String,
}

pub async fn ensure_root_key(session: &Session) -> Result<Key> {
    let candidate = secretbox::encrypt_combined(Key::generate().as_bytes(), &session.master_key);
    let (header, encrypted_key) = candidate.split_at(Nonce::BYTES);
    let ensured: EntityKey = session
        .api
        .post("/user-entity/key/ensure")
        .json(&serde_json::json!({
            "type": "space",
            "encryptedKey": b64::encode(encrypted_key),
            "header": b64::encode(header),
        }))
        .send()
        .await?
        .error_for_status()?
        .json()
        .await?;
    let mut stored = b64::decode(&ensured.header)?;
    stored.extend_from_slice(&b64::decode(&ensured.encrypted_key)?);
    let root_key = Zeroizing::new(secretbox::decrypt_combined(&stored, &session.master_key)?);
    Ok(Key::try_from_slice(&root_key)?)
}
