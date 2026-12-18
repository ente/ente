use ente_core::{
    Session, b64,
    crypto::{self, secretbox},
    http::{self, Api},
};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::{
    Error, KeyAttributes, Result, auth, client, details,
    models::{
        ConfigurePasskeyRecoveryRequest, EnableTwoFactorRequest, TwoFactorSecret,
        UpdateSrpAndKeysRequest, UpdatedKeyAttr,
    },
    signup,
};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
pub struct EmailMfaStatus {
    #[serde(rename = "isEmailMFAEnabled")]
    pub enabled: bool,
    #[serde(rename = "canDisableEmailMFA")]
    pub can_disable: bool,
}

pub async fn get_email_mfa_status(session: &Session) -> Result<EmailMfaStatus> {
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct Details {
        profile_data: EmailMfaStatus,
    }

    let details: Details = details::fetch(&session.api).await?;
    Ok(details.profile_data)
}

pub async fn set_email_mfa(session: &Session, enabled: bool) -> Result<()> {
    #[derive(Serialize)]
    #[serde(rename_all = "camelCase")]
    struct Request {
        is_enabled: bool,
    }

    session
        .api
        .put("/users/email-mfa")
        .json(&Request {
            is_enabled: enabled,
        })
        .send()
        .await?
        .error_for_code()
        .await
        .map_err(|error| match error.status_code() {
            Some(409) => Error::SrpNotConfigured,
            _ => error.into(),
        })?;
    Ok(())
}

pub async fn setup_two_factor(session: &Session) -> Result<TwoFactorSecret> {
    client::setup_two_factor(&session.api).await
}

pub async fn enable_two_factor(session: &Session, secret: &str, code: &str) -> Result<()> {
    enable_two_factor_with_key(&session.api, secret, &session.recovery_key, code).await
}

pub(crate) async fn enable_two_factor_with_key(
    api: &Api,
    secret: &str,
    recovery_key: &crypto::Key,
    code: &str,
) -> Result<()> {
    let request = encrypt_two_factor_secret(secret, recovery_key, code)?;
    client::enable_two_factor(api, &request)
        .await
        .map_err(|error| match error {
            Error::Http(http::Error::Api {
                status: 401,
                ref code,
                ..
            }) if code == "INCORRECT_TOTP" => Error::IncorrectTotp,
            Error::Http(error) if error.status_code() == Some(401) => Error::SessionInvalid,
            error => error,
        })
}

pub(crate) fn encrypt_two_factor_secret(
    secret_code: &str,
    recovery_key: &crypto::Key,
    code: &str,
) -> Result<EnableTwoFactorRequest> {
    let encrypted = secretbox::encrypt(&b64::decode(secret_code)?, recovery_key);

    Ok(EnableTwoFactorRequest {
        code: code.to_string(),
        encrypted_two_factor_secret: b64::encode(&encrypted.encrypted_data),
        two_factor_secret_decryption_nonce: b64::encode(encrypted.nonce.as_bytes()),
    })
}

pub async fn disable_two_factor(session: &Session) -> Result<()> {
    client::disable_two_factor(&session.api).await
}

pub async fn passkey_management_url(session: &Session) -> Result<String> {
    passkey_management_url_with_key(&session.api, &session.recovery_key).await
}

pub(crate) async fn passkey_management_url_with_key(
    api: &Api,
    recovery_key: &crypto::Key,
) -> Result<String> {
    if !client::two_factor_recovery_status(api)
        .await?
        .is_passkey_recovery_enabled
    {
        let secret = crypto::Key::generate();
        let encrypted = secretbox::encrypt(secret.as_bytes(), recovery_key);
        let request = ConfigurePasskeyRecoveryRequest {
            secret: b64::encode(secret.as_bytes()),
            user_secret_cipher: b64::encode(&encrypted.encrypted_data),
            user_secret_nonce: b64::encode(encrypted.nonce.as_bytes()),
        };
        client::configure_passkey_recovery(api, &request).await?;
    }
    let response = client::accounts_token(api).await?;
    Ok(format!(
        "{}/passkeys?token={}",
        response.accounts_url,
        urlencoding::encode(&response.accounts_token)
    ))
}

pub async fn setup_srp(
    session: &Session,
    password: &str,
    key_attributes: &KeyAttributes,
) -> Result<()> {
    let kek = auth::derive_kek(
        password,
        &key_attributes.kek_salt,
        key_attributes.mem_limit,
        key_attributes.ops_limit,
    )?;
    auth::decrypt_keys_only(&kek, key_attributes)?;
    setup_srp_with_kek(&session.api, &kek).await
}

pub async fn disable_email_mfa_with_password(session: &Session, password: &str) -> Result<()> {
    let setup = async {
        let key_attributes = client::session_validity(&session.api)
            .await?
            .key_attributes
            .ok_or(Error::MissingKeyAttributes)?;
        setup_srp(session, password, &key_attributes).await
    }
    .await;
    set_email_mfa(session, false)
        .await
        .or_else(|error| setup.and(Err(error)))
}

pub(crate) async fn setup_srp_with_kek(api: &Api, kek: &[u8]) -> Result<()> {
    let srp_user_id = Uuid::new_v4();
    let srp = auth::generate_srp_setup(kek, &srp_user_id.to_string())?;
    signup::register_srp(api, srp_user_id, &srp).await
}

pub async fn change_password(
    session: &Session,
    password: &str,
    key_attributes: &KeyAttributes,
    log_out_other_devices: bool,
) -> Result<KeyAttributes> {
    change_password_with_strength(
        &session.api,
        &session.master_key,
        password,
        key_attributes,
        log_out_other_devices,
        auth::KeyDerivationStrength::Sensitive,
    )
    .await
}

pub(crate) async fn change_password_with_strength(
    api: &Api,
    master_key: &crypto::Key,
    password: &str,
    key_attributes: &KeyAttributes,
    log_out_other_devices: bool,
    key_derivation_strength: auth::KeyDerivationStrength,
) -> Result<KeyAttributes> {
    let (updated_key_attributes, login_key) =
        auth::generate_key_attributes_for_new_password_with_strength(
            master_key,
            key_attributes,
            password,
            key_derivation_strength,
        )?;
    let srp_user_id = Uuid::new_v4();
    let srp_setup = auth::generate_srp_setup_with_login_key(&login_key, &srp_user_id.to_string())?;
    let (srp_session, setup_id, srp_m1) =
        signup::begin_srp_setup(api, srp_user_id, &srp_setup).await?;
    let response = client::post_srp_update(
        api,
        &UpdateSrpAndKeysRequest {
            setup_id: setup_id.to_string(),
            srp_m1,
            updated_key_attr: UpdatedKeyAttr::from(&updated_key_attributes),
            log_out_other_devices,
        },
    )
    .await?;
    srp_session.verify_m2(&b64::decode(&response.srp_m2)?)?;
    Ok(updated_key_attributes)
}

pub async fn change_email(session: &Session, email: &str, ott: &str) -> Result<()> {
    #[derive(Serialize)]
    struct Request<'a> {
        email: &'a str,
        ott: &'a str,
    }

    session
        .api
        .post("/users/change-email")
        .json(&Request { email, ott })
        .send()
        .await?
        .error_for_code()
        .await
        .map_err(|error| match error {
            http::Error::Api {
                status: 401,
                ref code,
                ..
            } if code == "INCORRECT_OTT" => Error::IncorrectEmailVerificationCode,
            error if error.status_code() == Some(401) => Error::SessionInvalid,
            error if error.status_code() == Some(403) => Error::EmailAlreadyInUse,
            error if error.status_code() == Some(410) => Error::EmailVerificationCodeExpired,
            error if error.status_code() == Some(429) => Error::EmailVerificationRateLimited,
            error => error.into(),
        })?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use ente_core::{
        crypto::{Key, SecretKey},
        http::{ApiConfig, Auth},
    };
    use mockito::{Matcher, Server};
    use serde_json::json;

    use super::*;

    fn session(origin: String) -> Session {
        let mut config = ApiConfig::new(origin);
        config.auth = Some(Auth::User("token".into()));
        Session::new(
            config,
            1,
            Key::generate(),
            Key::generate(),
            SecretKey::generate(),
            None,
        )
        .unwrap()
    }

    #[tokio::test]
    async fn email_mfa_status_reads_the_profile_and_updates_send_the_flag() {
        let mut server = Server::new_async().await;
        let details = server
            .mock("GET", "/users/details/v2")
            .match_header("x-auth-token", "token")
            .with_body(
                json!({"email": "a@example.org", "profileData": {"isEmailMFAEnabled": true,
                "canDisableEmailMFA": false, "isTwoFactorEnabled": false, "passkeyCount": 0}})
                .to_string(),
            )
            .create_async()
            .await;
        let update = server
            .mock("PUT", "/users/email-mfa")
            .match_body(Matcher::Json(json!({"isEnabled": false})))
            .with_status(409)
            .with_body(r#"{"code":"CONFLICT"}"#)
            .create_async()
            .await;
        let session = session(server.url());
        assert_eq!(
            get_email_mfa_status(&session).await.unwrap(),
            EmailMfaStatus {
                enabled: true,
                can_disable: false
            }
        );
        assert!(matches!(
            set_email_mfa(&session, false).await,
            Err(Error::SrpNotConfigured)
        ));
        details.assert_async().await;
        update.assert_async().await;
    }

    #[tokio::test]
    async fn disabling_with_a_password_retries_after_any_setup_attempt() {
        let generated =
            auth::generate_keys_with_strength("password", auth::KeyDerivationStrength::Interactive)
                .unwrap();
        type Expected = fn(&Result<()>) -> bool;
        let cases: [(&str, usize, usize, Expected); 3] = [
            ("password", 1, 200, |result| result.is_ok()),
            (
                "password",
                1,
                409,
                |result| matches!(result, Err(Error::Http(error)) if error.status_code() == Some(400)),
            ),
            ("wrong", 0, 409, |result| {
                matches!(result, Err(Error::IncorrectPassword))
            }),
        ];
        for (password, setups, retry_status, expected) in cases {
            let mut server = Server::new_async().await;
            let validity = server
                .mock("GET", "/users/session-validity/v2")
                .with_body(
                    json!({"hasSetKeys": true, "keyAttributes": generated.key_attributes})
                        .to_string(),
                )
                .create_async()
                .await;
            let setup = server
                .mock("POST", "/users/srp/setup")
                .with_body(
                    json!({"setupID": Uuid::new_v4(), "srpB": ente_core::b64::encode(&[7; 512])})
                        .to_string(),
                )
                .expect(setups)
                .create_async()
                .await;
            let complete = server
                .mock("POST", "/users/srp/complete")
                .with_status(400)
                .with_body(r#"{"code":"BAD_REQUEST","message":"SRP setup already complete"}"#)
                .expect(setups)
                .create_async()
                .await;
            let retry = server
                .mock("PUT", "/users/email-mfa")
                .match_body(Matcher::Json(json!({"isEnabled": false})))
                .with_status(retry_status)
                .expect(1)
                .create_async()
                .await;
            let result = disable_email_mfa_with_password(&session(server.url()), password).await;
            assert!(expected(&result), "{password} {retry_status}: {result:?}");
            for mock in [validity, setup, complete, retry] {
                mock.assert_async().await;
            }
        }
    }

    #[tokio::test]
    async fn change_email_classifies_verification_failures() {
        type Expected = fn(&Error) -> bool;
        let cases: [(usize, &str, Expected); 5] = [
            (
                401,
                r#"{"code":"INCORRECT_OTT","message":"Incorrect OTT"}"#,
                |error| matches!(error, Error::IncorrectEmailVerificationCode),
            ),
            (401, r#"{"error":"invalid token"}"#, |error| {
                matches!(error, Error::SessionInvalid)
            }),
            (403, "{}", |error| matches!(error, Error::EmailAlreadyInUse)),
            (410, "{}", |error| {
                matches!(error, Error::EmailVerificationCodeExpired)
            }),
            (429, "{}", |error| {
                matches!(error, Error::EmailVerificationRateLimited)
            }),
        ];
        for (status, body, expected) in cases {
            let mut server = Server::new_async().await;
            let change = server
                .mock("POST", "/users/change-email")
                .match_body(Matcher::Json(
                    json!({"email": "b@example.org", "ott": "123456"}),
                ))
                .with_status(status)
                .with_body(body)
                .expect(1)
                .create_async()
                .await;
            let error = change_email(&session(server.url()), "b@example.org", "123456")
                .await
                .unwrap_err();
            assert!(expected(&error), "{status} {body}: {error:?}");
            change.assert_async().await;
        }
    }
}
