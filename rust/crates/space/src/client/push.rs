use serde_json::json;

use ente_core::{b64, crypto::hpke, push};

use super::AccountSpaceCtx;
use crate::error::{Error, Result};

pub use ente_core::push::PushKeyPair;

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
