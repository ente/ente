#![cfg(test)]
#![cfg(feature = "museum")]

use ente_accounts::{
    AccountsClient, AccountsClientConfig, AuthenticatedAccount, ChangePasswordParams,
    CheckSessionValidityParams, Error, SessionValidity, TwoFactorSetup,
    auth::{SrpSession, derive_kek, derive_srp_login_key},
    lifecycle::{
        change_password, check_session_validity, enable_two_factor, passkey_management_url,
        recover_two_factor,
    },
    login::{
        LoginFlow, LoginStep, recover_account, unlock, unlock_for_login, unlock_with_master_key,
        unlock_with_password,
    },
    models::TwoFactorType,
    pq::request_pq_key,
    security::{EmailMfaStatus, change_email, get_email_mfa_status, set_email_mfa, setup_srp},
    signup::Signup,
};
use ente_core::{b64, crypto::SecretVec};
use ente_test_support::account_fixture::{
    TestAccount, create_account, create_account_without_srp, current_totp,
};
use ente_test_support::{HARDCODED_OTT, HARDCODED_OTT_EMAIL_SUFFIX, Museum, TestResult};
use uuid::Uuid;
use zeroize::Zeroizing;

#[test]
fn accounts() -> TestResult {
    Museum::run(|museum| tokio::runtime::Runtime::new()?.block_on(run(museum)))
}

async fn run(museum: &Museum) -> TestResult {
    let endpoint = museum.endpoint();
    let email = format!(
        "accounts-e2e-{}{HARDCODED_OTT_EMAIL_SUFFIX}",
        Uuid::new_v4()
    );
    let password = format!("Accounts-{}!", Uuid::new_v4().simple());
    let client = accounts_client(endpoint);
    client.send_otp(&email, "signup", false).await?;
    let response = client
        .verify_email(&email, HARDCODED_OTT, Some("testAccount"))
        .await?;
    let created = Signup::verified(email.clone(), response)?
        .prepare(&client, &password)
        .await?
        .finish(&client)
        .await?;
    let pq_key = created
        .key_attributes
        .pq_key_attributes
        .clone()
        .ok_or("Museum should store the PQ key at sign-up")?;
    let setup = TwoFactorSetup::start(
        &client,
        &created.secrets.master_key,
        &created.key_attributes,
    )
    .await?;
    setup
        .enable(&client, &current_totp(&setup.secret_code)?)
        .await?;

    let login_client = accounts_client(endpoint);
    let (mut flow, mut step) = LoginFlow::start(&login_client, email.clone()).await?;
    let login = loop {
        step = match step {
            LoginStep::EmailCode => flow.submit_code(&login_client, HARDCODED_OTT).await?,
            LoginStep::Password => flow.submit_password(&login_client, &password).await?,
            LoginStep::SecondFactor { totp: true, .. } => {
                flow.submit_code(&login_client, &current_totp(&setup.secret_code)?)
                    .await?
            }
            LoginStep::SecondFactor { .. } => panic!("expected authenticator verification"),
            LoginStep::Complete(account) => break account,
        };
    };
    assert_eq!(login.user_id, created.user_id);
    assert_eq!(login.secrets.master_key, created.secrets.master_key);
    assert_eq!(
        login.key_attributes.pq_key_attributes.as_ref(),
        Some(&pq_key)
    );
    assert_eq!(client.email().await.unwrap(), email);
    assert!(client.get_two_factor_status().await.unwrap());
    let recovery_client = accounts_client(endpoint);
    recovery_client.send_otp(&email, "login", false).await?;
    let pending = recovery_client
        .verify_email(&email, HARDCODED_OTT, None)
        .await?;
    let session = pending.get_two_factor_session_id().unwrap();
    let envelope = recovery_client
        .get_two_factor_recovery(session, TwoFactorType::Totp)
        .await?;
    let recovered = recover_two_factor(
        &recovery_client,
        TwoFactorType::Totp,
        session,
        &envelope,
        &created.recovery_key,
    )
    .await?;
    assert_eq!(recovered.id, created.user_id);
    assert!(recovered.pq_encrypted_token.is_some());
    assert!(recovered.encrypted_token.is_none());
    let response = recovered.into();
    let recovered = unlock_with_password(&response, &password)?;
    let restored = unlock_with_master_key(&response, &created.secrets.master_key)?;
    assert_eq!(restored.secrets.token, recovered.secrets.token);
    assert_eq!(restored.recovery_key, recovered.recovery_key);
    let recovery_client =
        recovery_client.with_auth_token(b64::encode_url_safe(&recovered.secrets.token));
    assert_eq!(recovery_client.email().await?, email);
    assert!(!recovery_client.get_two_factor_status().await?);
    assert_eq!(recovered.secrets.master_key, created.secrets.master_key);

    let original_srp_attributes = client.get_srp_attributes(&email).await?;
    let kek = derive_kek(
        &password,
        &original_srp_attributes.kek_salt,
        original_srp_attributes.mem_limit,
        original_srp_attributes.ops_limit,
    )?;
    let login_key = derive_srp_login_key(&kek)?;
    let mut srp_session = SrpSession::new(
        &original_srp_attributes.srp_user_id.to_string(),
        &b64::decode(&original_srp_attributes.srp_salt)?,
        &login_key,
    )?;
    let srp_session_response = client
        .create_srp_session(
            &original_srp_attributes.srp_user_id,
            &srp_session.public_a(),
        )
        .await?;
    let proof = srp_session.compute_m1(&b64::decode(&srp_session_response.srp_b)?)?;
    let expired_session_age_micros = 31 * 60 * 1_000_000;
    museum.execute_sql(&format!(
        "UPDATE srp_sessions SET created_at = now_utc_micro_seconds() - {expired_session_age_micros} WHERE id = '{}'",
        srp_session_response.session_id,
    ))?;
    assert!(matches!(
        client
            .verify_srp_session(
                &original_srp_attributes.srp_user_id,
                &srp_session_response.session_id,
                &proof,
            )
            .await,
        Err(Error::SrpSessionExpired)
    ));

    let new_password = format!("Changed-{}!", Uuid::new_v4().simple());
    let foreign_key = ente_core::crypto::Key::generate();
    assert!(matches!(
        change_password(
            &recovery_client,
            ChangePasswordParams {
                password: Zeroizing::new(new_password.clone()),
                master_key: SecretVec::new(foreign_key.as_bytes().to_vec()),
                key_attributes: recovered.key_attributes.clone(),
                log_out_other_devices: false,
            },
        )
        .await,
        Err(Error::InvalidKeyAttributes)
    ));
    let unchanged_client = accounts_client(endpoint);
    let (response, kek) = unchanged_client
        .login_with_srp(&password, &original_srp_attributes)
        .await?;
    let unchanged_login = unlock(&response, &kek)?;
    assert_eq!(
        unchanged_login.secrets.master_key,
        created.secrets.master_key
    );
    assert!(matches!(
        unchanged_client
            .login_with_srp(&new_password, &original_srp_attributes)
            .await,
        Err(Error::IncorrectPassword)
    ));

    let changed = change_password(
        &recovery_client,
        ChangePasswordParams {
            password: Zeroizing::new(new_password.clone()),
            master_key: SecretVec::new(recovered.secrets.master_key.clone()),
            key_attributes: recovered.key_attributes.clone(),
            log_out_other_devices: false,
        },
    )
    .await?;
    assert!(matches!(
        check_session_validity(
            &recovery_client,
            CheckSessionValidityParams {
                email: email.clone(),
                local_srp_attributes: None,
            },
        )
        .await?,
        SessionValidity::ValidButPasswordChanged { updated_key_attributes, .. }
            if updated_key_attributes.kek_salt == changed.kek_salt
    ));
    let validity = check_session_validity(
        &client,
        CheckSessionValidityParams {
            email: email.clone(),
            local_srp_attributes: Some(original_srp_attributes),
        },
    )
    .await?;
    let SessionValidity::ValidButPasswordChanged {
        updated_key_attributes,
        updated_srp_attributes,
    } = validity
    else {
        panic!("existing session did not detect the password change");
    };
    assert_eq!(updated_key_attributes.kek_salt, changed.kek_salt);

    let login_client = accounts_client(endpoint);
    assert!(matches!(
        login_client
            .login_with_srp(&password, &updated_srp_attributes)
            .await,
        Err(Error::IncorrectPassword)
    ));
    let (response, kek) = login_client
        .login_with_srp(&new_password, &updated_srp_attributes)
        .await?;
    assert!(response.pq_encrypted_token.is_some());
    assert!(response.encrypted_token.is_none());
    let changed_login = unlock(&response, &kek)?;
    assert_eq!(changed_login.secrets.master_key, created.secrets.master_key);
    login_client.send_otp(&email, "login", false).await?;
    let response = login_client
        .verify_email(&email, HARDCODED_OTT, None)
        .await?;
    let recovered = recover_account(&response, &created.recovery_key)?;
    assert_eq!(recovered.secrets.secret_key, created.secrets.secret_key);
    let recovered_client =
        login_client.with_auth_token(b64::encode_url_safe(&recovered.secrets.token));
    assert_eq!(recovered_client.email().await?, email);

    let reset_password = format!("Reset-{}!", Uuid::new_v4().simple());
    change_password(
        &recovered_client,
        ChangePasswordParams {
            password: Zeroizing::new(reset_password.clone()),
            master_key: SecretVec::new(recovered.secrets.master_key.clone()),
            key_attributes: recovered.key_attributes.clone(),
            log_out_other_devices: true,
        },
    )
    .await?;
    assert!(matches!(
        check_session_validity(
            &client,
            CheckSessionValidityParams {
                email: email.clone(),
                local_srp_attributes: Some(updated_srp_attributes),
            },
        )
        .await?,
        SessionValidity::Invalid
    ));
    assert_eq!(recovered_client.email().await?, email);
    let reset_srp_attributes = login_client.get_srp_attributes(&email).await?;
    let (response, kek) = login_client
        .login_with_srp(&reset_password, &reset_srp_attributes)
        .await?;
    assert_eq!(
        unlock(&response, &kek)?.secrets.master_key,
        created.secrets.master_key
    );

    let recovery_key = hex::decode(&created.recovery_key)?;
    let passkey_url = passkey_management_url(&recovered_client, &recovery_key).await?;
    assert!(passkey_url.contains("/passkeys?token="));
    assert!(
        recovered_client
            .get_two_factor_recovery_status()
            .await?
            .is_passkey_recovery_enabled
    );
    let session = account_session(endpoint, &recovered, None)?;
    ente_accounts::deletion::get_delete_challenge(&session).await?;
    assert_eq!(request_pq_key(&session).await?.as_ref(), Some(&pq_key));
    let session = account_session(endpoint, &recovered, Some(&pq_key))?;
    let served: serde_json::Value = session
        .api
        .get("/users/delete-challenge")
        .query(session.pq_marker())
        .send()
        .await?
        .error_for_code()
        .await?
        .json()
        .await?;
    assert!(served["pqEncryptedChallenge"].is_string());
    assert!(served["encryptedChallenge"].is_null());
    let challenge = ente_accounts::deletion::get_delete_challenge(&session).await?;
    ente_accounts::deletion::delete_account(&session, &challenge, "not_listed", None).await?;
    Ok(())
}

fn account_session(
    endpoint: &str,
    account: &AuthenticatedAccount,
    pq_key: Option<&ente_core::pq::KeyAttributes>,
) -> TestResult<ente_core::Session> {
    let master_key = ente_core::crypto::Key::try_from_slice(&account.secrets.master_key)?;
    let pq_secret_key = pq_key.map(|key| key.unlock(&master_key)).transpose()?;
    Ok(ente_core::Session::new(
        ente_core::http::ApiConfig {
            auth: Some(ente_core::http::Auth::User(b64::encode_url_safe(
                &account.secrets.token,
            ))),
            client_package: Some("io.ente.photos".into()),
            ..ente_core::http::ApiConfig::new(endpoint.to_string())
        },
        account.user_id,
        master_key,
        ente_core::crypto::Key::try_from_slice(&hex::decode(&account.recovery_key)?)?,
        ente_core::crypto::SecretKey::try_from_slice(&account.secrets.secret_key)?,
        pq_secret_key,
    )?)
}

#[test]
fn email_login_registers_missing_srp() -> TestResult {
    Museum::run(|museum| tokio::runtime::Runtime::new()?.block_on(run_srp_registration(museum)))
}

async fn run_srp_registration(museum: &Museum) -> TestResult {
    let endpoint = museum.endpoint();
    let account = create_account_without_srp(endpoint, "srp-registration").await?;
    let client = accounts_client(endpoint);
    let email = &account.email;
    client.send_otp(email, "login", false).await?;
    let response = client.verify_email(email, HARDCODED_OTT, None).await?;
    let unlocked =
        unlock_for_login(&client, &response, &account.password, None, Some(email)).await?;
    assert_eq!(unlocked.secrets.master_key, account.master_key);

    let attributes = client.get_srp_attributes(email).await?;
    let (response, kek) = client
        .login_with_srp(&account.password, &attributes)
        .await?;
    let unlocked = unlock_for_login(&client, &response, "", Some(kek), Some(email)).await?;
    assert_eq!(unlocked.user_id, account.user_id);
    Ok(())
}

#[test]
fn send_otp_reports_rate_limit() -> TestResult {
    Museum::run(|museum| tokio::runtime::Runtime::new()?.block_on(run_send_otp_rate_limit(museum)))
}

async fn run_send_otp_rate_limit(museum: &Museum) -> TestResult {
    let endpoint = museum.endpoint();
    let account = create_account_without_srp(endpoint, "otp-rate-limit").await?;
    let user_id = account.user_id;
    museum.execute_sql(&format!(
        "INSERT INTO otts (email_hash, app, ott, creation_time, expiration_time)
         SELECT users.email_hash, 'photos', lpad(seed.code::text, 6, '0'),
                now_utc_micro_seconds() - 60 * 1000000,
                now_utc_micro_seconds() + 59 * 60 * 1000000::bigint
         FROM users CROSS JOIN generate_series(1, 10) AS seed(code)
         WHERE users.user_id = {user_id}",
    ))?;
    let resend = accounts_client(endpoint)
        .send_otp(&account.email, "login", false)
        .await;
    assert!(
        matches!(resend, Err(Error::EmailVerificationRateLimited)),
        "expected email code rate limit, got {resend:?}",
    );
    Ok(())
}

#[test]
fn security_settings() -> TestResult {
    Museum::run(|museum| tokio::runtime::Runtime::new()?.block_on(run_security_settings(museum)))
}

async fn run_security_settings(museum: &Museum) -> TestResult {
    let endpoint = museum.endpoint();
    let account = create_account(endpoint, "security").await?;
    let session = fixture_session(endpoint, &account)?;
    let client = accounts_client(endpoint).with_auth_token(account.auth_token.clone());
    let first_step = |email: String| async move {
        LoginFlow::prepare(&accounts_client(endpoint), email)
            .await
            .map(|(_, step)| step)
    };
    assert_eq!(
        get_email_mfa_status(&session).await?,
        EmailMfaStatus {
            enabled: false,
            can_disable: true
        }
    );
    assert!(matches!(
        first_step(account.email.clone()).await?,
        LoginStep::Password
    ));
    set_email_mfa(&session, true).await?;
    assert!(get_email_mfa_status(&session).await?.enabled);
    assert!(matches!(
        first_step(account.email.clone()).await?,
        LoginStep::EmailCode
    ));
    set_email_mfa(&session, false).await?;
    assert!(!get_email_mfa_status(&session).await?.enabled);
    assert!(matches!(
        first_step(account.email.clone()).await?,
        LoginStep::Password
    ));

    let unconfigured_email = format!(
        "security-no-srp-{}{HARDCODED_OTT_EMAIL_SUFFIX}",
        Uuid::new_v4()
    );
    let unconfigured = accounts_client(endpoint);
    unconfigured
        .send_otp(&unconfigured_email, "signup", false)
        .await?;
    let verified = unconfigured
        .verify_email(&unconfigured_email, HARDCODED_OTT, None)
        .await?;
    let unconfigured_token = verified.token.ok_or("signup should return a token")?;
    unconfigured
        .with_auth_token(unconfigured_token.clone())
        .set_user_key_attributes(account.key_attributes.clone())
        .await?;
    let unconfigured = fixture_session(
        endpoint,
        &TestAccount {
            user_id: verified.id,
            auth_token: unconfigured_token,
            ..account.clone()
        },
    )?;
    set_email_mfa(&unconfigured, true).await?;
    assert_eq!(
        get_email_mfa_status(&unconfigured).await?,
        EmailMfaStatus {
            enabled: true,
            can_disable: false
        }
    );
    assert!(matches!(
        set_email_mfa(&unconfigured, false).await,
        Err(Error::SrpNotConfigured)
    ));
    assert!(matches!(
        setup_srp(&unconfigured, "not the password", &account.key_attributes).await,
        Err(Error::IncorrectPassword)
    ));
    assert!(!get_email_mfa_status(&unconfigured).await?.can_disable);
    setup_srp(&unconfigured, &account.password, &account.key_attributes).await?;
    set_email_mfa(&unconfigured, false).await?;
    assert_eq!(
        get_email_mfa_status(&unconfigured).await?,
        EmailMfaStatus {
            enabled: false,
            can_disable: true
        }
    );
    let login_client = accounts_client(endpoint);
    let attributes = login_client.get_srp_attributes(&unconfigured_email).await?;
    let (response, _) = login_client
        .login_with_srp(&account.password, &attributes)
        .await?;
    assert_eq!(response.id, verified.id);

    let setup =
        TwoFactorSetup::start(&client, &account.master_key, &account.key_attributes).await?;
    assert!(matches!(
        enable_two_factor(
            &client,
            &setup.secret_code,
            &account.recovery_key,
            "invalid"
        )
        .await,
        Err(Error::IncorrectTotp)
    ));
    setup
        .enable(&client, &current_totp(&setup.secret_code)?)
        .await?;
    assert!(client.get_two_factor_status().await?);
    client.disable_two_factor().await?;
    assert!(!client.get_two_factor_status().await?);

    assert!(matches!(
        client.send_otp(&unconfigured_email, "change", false).await,
        Err(Error::EmailAlreadyInUse)
    ));
    let new_email = format!(
        "security-changed-{}{HARDCODED_OTT_EMAIL_SUFFIX}",
        Uuid::new_v4()
    );
    client.send_otp(&new_email, "change", false).await?;
    let ott = museum.query_sql("SELECT ott FROM otts")?;
    let wrong = format!("{:06}", (ott.parse::<u32>()? + 1) % 1_000_000);
    assert!(matches!(
        change_email(&session, &new_email, &wrong).await,
        Err(Error::IncorrectEmailVerificationCode)
    ));
    change_email(&session, &new_email, &ott).await?;
    assert!(matches!(
        change_email(&session, &new_email, &ott).await,
        Err(Error::EmailVerificationCodeExpired)
    ));
    assert_eq!(client.email().await?, new_email);
    assert!(matches!(
        client.get_srp_attributes(&account.email).await,
        Err(Error::SrpNotConfigured)
    ));
    let (mut flow, step) = LoginFlow::prepare(&login_client, new_email).await?;
    assert!(matches!(step, LoginStep::Password));
    let LoginStep::Complete(login) = flow
        .submit_password(&login_client, &account.password)
        .await?
    else {
        panic!("login with the new email should not need a second factor");
    };
    assert_eq!(login.user_id, account.user_id);
    assert_eq!(login.secrets.master_key, account.master_key);

    client.logout().await?;
    assert!(matches!(
        enable_two_factor(
            &client,
            &setup.secret_code,
            &account.recovery_key,
            "invalid"
        )
        .await,
        Err(Error::SessionInvalid)
    ));
    assert!(matches!(
        change_email(&session, &account.email, HARDCODED_OTT).await,
        Err(Error::SessionInvalid)
    ));
    client.logout().await?;
    Ok(())
}

fn fixture_session(endpoint: &str, account: &TestAccount) -> TestResult<ente_core::Session> {
    Ok(ente_core::Session::new(
        ente_core::http::ApiConfig {
            auth: Some(ente_core::http::Auth::User(account.auth_token.clone())),
            client_package: Some("io.ente.photos".into()),
            ..ente_core::http::ApiConfig::new(endpoint.into())
        },
        account.user_id,
        ente_core::crypto::Key::try_from_slice(&account.master_key)?,
        ente_core::crypto::Key::try_from_slice(&account.recovery_key)?,
        ente_core::crypto::SecretKey::try_from_slice(&account.secret_key)?,
        None,
    )?)
}

fn accounts_client(endpoint: &str) -> AccountsClient {
    AccountsClient::new(
        AccountsClientConfig::new("io.ente.photos")
            .with_origin(endpoint)
            .with_user_agent("ente-accounts-e2e"),
    )
    .unwrap()
}
