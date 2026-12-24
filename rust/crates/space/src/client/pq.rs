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
            _ if PQ_ONLY => return Err(Error::FriendNotReady),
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

#[cfg(test)]
mod tests {
    use super::*;
    use crate::client::test_support::test_account_ctx;
    use crate::crypto::{encrypt_secretbox_payload, generate_key, generate_keypair};

    fn access(pq: bool) -> ResolvedOwnedSpaceAccess {
        ResolvedOwnedSpaceAccess {
            space_key: generate_key(),
            key_version: 2,
            pq,
        }
    }

    fn space(root_wrapped_space_key: String, key_version: i32) -> SpaceKeyResponse {
        SpaceKeyResponse {
            space_id: "space".to_owned(),
            space_slug: "space".to_owned(),
            root_wrapped_space_key,
            public_key: String::new(),
            encrypted_secret_key: String::new(),
            pq_encrypted_secret_key: String::new(),
            encrypted_profile: String::new(),
            key_version,
        }
    }

    #[test]
    fn todays_key_is_sealed_as_today_even_for_a_friend_with_a_key_pair() {
        let (public_key, secret_key) = generate_keypair().unwrap();
        let pq_public_key = b64::encode(hpke::SecretKey::generate().public_key().as_bytes());
        let access = access(false);
        let sealed = access
            .seal_for_friend("space", &b64::encode(&public_key), &pq_public_key)
            .unwrap();
        let sealed = b64::decode(&sealed).unwrap();
        let opened = open_with_keypair(&sealed, &public_key, &secret_key).unwrap();
        assert_eq!(opened, access.space_key);
    }

    #[test]
    fn a_pq_key_is_not_sealed_for_a_friend_without_a_key_pair() {
        let (public_key, _) = generate_keypair().unwrap();
        let sealed = access(true).seal_for_friend("space", &b64::encode(&public_key), "");
        assert!(matches!(sealed, Err(Error::FriendNotReady)));
    }

    #[test]
    fn a_pq_copy_opens_only_for_that_friend_space_and_version() {
        let friend = hpke::SecretKey::generate();
        let access = access(true);
        let pq_public_key = b64::encode(friend.public_key().as_bytes());
        let sealed = access.seal_for_friend("space", "", &pq_public_key).unwrap();
        let sealed = b64::decode(&sealed).unwrap();
        let open = |secret: &hpke::SecretKey, info: &str| {
            hpke::open(&sealed, secret, info.as_bytes(), &[])
        };
        let opened = open(&friend, &friend_key_info("space", 2)).unwrap();
        assert_eq!(opened, access.space_key);
        let someone_else = hpke::SecretKey::generate();
        assert!(open(&someone_else, &friend_key_info("space", 2)).is_err());
        assert!(open(&friend, &friend_key_info("other", 2)).is_err());
        assert!(open(&friend, &friend_key_info("space", 3)).is_err());
        assert!(open(&friend, MESSAGE_KEY_INFO).is_err());
    }

    #[test]
    fn the_private_half_opens_only_with_the_root_key_that_locked_it() {
        let ctx = test_account_ctx("http://localhost");
        let secret = hpke::SecretKey::generate();
        let mut space = space(String::new(), 1);
        assert!(ctx.open_pq_secret_key(&space).unwrap().is_none());
        space.pq_encrypted_secret_key = ctx.lock_pq_secret_key(&secret).unwrap();
        let opened = ctx.open_pq_secret_key(&space).unwrap().unwrap();
        assert_eq!(opened.as_bytes(), secret.as_bytes());
        let another_account = test_account_ctx("http://localhost");
        assert!(another_account.open_pq_secret_key(&space).is_err());
    }

    #[test]
    fn an_owner_key_counts_as_pq_only_under_the_lock_for_its_own_version() {
        let ctx = test_account_ctx("http://localhost");
        let space_key = generate_key();
        let locked =
            |lock: &[u8]| b64::encode(&encrypt_secretbox_payload(lock, &space_key).unwrap());
        let todays = ctx
            .open_owner_key(&space(locked(ctx.space_root_key()), 1))
            .unwrap();
        assert!(!todays.pq);
        assert_eq!(todays.space_key, space_key);
        let lock = ctx.owner_lock(2).unwrap();
        let pq = ctx
            .open_owner_key(&space(locked(lock.as_bytes()), 2))
            .unwrap();
        assert!(pq.pq);
        assert_eq!(pq.space_key, space_key);
        assert!(
            ctx.open_owner_key(&space(locked(lock.as_bytes()), 3))
                .is_err()
        );
    }
}
