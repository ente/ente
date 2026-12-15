use ente_core::{b64, crypto::hpke};

use super::{AccountSpaceCtx, cache_lock, pq::PQ_ONLY};
use crate::{error::Result, transport::SpaceKeyResponse};

impl AccountSpaceCtx {
    pub async fn upgrade_space_keys(&self) -> Result<()> {
        for mut space in self.list_owned_spaces().await? {
            if space.pq_encrypted_secret_key.is_empty() {
                self.open_owner_key(&space)?;
                space = self.add_pq_key(&space.space_id).await?;
            }
            if PQ_ONLY && !self.open_owner_key(&space)?.pq {
                self.rotate_space_key(&space.space_id, None).await?;
                if let Err(error) = self.send_key_to_friends(&space.space_id).await {
                    log::warn!("Could not send the new Space key to friends: {error}");
                }
            }
        }
        Ok(())
    }

    async fn add_pq_key(&self, space_id: &str) -> Result<SpaceKeyResponse> {
        let secret = hpke::SecretKey::generate();
        let space: SpaceKeyResponse = self
            .api()
            .put(&format!("/spaces/{space_id}/pq-key"))
            .json(&serde_json::json!({
                "pqPublicKey": b64::encode(secret.public_key().as_bytes()),
                "pqEncryptedSecretKey": self.lock_pq_secret_key(&secret)?,
            }))
            .send()
            .await?
            .error_for_status()?
            .json()
            .await?;
        self.cache_created_owned_space(space.clone())?;
        cache_lock(&self.space_identity_cache, "space identity")?.clear();
        self.clear_friend_share_cache()?;
        Ok(space)
    }
}
