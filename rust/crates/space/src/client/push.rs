use serde_json::json;

use ente_core::{
    b64,
    crypto::hpke,
    push::{self, PushApp},
};

use super::AccountSpaceCtx;
use crate::error::{Error, Result};

pub use ente_core::push::{MAX_CIPHERTEXT_BYTES as MAX_PUSH_CIPHERTEXT_BYTES, PushKeyPair};

pub const SPACE_NATIVE_PUSH_INFO: &[u8] = PushApp::Space.info();
pub const MAX_PUSH_TOKEN_BYTES: usize = 4096;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PushPlatform {
    Ios,
    Android,
}

impl PushPlatform {
    pub fn as_str(&self) -> &'static str {
        match self {
            Self::Ios => "ios",
            Self::Android => "android",
        }
    }
}

pub fn generate_push_key() -> PushKeyPair {
    push::generate_key()
}

pub fn decrypt_space_notification(ciphertext: &[u8], private_key: &[u8]) -> Result<Vec<u8>> {
    push::open(ciphertext, private_key, PushApp::Space)
        .map_err(|_| Error::InvalidInput("invalid notification payload".into()))
}

impl AccountSpaceCtx {
    pub async fn register_push_token(
        &self,
        fcm_token: &str,
        platform: PushPlatform,
        public_key: &[u8],
    ) -> Result<()> {
        let fcm_token = fcm_token.trim();
        if fcm_token.is_empty()
            || fcm_token.len() > MAX_PUSH_TOKEN_BYTES
            || fcm_token.chars().any(char::is_whitespace)
        {
            return Err(Error::InvalidInput("invalid fcmToken".into()));
        }
        hpke::PublicKey::try_from_slice(public_key)
            .map_err(|_| Error::InvalidInput("invalid notification public key".into()))?;
        self.api()
            .post("/push/token")
            .json(&json!({
                "fcmToken": fcm_token,
                "platform": platform.as_str(),
                "notificationKey": b64::encode(public_key),
            }))
            .send()
            .await?
            .error_for_status()
            .map_err(super::map_session_error)?;
        Ok(())
    }

    pub async fn unregister_push_token(&self) -> Result<()> {
        self.api()
            .delete("/push/token")
            .send()
            .await?
            .error_for_status()
            .map_err(super::map_session_error)?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::client::test_support::test_account_ctx;
    use mockito::Matcher;

    #[test]
    fn key_generation_and_round_trip() {
        let pair = generate_push_key();
        let private_key = pair.secret_key.as_bytes();
        let public_key = pair.public_key.as_bytes();
        assert_eq!(private_key.len(), hpke::SecretKey::BYTES);
        assert_eq!(public_key.len(), hpke::PublicKey::BYTES);

        let plaintext = b"{\"v\":1,\"kind\":\"poke_sent\",\"actorSpaceId\":\"space_a\"}";
        let sealed = hpke::seal(plaintext, &pair.public_key, b"ente-space-push-v1", &[]).unwrap();

        let opened = decrypt_space_notification(&sealed, private_key).unwrap();
        assert_eq!(opened, plaintext);

        let wrong_info = hpke::seal(plaintext, &pair.public_key, b"ente-push", &[]).unwrap();
        assert!(decrypt_space_notification(&wrong_info, private_key).is_err());

        let other = generate_push_key();
        assert!(decrypt_space_notification(&sealed, other.secret_key.as_bytes()).is_err());
        assert!(decrypt_space_notification(&sealed, &[0u8; 31]).is_err());
        assert!(decrypt_space_notification(&sealed[..hpke::OVERHEAD], private_key).is_err());
        assert!(
            decrypt_space_notification(&vec![0u8; MAX_PUSH_CIPHERTEXT_BYTES + 1], private_key)
                .is_err()
        );
    }

    #[tokio::test]
    async fn register_and_unregister_push_token() {
        let mut server = mockito::Server::new_async().await;
        let ctx = test_account_ctx(&server.url());
        let pair = generate_push_key();
        let public_key = pair.public_key.as_bytes();

        let expected_body = json!({
            "fcmToken": "fcm-tok-1",
            "platform": "android",
            "notificationKey": b64::encode(public_key),
        });
        let register = server
            .mock("POST", "/push/token")
            .match_body(Matcher::Json(expected_body))
            .with_status(200)
            .with_body("{}")
            .create_async()
            .await;

        ctx.register_push_token("  fcm-tok-1  ", PushPlatform::Android, public_key)
            .await
            .unwrap();
        register.assert_async().await;

        // Invalid local inputs fail without hitting the server.
        let oversized = "a".repeat(MAX_PUSH_TOKEN_BYTES + 1);
        for bad_token in ["   ", "bad token", oversized.as_str()] {
            assert!(matches!(
                ctx.register_push_token(bad_token, PushPlatform::Ios, public_key)
                    .await,
                Err(Error::InvalidInput(_))
            ));
        }
        assert!(matches!(
            ctx.register_push_token("fcm-tok-1", PushPlatform::Ios, &[0u8; 16])
                .await,
            Err(Error::InvalidInput(_))
        ));

        let unauthorized = server
            .mock("POST", "/push/token")
            .with_status(401)
            .create_async()
            .await;
        assert!(matches!(
            ctx.register_push_token("fcm-tok-2", PushPlatform::Ios, public_key)
                .await,
            Err(Error::SessionUnauthorized)
        ));
        unauthorized.assert_async().await;

        let unregister = server
            .mock("DELETE", "/push/token")
            .with_status(200)
            .with_body("{}")
            .create_async()
            .await;
        ctx.unregister_push_token().await.unwrap();
        unregister.assert_async().await;
    }
}
