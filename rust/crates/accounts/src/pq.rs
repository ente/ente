use ente_core::{Session, b64, crypto::hpke, http, pq::KeyAttributes};

use crate::{Result, auth};

pub async fn request_pq_key(session: &Session) -> Result<Option<KeyAttributes>> {
    if session.pq_is_settled() {
        return Ok(None);
    }
    let candidate = KeyAttributes::lock(&hpke::SecretKey::generate(), &session.master_key);
    let stored = http::retry(|| async {
        session
            .api
            .put("/users/pq-key")
            .json(&candidate)
            .send()
            .await?
            .error_for_code()
            .await?
            .json::<KeyAttributes>()
            .await
    })
    .await;
    match stored {
        Ok(stored) => {
            session.set_pq_secret_key(Some(stored.unlock(&session.master_key)?));
            Ok(Some(stored))
        }
        Err(error) if error.status_code() == Some(404) => {
            session.set_pq_secret_key(None);
            Ok(None)
        }
        Err(error) if error.status_code() == Some(401) => Ok(None),
        Err(error) => Err(error.into()),
    }
}

pub fn verification_id(public_key: &str, pq_public_key: Option<&str>) -> Result<String> {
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

    fn session(origin: String) -> Session {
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
        )
        .unwrap()
    }

    #[tokio::test]
    async fn an_old_museum_leaves_the_session_classical() {
        let mut server = mockito::Server::new_async().await;
        let mock = server
            .mock("PUT", "/users/pq-key")
            .with_status(404)
            .create_async()
            .await;
        let session = session(server.url());

        assert_eq!(request_pq_key(&session).await.unwrap(), None);
        assert_eq!(request_pq_key(&session).await.unwrap(), None);
        assert!(!session.accepts_pq());
        mock.assert_async().await;
    }

    #[tokio::test]
    async fn an_ended_session_is_left_for_the_next_request_to_report() {
        let mut server = mockito::Server::new_async().await;
        server
            .mock("PUT", "/users/pq-key")
            .with_status(401)
            .create_async()
            .await;
        let session = session(server.url());

        assert_eq!(request_pq_key(&session).await.unwrap(), None);
        assert!(!session.pq_is_settled());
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
        let session = session(server.url());

        assert!(request_pq_key(&session).await.is_err());
        assert!(!session.accepts_pq());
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

        let session = session("http://localhost".into());
        let public_key = session.secret_key.public_key();
        assert_eq!(
            own_verification_id(&session).unwrap(),
            auth::verification_id(public_key.as_bytes()).unwrap()
        );
        let pq_secret_key = hpke::SecretKey::generate();
        let pq_public_key = pq_secret_key.public_key();
        session.set_pq_secret_key(Some(pq_secret_key));
        assert_eq!(
            own_verification_id(&session).unwrap(),
            auth::verification_id(
                &[public_key.as_bytes().as_slice(), pq_public_key.as_bytes()].concat()
            )
            .unwrap()
        );
    }
}
