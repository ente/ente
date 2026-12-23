#![cfg(test)]

mod support;
use accounts::{AccountItem, AuthenticationError};
use ente_accounts::auth::{KeyDerivationStrength, generate_keys_with_strength};
use ente_accounts::store::AuthenticationStep;
use ente_core::b64;
use ente_core::crypto::{PublicKey, sealed};
use mockito::{Matcher, Server};
use serde_json::json;
use std::sync::Arc;
use support::Memory;

#[tokio::test]
async fn signup_checkpoint_is_resumable_but_not_a_login() {
    let mut server = Server::new_async().await;
    let verify = server
        .mock("POST", "/users/verify-email?pq=true")
        .with_body(json!({"id": 7, "token": b64::encode_url_safe(b"signup-token")}).to_string())
        .create_async()
        .await;
    server.mock("POST", "/users/ott").create_async().await;
    let memory = Arc::new(Memory::default());
    let missing = "00000000-0000-4000-8000-000000000001";
    assert!(memory.reader().devices(missing.into()).await.is_err());
    assert!(memory.items.lock().unwrap().is_empty());
    let accounts = memory.open().auth_flow();
    accounts
        .signup("user@example.org".into(), Some(server.url()))
        .await
        .unwrap();
    *memory.fail_commit.lock().unwrap() = true;
    assert!(matches!(
        accounts.submit_code("123456".into()).await,
        Ok(AuthenticationStep::RetrySave)
    ));
    assert!(memory.open().snapshot().unwrap().signup.is_none());
    assert!(matches!(
        accounts.resend_code().await,
        Err(AuthenticationError::InvalidState)
    ));
    *memory.fail_commit.lock().unwrap() = false;
    assert!(matches!(
        accounts.retry_save().await.unwrap(),
        AuthenticationStep::Password
    ));
    let restored = memory.open();
    assert!(restored.snapshot().unwrap().selected.is_none());
    let snapshot = restored.snapshot().unwrap();
    assert!(snapshot.logins.is_empty());
    let pending = snapshot.signup.as_ref().unwrap();
    assert_eq!(pending.email, "user@example.org");
    assert_eq!(pending.server, server.url());
    server
        .mock("GET", "/users/session-validity/v2")
        .with_body(r#"{"hasSetKeys":false}"#)
        .create_async()
        .await;
    let upload = server
        .mock("PUT", "/users/attributes")
        .with_status(400)
        .expect(2)
        .create_async()
        .await;
    let closed = restored.auth_flow();
    closed.resume_signup(pending.id.clone()).await.unwrap();
    let (result, ()) = tokio::join!(closed.submit_password("password".into()), async {
        closed.cancel()
    });
    assert!(matches!(result, Err(AuthenticationError::Cancelled)));
    let form = restored.auth_flow();
    assert!(matches!(
        form.resume_signup(pending.id.clone()).await.unwrap(),
        AuthenticationStep::Password
    ));
    assert!(matches!(
        form.submit_password("password".into()).await.unwrap(),
        AuthenticationStep::RetrySave
    ));
    let snapshot = restored.snapshot().unwrap();
    assert!(snapshot.logins.is_empty());
    assert!(matches!(
        restored
            .auth_flow()
            .resume_signup(snapshot.signup.as_ref().unwrap().id.clone())
            .await
            .unwrap(),
        AuthenticationStep::RetrySave
    ));
    upload.assert_async().await;
    verify.assert_async().await;
    let logout = server
        .mock("POST", "/users/logout")
        .match_header(
            "x-auth-token",
            b64::encode_url_safe(b"signup-token").as_str(),
        )
        .create_async()
        .await;
    restored
        .logout(snapshot.signup.unwrap().id)
        .unwrap()
        .unwrap()
        .revoke()
        .await
        .unwrap();
    assert!(matches!(
        form.submit_password("password".into()).await,
        Err(AuthenticationError::Cancelled)
    ));
    assert!(restored.snapshot().unwrap().signup.is_none());
    logout.assert_async().await;
}

#[tokio::test]
async fn email_login_retries_password_and_restores_account() {
    let mut server = Server::new_async().await;
    let generated =
        generate_keys_with_strength("password", KeyDerivationStrength::Interactive).unwrap();
    let keys = generated.key_attributes;
    let token = [b"auth-token".as_slice(), &[251; 32]].concat();
    let public_key = PublicKey::try_from_slice(&b64::decode(&keys.public_key).unwrap()).unwrap();
    let encrypted_token = b64::encode(&sealed::seal(&token, &public_key).unwrap());
    let devices = server
        .mock("GET", "/users/sessions")
        .with_body(r#"{"sessions":[]}"#)
        .expect(2)
        .create_async()
        .await;
    let attributes = server.mock("GET", Matcher::Regex("/users/srp/attributes".into()))
        .with_body(json!({"attributes": {
            "srpUserID": "00000000-0000-4000-8000-000000000001", "srpSalt": b64::encode(&[1;16]),
            "memLimit": keys.mem_limit, "opsLimit": keys.ops_limit, "kekSalt": keys.kek_salt, "isEmailMFAEnabled": true
        }}).to_string()).expect(2).create_async().await;
    let ott = server
        .mock("POST", Matcher::Regex("/users/ott$".into()))
        .expect(4)
        .create_async()
        .await;
    let response =
        json!({"id":1, "keyAttributes":keys, "encryptedToken":encrypted_token}).to_string();
    let verify = server
        .mock("POST", "/users/verify-email?pq=true")
        .with_body(response.clone())
        .create_async()
        .await;
    let logout = server
        .mock("POST", "/users/logout")
        .match_header("x-auth-token", b64::encode_url_safe(&token).as_str())
        .create_async()
        .await;
    let memory = Arc::new(Memory::default());
    let accounts = memory.open();
    let login = accounts.auth_flow();
    assert!(matches!(
        login
            .login("user@example.org".into(), Some(server.url()))
            .await
            .unwrap(),
        AuthenticationStep::EmailCode
    ));
    login.resend_code().await.unwrap();
    assert!(matches!(
        login.submit_code("123456".into()).await.unwrap(),
        AuthenticationStep::Password
    ));
    assert!(matches!(
        login.submit_password("incorrect".into()).await,
        Err(AuthenticationError::IncorrectPassword)
    ));
    *memory.fail_commit.lock().unwrap() = true;
    assert!(matches!(
        login.submit_password("password".into()).await,
        Ok(AuthenticationStep::RetrySave)
    ));
    assert!(accounts.snapshot().unwrap().logins.is_empty());
    assert!(matches!(
        login.submit_code("123456".into()).await,
        Err(AuthenticationError::InvalidState)
    ));
    *memory.fail_commit.lock().unwrap() = false;
    assert!(matches!(
        login.retry_save().await.unwrap(),
        AuthenticationStep::Complete
    ));
    let restored = memory.open();
    *memory.locked.lock().unwrap() = true;
    assert!(matches!(
        restored.snapshot(),
        Err(AuthenticationError::Locked)
    ));
    *memory.locked.lock().unwrap() = false;
    let original = restored.snapshot().unwrap().logins.remove(0);

    assert!(
        memory
            .reader()
            .devices(original.id.clone())
            .await
            .unwrap()
            .is_empty()
    );

    let other = format!("{}/other", server.url());
    let _challenge = server
        .mock("POST", "/other/users/verify-email?pq=true")
        .with_body(
            json!({"id":1, "passkeySessionID":"challenge", "accountsUrl":"https://accounts.ente.io"})
                .to_string(),
        )
        .create_async()
        .await;
    let other_login = restored.auth_flow();
    other_login
        .login(original.email.clone(), Some(format!("{other}/")))
        .await
        .unwrap();
    assert!(matches!(
        other_login.submit_code("123456".into()).await.unwrap(),
        AuthenticationStep::SecondFactor { totp: false, passkey_url: Some(url) }
            if url.contains("passkeySessionID=challenge")
    ));
    let poll = "/other/users/two-factor/passkeys/get-token?sessionID=challenge&pq=true";
    let pending = server
        .mock("GET", poll)
        .with_status(400)
        .create_async()
        .await;
    assert!(matches!(
        other_login.poll_passkey().await.unwrap(),
        AuthenticationStep::Waiting
    ));
    pending.remove_async().await;
    let _verified = server
        .mock("GET", poll)
        .with_body(response)
        .create_async()
        .await;
    assert!(matches!(
        other_login.poll_passkey().await.unwrap(),
        AuthenticationStep::Password
    ));
    assert!(matches!(
        other_login
            .submit_password("password".into())
            .await
            .unwrap(),
        AuthenticationStep::Complete
    ));
    let second = restored.snapshot().unwrap().logins.pop().unwrap();

    assert_eq!(second.server, other);
    assert_eq!(second.user_id, original.user_id);
    assert_ne!(second.id, original.id);
    let reader = memory.reader();
    assert!(
        reader
            .devices(original.id.clone())
            .await
            .unwrap()
            .is_empty()
    );
    devices.assert_async().await;
    assert_eq!(
        memory.open().snapshot().unwrap().selected.as_ref(),
        Some(&second.id)
    );
    assert!(restored.recovery_words(original.id.clone()).is_err());
    *memory.fail_commit.lock().unwrap() = true;
    assert!(matches!(
        restored.select(original.id.clone()),
        Err(AuthenticationError::Storage)
    ));
    assert_eq!(
        restored.snapshot().unwrap().selected.as_ref(),
        Some(&second.id)
    );
    *memory.fail_commit.lock().unwrap() = false;
    restored.select(original.id.clone()).unwrap();
    assert!(restored.recovery_words(original.id.clone()).is_ok());
    let add = restored.auth_flow();
    add.signup("new@example.org".into(), Some(server.url()))
        .await
        .unwrap();
    let account = restored.clone();
    let id = second.id.clone();
    server
        .mock("GET", "/other/users/sessions")
        .with_status(401)
        .with_body_from_request(move |_| {
            account.logout(id.clone()).unwrap();
            br#"{"code":"AUTH_TOKEN_INVALID"}"#.to_vec()
        })
        .create_async()
        .await;
    assert!(matches!(
        reader.devices(second.id.clone()).await,
        Err(AuthenticationError::Cancelled)
    ));
    assert!(reader.devices(second.id).await.is_err());
    assert!(matches!(
        add.submit_code("123456".into()).await,
        Err(AuthenticationError::Cancelled)
    ));
    assert_eq!(
        restored.snapshot().unwrap().selected,
        Some(original.id.clone())
    );
    server
        .mock("GET", "/users/sessions")
        .with_status(401)
        .create_async()
        .await;
    assert!(matches!(
        restored.devices(original.id.clone()).await,
        Err(AuthenticationError::RestartRequired)
    ));
    assert!(restored.recovery_words(original.id.clone()).is_ok());
    server
        .mock("GET", "/users/sessions")
        .with_status(401)
        .with_body(r#"{"code":"AUTH_TOKEN_INVALID"}"#)
        .create_async()
        .await;
    *memory.fail_commit.lock().unwrap() = true;
    assert!(matches!(
        restored.devices(original.id.clone()).await,
        Err(AuthenticationError::RestartRequired)
    ));
    assert!(restored.recovery_words(original.id.clone()).is_err());
    *memory.fail_commit.lock().unwrap() = false;
    assert!(restored.snapshot().unwrap().logins[0].paused);
    assert!(memory.open().select(original.id.clone()).is_err());
    assert!(reader.devices(original.id.clone()).await.is_err());
    restored
        .logout(original.id)
        .unwrap()
        .unwrap()
        .revoke()
        .await
        .unwrap();
    let snapshot = memory.open().snapshot().unwrap();
    assert!(snapshot.logins.is_empty());
    assert!(snapshot.selected.is_none());
    attributes.assert_async().await;
    ott.assert_async().await;
    verify.assert_async().await;
    logout.assert_async().await;
}

#[test]
fn login_index_format_stays_readable() {
    let memory = Arc::new(Memory::default());
    let id = "00000000-0000-4000-8000-000000000001";
    let index = json!({
        "logins": [{
            "id": id,
            "server": "https://api.ente.com",
            "user_id": 1,
            "email": "user@example.org",
            "paused": false,
            "credential_id": "00000000-0000-4000-8000-000000000002",
            "public_key": vec![0; 32],
        }],
        "selected": id,
        "signup": null,
        "cleanup": [],
    });
    memory
        .items
        .lock()
        .unwrap()
        .insert(AccountItem::Index, index.to_string().into_bytes());
    let snapshot = memory.open().snapshot().unwrap();
    assert_eq!(snapshot.selected.as_deref(), Some(id));
    assert_eq!(snapshot.logins[0].email, "user@example.org");
}
