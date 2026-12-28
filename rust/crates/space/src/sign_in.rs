use ente_core::{
    Session, b64,
    crypto::{Key, Nonce, secretbox},
};
use serde::Deserialize;
use zeroize::{ZeroizeOnDrop, Zeroizing};

use crate::{AccountSpaceCtx, Result};

#[derive(ZeroizeOnDrop)]
pub struct SpaceCredential {
    pub session_token: String,
    #[zeroize(skip)]
    pub root_key: Key,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct EntityKey {
    encrypted_key: String,
    header: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct CreatedSession {
    session_token: String,
}

// Server deletes `session`'s account token on success, so it cannot be reused.
pub async fn sign_in(session: &Session) -> Result<SpaceCredential> {
    let root_key = ensure_root_key(session).await?;
    let created: CreatedSession = session
        .api
        .post("/account/space/sessions")
        .json(&serde_json::json!({
            "sessionWrapKey": b64::encode(Key::generate().as_bytes()),
        }))
        .send()
        .await?
        .error_for_status()?
        .json()
        .await?;
    Ok(SpaceCredential {
        session_token: created.session_token,
        root_key,
    })
}

impl AccountSpaceCtx {
    // Server ends every Space session for this account, despite the `/current` path.
    pub async fn end_sessions(&self) -> Result<()> {
        let response = self
            .api()
            .delete("/account/space/sessions/current")
            .send()
            .await?;
        if response.status() != 401 {
            response.error_for_status()?;
        }
        Ok(())
    }
}

async fn ensure_root_key(session: &Session) -> Result<Key> {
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
