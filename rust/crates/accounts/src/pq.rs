use ente_core::{Session, b64, crypto::hpke, http, pq::KeyAttributes};

use crate::{Error, Result, auth};

pub fn load_pq_key(session: &Session, saved: &str) -> Result<()> {
    let attributes: KeyAttributes = serde_json::from_str(saved)?;
    session.set_pq_secret_key(Some(attributes.unlock(&session.master_key)?));
    Ok(())
}

pub async fn request_pq_key(session: &Session) -> Result<Option<String>> {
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
    let saved = match stored {
        Ok(stored) => serde_json::to_string(&stored)?,
        Err(error) if error.status_code() == Some(404) => {
            session.set_pq_secret_key(None);
            return Ok(None);
        }
        Err(error) => return Err(error.into()),
    };
    load_pq_key(session, &saved)?;
    Ok(Some(saved))
}

pub fn verification_id(public_key: &str, pq_public_key: Option<&str>) -> Result<String> {
    let key = pq_public_key
        .filter(|key| !key.is_empty())
        .unwrap_or(public_key);
    auth::verification_id(&b64::decode(key).map_err(|e| Error::Decode(e.to_string()))?)
}

pub fn own_verification_id(session: &Session) -> Result<String> {
    match session.pq_secret_key() {
        Some(key) => auth::verification_id(key.public_key().as_bytes()),
        None => auth::verification_id(session.secret_key.public_key().as_bytes()),
    }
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
    fn verification_id_uses_the_pq_key_when_there_is_one() {
        let classical = b64::encode(&[1u8; 32]);
        let pq = b64::encode(&[2u8; 1216]);
        assert_eq!(
            verification_id(&classical, None).unwrap(),
            auth::verification_id(&[1u8; 32]).unwrap()
        );
        assert_eq!(
            verification_id(&classical, Some(&pq)).unwrap(),
            auth::verification_id(&[2u8; 1216]).unwrap()
        );

        let session = session("http://localhost".into());
        assert_eq!(
            own_verification_id(&session).unwrap(),
            auth::verification_id(session.secret_key.public_key().as_bytes()).unwrap()
        );
        let pq_secret_key = hpke::SecretKey::generate();
        let pq_public_key = pq_secret_key.public_key();
        session.set_pq_secret_key(Some(pq_secret_key));
        assert_eq!(
            own_verification_id(&session).unwrap(),
            auth::verification_id(pq_public_key.as_bytes()).unwrap()
        );
    }
}
