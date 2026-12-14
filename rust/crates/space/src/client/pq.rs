use std::sync::Arc;

use ente_core::{
    b64,
    crypto::{Key, hpke, kdf, secretbox},
};

use super::{AccountSpaceCtx, ResolvedOwnedSpaceAccess};
use crate::{
    crypto::{decrypt_secretbox_payload, open_with_keypair, seal_with_public_key},
    error::{Error, Result},
    transport::{SpaceActorResponse, SpaceKeyResponse},
};

// TODO(space-pq-cutoff): A month after release, remove this and the feature, keeping what true does.
pub(super) const PQ_ONLY: bool = cfg!(feature = "pq-cutoff-preview");

pub(super) const MESSAGE_KEY_INFO: &str = "ente-space-message-key";
pub(super) const REACTION_INFO: &str = "ente-space-message-reaction";

pub(super) fn friend_key_info(space_id: &str, key_version: i32) -> String {
    format!("ente-space-friend-key/{space_id}/{key_version}")
}

impl AccountSpaceCtx {
    pub(super) fn lock_pq_secret_key(&self, secret: &hpke::SecretKey) -> Result<String> {
        let lock = self.derived_lock("ente-space-pq-identity-kek")?;
        Ok(b64::encode(&secretbox::encrypt_combined(
            secret.as_bytes(),
            &lock,
        )))
    }

    pub(super) fn open_pq_secret_key(
        &self,
        space: &SpaceKeyResponse,
    ) -> Result<Option<Arc<hpke::SecretKey>>> {
        if space.pq_encrypted_secret_key.is_empty() {
            return Ok(None);
        }
        let locked = b64::decode(&space.pq_encrypted_secret_key)?;
        let lock = self.derived_lock("ente-space-pq-identity-kek")?;
        let secret = secretbox::decrypt_combined(&locked, &lock)?;
        Ok(Some(Arc::new(hpke::SecretKey::try_from_slice(&secret)?)))
    }

    fn derived_lock(&self, purpose: &str) -> Result<Key> {
        let root_key = Key::try_from_slice(self.space_root_key())?;
        Ok(kdf::hkdf_sha256(&root_key, purpose))
    }

    pub(super) fn owner_lock(&self, key_version: i32) -> Result<Key> {
        self.derived_lock(&format!("ente-space-owner-key/{key_version}"))
    }

    pub(super) fn open_owner_key(
        &self,
        space: &SpaceKeyResponse,
    ) -> Result<ResolvedOwnedSpaceAccess> {
        let locked = b64::decode(&space.root_wrapped_space_key)?;
        let pq_key = secretbox::decrypt_combined(&locked, &self.owner_lock(space.key_version)?);
        Ok(ResolvedOwnedSpaceAccess {
            pq: pq_key.is_ok(),
            space_key: pq_key
                .or_else(|_| decrypt_secretbox_payload(self.space_root_key(), &locked))?,
            key_version: space.key_version,
        })
    }

    pub(super) async fn seal_for_both(
        &self,
        space_id: &str,
        friend: &SpaceActorResponse,
        plaintext: &[u8],
        info: &str,
    ) -> Result<(String, String)> {
        self.upgrade_space_keys().await?;
        let identity = self.space_identity_for(space_id).await?;
        let (own, theirs) = match &identity.pq_secret_key {
            Some(secret) if !friend.pq_public_key.is_empty() => (
                hpke::seal(plaintext, &secret.public_key(), info.as_bytes(), &[])?,
                pq_seal(plaintext, &friend.pq_public_key, info)?,
            ),
            _ => (
                seal_with_public_key(plaintext, &identity.public_key)?,
                seal_with_public_key(plaintext, &b64::decode(&friend.public_key)?)?,
            ),
        };
        Ok((b64::encode(&own), b64::encode(&theirs)))
    }

    pub(super) async fn open_sealed(
        &self,
        space_id: &str,
        sealed: &str,
        info: &str,
    ) -> Result<Vec<u8>> {
        let identity = self.space_identity_for(space_id).await?;
        let sealed = b64::decode(sealed)?;
        match &identity.pq_secret_key {
            Some(secret) if sealed.len() > hpke::OVERHEAD => {
                Ok(hpke::open(&sealed, secret, info.as_bytes(), &[])?)
            }
            _ => open_with_keypair(&sealed, &identity.public_key, &identity.secret_key),
        }
    }
}

impl ResolvedOwnedSpaceAccess {
    pub(super) fn seal_for_friend(
        &self,
        space_id: &str,
        public_key: &str,
        pq_public_key: &str,
    ) -> Result<String> {
        let sealed = if self.pq {
            if pq_public_key.is_empty() {
                return Err(Error::FriendNotReady);
            }
            let info = friend_key_info(space_id, self.key_version);
            pq_seal(&self.space_key, pq_public_key, &info)?
        } else {
            seal_with_public_key(&self.space_key, &b64::decode(public_key)?)?
        };
        Ok(b64::encode(&sealed))
    }
}

fn pq_seal(plaintext: &[u8], public_key: &str, info: &str) -> Result<Vec<u8>> {
    let public_key = hpke::PublicKey::try_from_slice(&b64::decode(public_key)?)?;
    Ok(hpke::seal(plaintext, &public_key, info.as_bytes(), &[])?)
}
