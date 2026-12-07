use ente_core::{Session, b64, crypto::hpke, pq::KeyAttributes};

use crate::{Result, auth};

pub async fn request_pq_key(session: &Session) -> Result<Option<KeyAttributes>> {
    let candidate = KeyAttributes::lock(&hpke::SecretKey::generate(), &session.master_key);
    let response = session
        .api
        .put("/users/pq-key")
        .json(&candidate)
        .send()
        .await?;
    match response.error_for_code().await {
        Err(error) if error.status_code() == Some(404) => Ok(None),
        response => {
            let stored: KeyAttributes = response?.json().await?;
            stored.unlock(&session.master_key)?;
            Ok(Some(stored))
        }
    }
}

pub fn verification_id(public_key: &str, pq_public_key: Option<&str>) -> Result<String> {
    ente_core::pq::Recipient::new(public_key, pq_public_key)?;
    let mut keys = b64::decode(public_key)?;
    keys.extend(b64::decode(pq_public_key.unwrap_or_default())?);
    auth::verification_id(&keys)
}

pub fn own_verification_id(session: &Session) -> Result<String> {
    let mut keys = session.secret_key.public_key().as_bytes().to_vec();
    if let Some(key) = session.pq_secret_key() {
        keys.extend_from_slice(key.public_key().as_bytes());
    }
    auth::verification_id(&keys)
}

#[cfg(test)]
mod tests {
    use ente_core::{
        crypto::{Key, SecretKey},
        http::ApiConfig,
    };

    use super::*;

    fn session(origin: String, pq_secret_key: Option<hpke::SecretKey>) -> Session {
        Session::new(
            ApiConfig {
                origin,
                client_package: None,
                client_version: None,
                user_agent: None,
                auth: None,
            },
            1,
            Key::generate(),
            Key::generate(),
            SecretKey::generate(),
            pq_secret_key,
        )
        .unwrap()
    }

    #[tokio::test]
    async fn an_old_museum_has_no_pq_key() {
        let mut server = mockito::Server::new_async().await;
        let mock = server
            .mock("PUT", "/users/pq-key")
            .with_status(404)
            .create_async()
            .await;
        let session = session(server.url(), None);

        assert_eq!(request_pq_key(&session).await.unwrap(), None);
        mock.assert_async().await;
    }

    #[tokio::test]
    async fn an_ended_session_is_an_error() {
        let mut server = mockito::Server::new_async().await;
        server
            .mock("PUT", "/users/pq-key")
            .with_status(401)
            .create_async()
            .await;
        let session = session(server.url(), None);

        assert!(matches!(
            request_pq_key(&session).await,
            Err(crate::Error::Http(error)) if error.status_code() == Some(401)
        ));
    }

    #[tokio::test]
    async fn a_stored_key_that_does_not_open_is_an_error() {
        let mut server = mockito::Server::new_async().await;
        let stored = KeyAttributes::lock(&hpke::SecretKey::generate(), &Key::generate());
        server
            .mock("PUT", "/users/pq-key")
            .with_body(serde_json::to_string(&stored).unwrap())
            .create_async()
            .await;
        let session = session(server.url(), None);

        assert!(request_pq_key(&session).await.is_err());
    }

    #[test]
    fn verification_id_covers_both_keys_when_there_is_a_pq_key() {
        let classical = b64::encode(&[1u8; 32]);
        let pq = b64::encode(&[2u8; 1216]);
        for no_pq in [None, Some("")] {
            assert_eq!(
                verification_id(&classical, no_pq).unwrap(),
                auth::verification_id(&[1u8; 32]).unwrap()
            );
        }
        assert_eq!(
            verification_id(&classical, Some(&pq)).unwrap(),
            auth::verification_id(&[[1u8; 32].as_slice(), &[2u8; 1216]].concat()).unwrap()
        );
        assert!(verification_id("", None).is_err());
        assert!(verification_id(&classical, Some(&classical)).is_err());

        let session = session("http://localhost".into(), None);
        assert_eq!(
            own_verification_id(&session).unwrap(),
            auth::verification_id(session.secret_key.public_key().as_bytes()).unwrap()
        );
        let pq_secret_key = hpke::SecretKey::generate();
        let pq_public_key = pq_secret_key.public_key();
        let session = self::session("http://localhost".into(), Some(pq_secret_key));
        let public_key = session.secret_key.public_key();
        assert_eq!(
            own_verification_id(&session).unwrap(),
            auth::verification_id(
                &[public_key.as_bytes().as_slice(), pq_public_key.as_bytes()].concat()
            )
            .unwrap()
        );
    }
}
