use super::*;
use mockito::{Matcher, Server};
use serde_json::json;
use uuid::Uuid;

use crate::{AccountsClientConfig, auth::KeyDerivationStrength, test_support::make_client};
use ente_core::crypto;

async fn start_email_login(
    server: &mut Server,
    attributes: &KeyAttributes,
    response: serde_json::Value,
) -> (AccountsClient, LoginFlow) {
    let srp = server
        .mock("GET", "/users/srp/attributes")
        .match_query(Matcher::UrlEncoded(
            "email".into(),
            "user@example.org".into(),
        ))
        .with_body(
            json!({"attributes": {
                "srpUserID": Uuid::new_v4(),
                "srpSalt": b64::encode(&[1; 16]),
                "memLimit": attributes.mem_limit,
                "opsLimit": attributes.ops_limit,
                "kekSalt": attributes.kek_salt,
                "isEmailMFAEnabled": true
            }})
            .to_string(),
        )
        .create_async()
        .await;
    let ott = server.mock("POST", "/users/ott").create_async().await;
    server
        .mock("POST", "/users/verify-email?pq=true")
        .with_body(response.to_string())
        .create_async()
        .await;
    let client =
        AccountsClient::new(AccountsClientConfig::new("io.ente.photos").with_origin(server.url()))
            .unwrap();
    let (flow, step) = LoginFlow::start(&client, "user@example.org".into())
        .await
        .unwrap();
    assert!(matches!(step, LoginStep::EmailCode));
    srp.assert_async().await;
    ott.assert_async().await;
    (client, flow)
}

#[tokio::test]
async fn login_without_srp_requests_an_email_code() {
    let mut server = Server::new_async().await;
    let attributes = server
        .mock("GET", "/users/srp/attributes?email=user%40example.org")
        .with_status(404)
        .create_async()
        .await;
    let ott = server.mock("POST", "/users/ott").create_async().await;
    let (_, step) = LoginFlow::start(&make_client(server.url()), "user@example.org".into())
        .await
        .unwrap();
    assert!(matches!(step, LoginStep::EmailCode));
    attributes.assert_async().await;
    ott.assert_async().await;
}

#[tokio::test]
async fn login_without_srp_sets_it_up_with_the_new_token_and_ignores_failures() {
    let generated =
        auth::generate_keys_with_strength("password", KeyDerivationStrength::Interactive).unwrap();
    let token = [255; 32];
    let mut server = Server::new_async().await;
    server
        .mock("GET", "/users/srp/attributes?email=user%40example.org")
        .with_status(404)
        .create_async()
        .await;
    server.mock("POST", "/users/ott").create_async().await;
    server
        .mock("POST", "/users/verify-email?pq=true")
        .with_body(
            json!({"id": 77, "keyAttributes": generated.key_attributes,
            "token": b64::encode_url_safe(&token)})
            .to_string(),
        )
        .create_async()
        .await;
    let setup = server
        .mock("POST", "/users/srp/setup")
        .match_header("x-auth-token", b64::encode_url_safe(&token).as_str())
        .with_status(400)
        .with_body(r#"{"code":"BAD_REQUEST","message":"SRP setup already complete"}"#)
        .expect(1)
        .create_async()
        .await;
    let details = server
        .mock("GET", "/users/details/v2")
        .match_header("x-auth-token", Matcher::Missing)
        .with_body(r#"{"email":"user@example.org"}"#)
        .create_async()
        .await;
    let client = make_client(server.url());
    let (mut flow, _) = LoginFlow::start(&client, "user@example.org".into())
        .await
        .unwrap();
    assert!(matches!(
        flow.submit_code(&client, "123456").await.unwrap(),
        LoginStep::Password
    ));
    assert!(matches!(
        flow.submit_password(&client, "wrong").await,
        Err(Error::IncorrectPassword)
    ));
    let LoginStep::Complete(account) = flow.submit_password(&client, "password").await.unwrap()
    else {
        panic!("login did not complete");
    };
    assert_eq!(account.secrets.token, token);
    setup.assert_async().await;
    client.email().await.unwrap();
    details.assert_async().await;
}

#[tokio::test]
async fn email_login_retries_password_and_accepts_plain_token() {
    let generated =
        auth::generate_keys_with_strength("password", KeyDerivationStrength::Interactive).unwrap();
    let attributes = generated.key_attributes;
    let mut initial_attributes = attributes.clone();
    initial_attributes.kek_salt = b64::encode(&[1; 16]);
    let token = [255; 32];
    let mut server = Server::new_async().await;
    let (client, mut flow) = start_email_login(
        &mut server,
        &initial_attributes,
        json!({"id": 77, "keyAttributes": attributes, "token": b64::encode_url_safe(&token)}),
    )
    .await;
    let setup = server
        .mock("POST", "/users/srp/setup")
        .expect(0)
        .create_async()
        .await;

    assert!(matches!(
        flow.submit_password(&client, "password").await,
        Err(Error::InvalidInput(_))
    ));
    assert!(matches!(
        flow.submit_code(&client, "123456").await.unwrap(),
        LoginStep::Password
    ));
    assert!(matches!(
        flow.submit_password(&client, "wrong").await,
        Err(Error::IncorrectPassword)
    ));
    let LoginStep::Complete(account) = flow.submit_password(&client, "password").await.unwrap()
    else {
        panic!("login did not complete");
    };
    assert_eq!(account.user_id, 77);
    assert_eq!(account.secrets.token, token);
    assert_eq!(
        account.secrets.master_key,
        b64::decode(&generated.private_key_attributes.key).unwrap()
    );
    assert_eq!(
        account.recovery_key,
        &*generated.private_key_attributes.recovery_key
    );
    assert!(matches!(
        flow.submit_password(&client, "password").await,
        Err(Error::InvalidInput(_))
    ));
    setup.assert_async().await;
}

#[tokio::test]
async fn passkey_login_waits_for_verification_before_requesting_password() {
    let generated =
        auth::generate_keys_with_strength("password", KeyDerivationStrength::Interactive).unwrap();
    let attributes = generated.key_attributes;
    let mut server = Server::new_async().await;
    let (client, mut flow) = start_email_login(
        &mut server,
        &attributes,
        json!({"id": 77, "passkeySessionID": "passkey-1", "accountsUrl": "https://accounts.ente.io"}),
    )
    .await;
    assert!(matches!(
        flow.submit_code(&client, "123456").await.unwrap(),
        LoginStep::SecondFactor {
            totp: false,
            passkey: true
        }
    ));
    assert_eq!(
        flow.passkey_url(&client, "ente-cli://passkey").unwrap(),
        "https://accounts.ente.io/passkeys/verify?clientPackage=io.ente.photos&passkeySessionID=passkey-1&redirect=ente-cli%3A%2F%2Fpasskey"
    );
    let pending = server
        .mock("GET", "/users/two-factor/passkeys/get-token")
        .match_query(Matcher::UrlEncoded("sessionID".into(), "passkey-1".into()))
        .with_status(400)
        .create_async()
        .await;
    assert!(flow.poll_passkey(&client).await.unwrap().is_none());
    pending.assert_async().await;
    pending.remove_async().await;

    let verified = server
        .mock("GET", "/users/two-factor/passkeys/get-token")
        .match_query(Matcher::UrlEncoded("sessionID".into(), "passkey-1".into()))
        .with_body(
            json!({"id": 77, "keyAttributes": attributes, "token": b64::encode(&[255; 32])})
                .to_string(),
        )
        .create_async()
        .await;
    assert!(matches!(
        flow.poll_passkey(&client).await.unwrap(),
        Some(LoginStep::Password)
    ));
    let LoginStep::Complete(account) = flow.submit_password(&client, "password").await.unwrap()
    else {
        panic!("login did not complete");
    };
    assert_eq!(account.secrets.token, [255; 32]);
    assert_eq!(
        account.recovery_key,
        &*generated.private_key_attributes.recovery_key
    );
    verified.assert_async().await;
}

#[tokio::test]
async fn login_retries_email_and_totp() {
    let password = "hunter2";
    let generated =
        auth::generate_keys_with_strength(password, KeyDerivationStrength::Interactive).unwrap();
    let key_attributes = generated.key_attributes;
    let public_key = b64::decode(&key_attributes.public_key).unwrap();
    let token = [b"auth-token".as_slice(), &[7; 32]].concat();
    let encrypted_token = b64::encode(
        &crypto::sealed::seal(
            &token,
            &crypto::PublicKey::try_from_slice(&public_key).unwrap(),
        )
        .unwrap(),
    );
    let recovery_key = generated.private_key_attributes.recovery_key.into_string();

    let mut server = Server::new_async().await;

    let srp_attrs = server
        .mock("GET", Matcher::Any)
        .match_request(|request| {
            request.path() == "/users/srp/attributes"
                && request.path_and_query() == "/users/srp/attributes?email=user%40example.org"
        })
        .with_status(200)
        .with_body(
            serde_json::json!({
                "attributes": {
                    "srpUserID": Uuid::new_v4(),
                    "srpSalt": b64::encode(&[1u8; 16]),
                    "memLimit": key_attributes.mem_limit,
                    "opsLimit": key_attributes.ops_limit,
                    "kekSalt": key_attributes.kek_salt,
                    "isEmailMFAEnabled": true
                }
            })
            .to_string(),
        )
        .create_async()
        .await;

    let ott = server
        .mock("POST", "/users/ott")
        .with_status(200)
        .expect(2)
        .create_async()
        .await;

    let expired_email = server
        .mock("POST", "/users/verify-email?pq=true")
        .match_body(Matcher::PartialJson(serde_json::json!({"ott": "expired"})))
        .with_status(410)
        .create_async()
        .await;
    let incorrect_email = server
        .mock("POST", "/users/verify-email?pq=true")
        .match_body(Matcher::PartialJson(serde_json::json!({"ott": "wrong"})))
        .with_status(401)
        .create_async()
        .await;
    let invalid_email = server
        .mock("POST", "/users/verify-email?pq=true")
        .match_body(Matcher::PartialJson(json!({"ott": "invalid"})))
        .with_status(400)
        .create_async()
        .await;
    let verify_email = server
        .mock("POST", "/users/verify-email?pq=true")
        .match_body(Matcher::PartialJson(serde_json::json!({"ott": "123456"})))
        .with_status(200)
        .with_body(
            serde_json::json!({
                "id": 77,
                "twoFactorSessionID": "session-1",
                "passkeySessionID": "passkey-1",
                "accountsUrl": "https://accounts.ente.io",
            })
            .to_string(),
        )
        .create_async()
        .await;

    let incorrect_totp = server
        .mock("POST", "/users/two-factor/verify?pq=true")
        .match_body(Matcher::PartialJson(serde_json::json!({"code": "wrong"})))
        .with_status(401)
        .create_async()
        .await;
    let verify_totp = server
        .mock("POST", "/users/two-factor/verify?pq=true")
        .match_body(Matcher::PartialJson(
            serde_json::json!({"sessionID": "session-1", "code": "654321"}),
        ))
        .with_status(200)
        .with_body(
            serde_json::json!({
                "id": 77,
                "keyAttributes": key_attributes,
                "encryptedToken": encrypted_token,
            })
            .to_string(),
        )
        .create_async()
        .await;

    let client = make_client(server.url());

    let (mut flow, step) = LoginFlow::start(&client, "user@example.org".into())
        .await
        .unwrap();
    assert!(matches!(step, LoginStep::EmailCode));
    assert!(matches!(
        flow.submit_code(&client, "expired").await,
        Err(Error::EmailVerificationCodeExpired)
    ));
    flow.resend_code(&client).await.unwrap();
    assert!(matches!(
        flow.submit_code(&client, "invalid").await,
        Err(Error::Http(error)) if error.status_code() == Some(400)
    ));
    assert!(matches!(
        flow.submit_code(&client, "wrong").await,
        Err(Error::IncorrectEmailVerificationCode)
    ));
    assert!(matches!(
        flow.submit_code(&client, "123456").await.unwrap(),
        LoginStep::SecondFactor {
            totp: true,
            passkey: true
        }
    ));
    assert!(matches!(
        flow.submit_code(&client, "wrong").await,
        Err(Error::IncorrectTotp)
    ));
    assert!(matches!(
        flow.submit_code(&client, "654321").await.unwrap(),
        LoginStep::Password
    ));
    let LoginStep::Complete(result) = flow.submit_password(&client, password).await.unwrap() else {
        panic!("login did not complete");
    };

    assert_eq!(result.user_id, 77);
    assert_eq!(result.secrets.token, token);
    assert_eq!(result.recovery_key, recovery_key);

    srp_attrs.assert_async().await;
    ott.assert_async().await;
    expired_email.assert_async().await;
    incorrect_email.assert_async().await;
    invalid_email.assert_async().await;
    incorrect_totp.assert_async().await;
    verify_email.assert_async().await;
    verify_totp.assert_async().await;
}

#[tokio::test]
async fn totp_errors_are_preserved() {
    let attributes =
        auth::generate_keys_with_strength("password", KeyDerivationStrength::Interactive)
            .unwrap()
            .key_attributes;
    for status in [400, 404, 429] {
        let mut server = Server::new_async().await;
        let (client, mut flow) = start_email_login(
            &mut server,
            &attributes,
            json!({"id": 77, "twoFactorSessionID": "session-1"}),
        )
        .await;
        assert!(matches!(
            flow.submit_code(&client, "123456").await.unwrap(),
            LoginStep::SecondFactor { totp: true, .. }
        ));
        let verify = server
            .mock("POST", "/users/two-factor/verify?pq=true")
            .with_status(status)
            .create_async()
            .await;
        let error = flow.submit_code(&client, "654321").await.err().unwrap();
        assert!(match (status, error) {
            (400, Error::Http(error)) => error.status_code() == Some(400),
            (404, Error::SecondFactorSessionExpired) | (429, Error::TotpRateLimited) => true,
            _ => false,
        });
        verify.assert_async().await;
    }
}

#[tokio::test]
async fn passkey_expiry_is_preserved() {
    let attributes =
        auth::generate_keys_with_strength("password", KeyDerivationStrength::Interactive)
            .unwrap()
            .key_attributes;
    let mut server = Server::new_async().await;
    let (client, mut flow) = start_email_login(
        &mut server,
        &attributes,
        json!({"id": 77, "passkeySessionID": "passkey-1", "accountsUrl": "https://accounts.ente.io"}),
    )
    .await;
    assert!(matches!(
        flow.submit_code(&client, "123456").await.unwrap(),
        LoginStep::SecondFactor { passkey: true, .. }
    ));
    let status = server
        .mock("GET", "/users/two-factor/passkeys/get-token")
        .match_query(Matcher::UrlEncoded("sessionID".into(), "passkey-1".into()))
        .with_status(404)
        .create_async()
        .await;
    assert!(matches!(
        flow.poll_passkey(&client).await,
        Err(Error::SecondFactorSessionExpired)
    ));
    status.assert_async().await;
}

#[test]
fn recovery_unlocks_the_same_account_for_hex_and_mnemonic() {
    let keys = auth::generate_keys_with_strength("pw", KeyDerivationStrength::Interactive).unwrap();
    let token = [b"auth-token".as_slice(), &[42; 32]].concat();
    let public_key =
        crypto::PublicKey::try_from_slice(&b64::decode(&keys.key_attributes.public_key).unwrap())
            .unwrap();
    let response: AuthResponse = serde_json::from_value(json!({
        "id": 77,
        "keyAttributes": keys.key_attributes,
        "encryptedToken": b64::encode(&crypto::sealed::seal(&token, &public_key).unwrap()),
    }))
    .unwrap();
    let recovery_key = &*keys.private_key_attributes.recovery_key;
    let mnemonic = auth::recovery_key_to_mnemonic(&hex::decode(recovery_key).unwrap()).unwrap();
    for value in [recovery_key, mnemonic.as_str()] {
        let account = recover_account(&response, value).unwrap();
        assert_eq!(account.secrets.token, token);
        assert_eq!(
            b64::encode(&account.secrets.master_key),
            &*keys.private_key_attributes.key
        );
        assert_eq!(
            b64::encode(&account.secrets.secret_key),
            &*keys.private_key_attributes.secret_key
        );
    }
    assert!(matches!(
        recover_account(&response, &hex::encode([0; 32])),
        Err(Error::IncorrectRecoveryKey)
    ));
}

#[tokio::test]
async fn srp_passkey_login_unlocks_without_another_password() {
    let attributes = auth::generate_keys_with_strength("pw", KeyDerivationStrength::Interactive)
        .unwrap()
        .key_attributes;
    let public_key =
        crypto::PublicKey::try_from_slice(&b64::decode(&attributes.public_key).unwrap()).unwrap();
    let token = [b"auth-token".as_slice(), &[7; 32]].concat();
    let verified: AuthResponse = serde_json::from_value(json!({
        "id": 77, "keyAttributes": attributes,
        "encryptedToken": b64::encode(&crypto::sealed::seal(&token, &public_key).unwrap()),
    }))
    .unwrap();
    let kek = password_kek(&verified, "pw").unwrap();
    let mut server = Server::new_async().await;
    let status = server
        .mock("GET", "/users/two-factor/passkeys/get-token")
        .match_query(Matcher::UrlEncoded("sessionID".into(), "passkey-1".into()))
        .with_body(serde_json::to_string(&verified).unwrap())
        .create_async()
        .await;
    let mut flow = LoginFlow {
        email: "user@example.org".into(),
        attributes: None,
        state: State::Password(None),
    };
    let challenge = serde_json::from_value(json!({
        "id": 77, "passkeySessionID": "passkey-1", "accountsUrl": "https://accounts.ente.io"
    }))
    .unwrap();
    assert!(matches!(
        flow.advance(challenge, Some(kek)).unwrap(),
        LoginStep::SecondFactor { passkey: true, .. }
    ));
    let Some(LoginStep::Complete(account)) =
        flow.poll_passkey(&make_client(server.url())).await.unwrap()
    else {
        panic!("expected an unlocked account");
    };
    assert_eq!(account.secrets.token, token);
    status.assert_async().await;
}

#[test]
fn login_completion_requires_a_verified_response() {
    let attributes = auth::generate_keys_with_strength("pw", KeyDerivationStrength::Interactive)
        .unwrap()
        .key_attributes;
    let plain = serde_json::from_value(json!({
        "id": 77, "keyAttributes": attributes, "token": b64::encode_url_safe(&[1; 32]),
    }))
    .unwrap();
    let kek = password_kek(&plain, "pw").unwrap();
    for key in [None, Some(&*kek)] {
        assert!(finish_login(&plain, key, false).is_ok());
        assert!(finish_encrypted_login(&plain, key).is_err());
    }
    for invalid in [
        json!({"id": 77, "twoFactorSessionID": "totp"}),
        json!({"id": 77, "passkeySessionID": "key", "accountsUrl": "https://accounts.ente.io"}),
        json!({"id": 77, "token": "signup"}),
        json!({"id": 77, "keyAttributes": attributes}),
    ] {
        let response = serde_json::from_value(invalid).unwrap();
        for key in [None, Some(&*kek)] {
            assert!(finish_login(&response, key, false).is_err());
            let result = finish_encrypted_login(&response, key);
            if response.is_mfa_required() || response.is_passkey_required() {
                assert!(matches!(result, Err(Error::InvalidInput(_))));
            } else {
                assert!(result.is_err());
            }
        }
    }
}

#[test]
fn encrypted_tokens_require_the_login_tag() {
    let keys = auth::generate_keys_with_strength("pw", KeyDerivationStrength::Interactive).unwrap();
    let attributes = &keys.key_attributes;
    let kek = derive_kek(
        "pw",
        &attributes.kek_salt,
        attributes.mem_limit,
        attributes.ops_limit,
    )
    .unwrap();
    let master_key = b64::decode(&keys.private_key_attributes.key).unwrap();
    let public_key =
        crypto::PublicKey::try_from_slice(&b64::decode(&attributes.public_key).unwrap()).unwrap();
    for (token, tagged) in [
        ([b"auth-token".as_slice(), &[1; 32]].concat(), true),
        (vec![1; 32], false),
        ([b"auth-token".as_slice(), &[1; 31]].concat(), false),
        ([b"auth-token".as_slice(), &[1; 33]].concat(), false),
        (b"delete-jwtheader.payload.signature".to_vec(), false),
    ] {
        let mut response: AuthResponse = serde_json::from_value(json!({
            "id": 77, "keyAttributes": attributes,
            "encryptedToken": b64::encode(&crypto::sealed::seal(&token, &public_key).unwrap()),
        }))
        .unwrap();
        for result in [
            unlock(&response, &kek),
            unlock_with_master_key(&response, &master_key),
            recover_account(&response, &keys.private_key_attributes.recovery_key),
        ] {
            if tagged {
                assert_eq!(result.unwrap().secrets.token, token);
            } else {
                assert!(matches!(result, Err(Error::Protocol(_))));
            }
        }
        response.encrypted_token = None;
        response.token = Some(b64::encode_url_safe(&token));
        assert_eq!(unlock(&response, &kek).unwrap().secrets.token, token);
    }
}

#[test]
fn opens_a_pq_token_with_the_pq_key_in_the_key_attributes() {
    let mut keys =
        auth::generate_keys_with_strength("pw", KeyDerivationStrength::Interactive).unwrap();
    let master_key = b64::decode(&keys.private_key_attributes.key).unwrap();
    let pq_secret_key = crypto::hpke::SecretKey::generate();
    keys.key_attributes.pq_key_attributes = Some(pq::KeyAttributes::lock(
        &pq_secret_key,
        &Key::try_from_slice(&master_key).unwrap(),
    ));
    let token = [b"auth-token".as_slice(), &[1; 32]].concat();
    let response = |sealed_for: i64| -> AuthResponse {
        let sealed = crypto::hpke::seal(
            &token,
            &pq_secret_key.public_key(),
            pq::SESSION_TOKEN.as_bytes(),
            &pq::aad(sealed_for),
        )
        .unwrap();
        serde_json::from_value(json!({
            "id": 77, "keyAttributes": keys.key_attributes,
            "encryptedToken": "a passkey sign-in carries both",
            "pqEncryptedToken": b64::encode(&sealed),
        }))
        .unwrap()
    };

    assert_eq!(
        unlock_with_master_key(&response(77), &master_key)
            .unwrap()
            .secrets
            .token,
        token
    );
    assert!(unlock_with_master_key(&response(78), &master_key).is_err());

    let mut pq_only = response(77);
    pq_only.encrypted_token = None;
    let kek = password_kek(&pq_only, "pw").unwrap();
    assert!(matches!(
        finish_encrypted_login(&pq_only, None),
        Ok(LoginCompletion::PasswordRequired)
    ));
    assert!(matches!(
        finish_encrypted_login(&pq_only, Some(&[0; 32])),
        Err(Error::IncorrectPassword)
    ));
    let LoginCompletion::Unlocked(account) = finish_encrypted_login(&pq_only, Some(&kek)).unwrap()
    else {
        panic!("expected an unlocked account");
    };
    assert_eq!(account.secrets.token, token);
}
