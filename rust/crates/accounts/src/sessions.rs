use ente_core::{
    Session, b64,
    crypto::{Key, Nonce, PublicKey, SecretKey, SecretVec, secretbox::EncryptedBox},
    http::ApiConfig,
    pq,
};
use serde::{Deserialize, Deserializer};
use zeroize::Zeroize;

use crate::{Error, KeyAttributes, Result};

pub struct SessionKeyAttributes {
    pub public_key: String,
    pub encrypted_secret_key: String,
    pub secret_key_decryption_nonce: String,
    pub recovery_key_encrypted_with_master_key: String,
    pub recovery_key_decryption_nonce: String,
    pub pq_key_attributes: Option<pq::KeyAttributes>,
}

impl TryFrom<KeyAttributes> for SessionKeyAttributes {
    type Error = Error;

    fn try_from(attributes: KeyAttributes) -> Result<Self> {
        Ok(Self {
            public_key: attributes.public_key,
            encrypted_secret_key: attributes.encrypted_secret_key,
            secret_key_decryption_nonce: attributes.secret_key_decryption_nonce,
            recovery_key_encrypted_with_master_key: attributes
                .recovery_key_encrypted_with_master_key
                .ok_or(Error::MissingField(
                    "recovery_key_encrypted_with_master_key",
                ))?,
            recovery_key_decryption_nonce: attributes
                .recovery_key_decryption_nonce
                .ok_or(Error::MissingField("recovery_key_decryption_nonce"))?,
            pq_key_attributes: attributes.pq_key_attributes,
        })
    }
}

pub fn open(
    config: ApiConfig,
    user_id: i64,
    master_key: Key,
    attributes: &SessionKeyAttributes,
) -> Result<Session> {
    let recovery_key = decode_box(
        &attributes.recovery_key_encrypted_with_master_key,
        &attributes.recovery_key_decryption_nonce,
    )?
    .decrypt(&master_key)?;
    let recovery_key = Key::try_from(SecretVec::new(recovery_key))?;
    let secret_key = SecretKey::open(
        &decode_box(
            &attributes.encrypted_secret_key,
            &attributes.secret_key_decryption_nonce,
        )?,
        &master_key,
        &PublicKey::try_from_slice(&b64::decode(&attributes.public_key)?)?,
    )?;
    let pq_secret_key = attributes
        .pq_key_attributes
        .as_ref()
        .map(|attributes| attributes.unlock(&master_key))
        .transpose()?;
    Ok(Session::new(
        config,
        user_id,
        master_key,
        recovery_key,
        secret_key,
        pq_secret_key,
    )?)
}

fn decode_box(data: &str, nonce: &str) -> Result<EncryptedBox> {
    Ok(EncryptedBox {
        encrypted_data: b64::decode(data)?,
        nonce: Nonce::try_from_slice(&b64::decode(nonce)?)?,
    })
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ActiveSession {
    #[serde(rename = "token", deserialize_with = "hashed_id")]
    pub id: String,
    pub is_current: bool,
    #[serde(rename = "creationTime")]
    pub created_at: i64,
    #[serde(rename = "lastUsedTime")]
    pub last_used_at: i64,
    pub ip: String,
    #[serde(rename = "ua")]
    pub user_agent: String,
    #[serde(rename = "prettyUA")]
    pub pretty_user_agent: String,
}

fn hashed_id<'de, D: Deserializer<'de>>(deserializer: D) -> std::result::Result<String, D::Error> {
    let mut id = String::deserialize(deserializer)?;
    if !id.starts_with("th:") {
        id.zeroize();
    }
    Ok(id)
}

pub async fn list(session: &Session) -> Result<Vec<ActiveSession>> {
    #[derive(Deserialize)]
    struct Response {
        sessions: Vec<ActiveSession>,
    }

    let response: Response = session
        .api
        .get("/users/sessions")
        .send()
        .await?
        .error_for_code()
        .await?
        .json()
        .await?;
    if response.sessions.iter().any(|s| !s.id.starts_with("th:")) {
        return Err(Error::SessionIdsUnsupported);
    }
    Ok(response.sessions)
}

pub async fn revoke(session: &Session, id: &str) -> Result<()> {
    session
        .api
        .delete("/users/session")
        .query(&[("token", id)])
        .send()
        .await?
        .error_for_code()
        .await?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use ente_core::{
        crypto::{Key, SecretKey},
        http::{ApiConfig, Auth},
    };
    use mockito::Server;
    use serde_json::json;

    use super::*;

    #[tokio::test]
    async fn raw_tokens_fail_the_list_without_being_kept() {
        let mut server = Server::new_async().await;
        let entry = |token: &str| {
            json!({"token": token, "isCurrent": false, "creationTime": 1, "lastUsedTime": 2,
                "ip": "203.0.113.7", "ua": "ente-cli", "prettyUA": "Other, Other"})
        };
        let listed = server
            .mock("GET", "/users/sessions")
            .with_body(
                json!({"sessions": [entry("th:hash"), entry("raw-bearer-token")]}).to_string(),
            )
            .create_async()
            .await;
        let session = Session::new(
            ApiConfig {
                auth: Some(Auth::User("token".into())),
                ..ApiConfig::new(server.url())
            },
            1,
            Key::try_from_slice(&[0; 32]).unwrap(),
            Key::try_from_slice(&[0; 32]).unwrap(),
            SecretKey::try_from_slice(&[0; 32]).unwrap(),
            None,
        )
        .unwrap();

        let error = list(&session).await.unwrap_err();
        assert!(matches!(error, Error::SessionIdsUnsupported), "{error:?}");
        for output in [error.to_string(), format!("{error:?}")] {
            assert!(!output.contains("raw-bearer-token"), "{output}");
        }
        listed.assert_async().await;
    }
}
