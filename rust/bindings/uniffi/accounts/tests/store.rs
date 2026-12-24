#![cfg(test)]

mod support;
use accounts::AuthenticationError;
use ente_accounts::auth::{KeyDerivationStrength, generate_keys_with_strength};
use ente_accounts::store::AuthenticationStep;
use ente_core::b64;
use ente_core::crypto::{Key, PublicKey, blob, kdf, sealed};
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
    assert!(memory.vault.lock().unwrap().is_none());
    assert!(memory.key.lock().unwrap().is_none());
    let accounts = memory.open().auth_flow();
    accounts
        .signup("user@example.org".into(), Some(server.url()))
        .await
        .unwrap();
    *memory.discard_key.lock().unwrap() = true;
    assert!(matches!(
        accounts.submit_code("123456".into()).await,
        Ok(AuthenticationStep::RetrySave)
    ));
    assert!(memory.vault.lock().unwrap().is_none());
    *memory.discard_key.lock().unwrap() = false;
    *memory.fail_commit.lock().unwrap() = true;
    assert!(matches!(
        accounts.retry_save().await,
        Err(AuthenticationError::Storage)
    ));
    let orphan = memory.key.lock().unwrap().clone().unwrap();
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
    let key = memory.key.lock().unwrap().clone().unwrap();
    assert_eq!(key.len(), Key::BYTES);
    assert!(key != orphan);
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
    assert!(memory.key.lock().unwrap().as_ref() == Some(&key));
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
fn vault_requires_the_original_key_and_a_supported_schema() {
    let memory = Arc::new(Memory::default());
    let key = Key::generate();
    let vault_key = kdf::hkdf_sha256(&key, "ente.accounts.vault.v1");
    let encode = |version: u32, encryption_key: &Key| {
        let state = json!({
            "schema_version": version,
            "logins": [],
            "selected": null,
            "signup": null,
        });
        blob::encrypt_combined(state.to_string().as_bytes(), encryption_key).unwrap()
    };
    let store = memory.open();
    *memory.vault.lock().unwrap() = Some(encode(1, &vault_key));
    let unreadable = || {
        let before = memory.vault.lock().unwrap().clone();
        let original_key = memory.key.lock().unwrap().clone();
        assert!(matches!(
            store.snapshot(),
            Err(AuthenticationError::Corrupt)
        ));
        assert!(matches!(
            store.logout("00000000-0000-4000-8000-000000000001".into()),
            Err(AuthenticationError::Corrupt)
        ));
        assert_eq!(*memory.vault.lock().unwrap(), before);
        assert!(*memory.key.lock().unwrap() == original_key);
    };
    unreadable();
    *memory.key.lock().unwrap() = Some(Key::generate().as_bytes().to_vec());
    unreadable();
    *memory.key.lock().unwrap() = Some(key.as_bytes().to_vec());
    for other in [&key, &kdf::hkdf_sha256(&key, "other")] {
        *memory.vault.lock().unwrap() = Some(encode(1, other));
        unreadable();
    }
    *memory.vault.lock().unwrap() = Some(encode(1, &vault_key));
    assert!(store.snapshot().unwrap().logins.is_empty());
    memory.vault.lock().unwrap().as_mut().unwrap()[0] ^= 1;
    unreadable();
    *memory.vault.lock().unwrap() = Some(encode(2, &vault_key));
    unreadable();
}

#[tokio::test]
async fn a_damaged_login_can_be_removed_from_a_readable_vault() {
    let memory = Arc::new(Memory::default());
    let key = Key::generate();
    let id = "00000000-0000-4000-8000-000000000001";
    let state = json!({
        "schema_version": 1,
        "logins": [{
            "id": id,
            "credential_id": "00000000-0000-4000-8000-000000000002",
            "paused": false,
            "credentials": {
                "user_id": 1,
                "server": "https://api.ente.com",
                "email": "user@example.org",
                "public_key": vec![0; 32],
                "master_key": [],
                "recovery_key": [],
                "secret_key": [],
                "token": [],
            }
        }],
        "selected": id,
        "signup": null,
    });
    *memory.key.lock().unwrap() = Some(key.as_bytes().to_vec());
    let vault_key = kdf::hkdf_sha256(&key, "ente.accounts.vault.v1");
    *memory.vault.lock().unwrap() =
        Some(blob::encrypt_combined(state.to_string().as_bytes(), &vault_key).unwrap());
    let store = memory.open();
    assert_eq!(store.snapshot().unwrap().logins[0].id, id);
    assert!(matches!(
        store.select(id.into()),
        Err(AuthenticationError::DamagedLogin)
    ));
    assert!(matches!(
        store.recovery_words(id.into()),
        Err(AuthenticationError::DamagedLogin)
    ));
    assert!(matches!(
        store.devices(id.into()).await,
        Err(AuthenticationError::DamagedLogin)
    ));
    assert!(matches!(
        memory.reader().devices(id.into()).await,
        Err(AuthenticationError::DamagedLogin)
    ));
    store.logout(id.into()).unwrap();
    assert!(memory.open().snapshot().unwrap().logins.is_empty());
}
