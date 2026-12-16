use ente_accounts::{
    AccountsClient, AccountsClientConfig, KeyAttributes,
    auth::{SrpSession, generate_srp_setup_with_login_key},
    models::SetupSrpRequest,
};
use ente_core::b64;
use ente_core::crypto::{Key, SecretKey, kdf, secretbox};
use ente_test_support::{HARDCODED_OTT, HARDCODED_OTT_EMAIL_SUFFIX, account_fixture};
use uuid::Uuid;

use super::{CLIENT_PACKAGE, USER_AGENT};

const SRP_A_LEN: usize = 512;

pub struct TestAccount {
    pub email: String,
    pub user_id: i64,
    pub auth_token: String,
    pub master_key: Vec<u8>,
}

pub async fn log_in_again(endpoint: &str, account: &TestAccount) -> TestAccount {
    let client = AccountsClient::new(
        AccountsClientConfig::new(CLIENT_PACKAGE)
            .with_origin(endpoint)
            .with_user_agent(USER_AGENT),
    )
    .unwrap();
    client
        .send_otp(&account.email, "login", false)
        .await
        .unwrap();
    let verification = client
        .verify_email(&account.email, HARDCODED_OTT, None)
        .await
        .unwrap();
    let unlocked =
        ente_accounts::login::unlock_with_master_key(&verification, &account.master_key).unwrap();
    TestAccount {
        email: account.email.clone(),
        user_id: account.user_id,
        auth_token: b64::encode_url_safe(&unlocked.secrets.token),
        master_key: unlocked.secrets.master_key.clone(),
    }
}

pub async fn create_account(endpoint: &str, email_prefix: &str) -> TestAccount {
    let email = format!(
        "{email_prefix}-{}{HARDCODED_OTT_EMAIL_SUFFIX}",
        Uuid::new_v4()
    );
    let client = AccountsClient::new(
        AccountsClientConfig::new(CLIENT_PACKAGE)
            .with_origin(endpoint)
            .with_user_agent(USER_AGENT),
    )
    .unwrap();
    client.send_otp(&email, "signup", false).await.unwrap();
    let verification = client
        .verify_email(&email, HARDCODED_OTT, Some("testAccount"))
        .await
        .unwrap();
    let auth_token = verification.token.expect("signup should return a token");
    client.set_auth_token(Some(auth_token.clone()));

    let kek = Key::try_from_slice(&b64::decode(account_fixture::KEK).unwrap()).unwrap();
    let master_key = Key::generate();
    let recovery_key = Key::generate();
    let secret_key = SecretKey::generate();
    let public_key = secret_key.public_key();
    let encrypted_master_key = secretbox::encrypt(master_key.as_bytes(), &kek);
    let encrypted_secret_key = secretbox::encrypt(secret_key.as_bytes(), &master_key);
    let encrypted_master_with_recovery = secretbox::encrypt(master_key.as_bytes(), &recovery_key);
    let encrypted_recovery_with_master = secretbox::encrypt(recovery_key.as_bytes(), &master_key);
    let key_attributes = KeyAttributes {
        kek_salt: account_fixture::KEK_SALT.into(),
        encrypted_key: b64::encode(&encrypted_master_key.encrypted_data),
        key_decryption_nonce: b64::encode(encrypted_master_key.nonce.as_bytes()),
        public_key: b64::encode(public_key.as_bytes()),
        encrypted_secret_key: b64::encode(&encrypted_secret_key.encrypted_data),
        secret_key_decryption_nonce: b64::encode(encrypted_secret_key.nonce.as_bytes()),
        mem_limit: account_fixture::MEM_LIMIT,
        ops_limit: account_fixture::OPS_LIMIT,
        master_key_encrypted_with_recovery_key: Some(b64::encode(
            &encrypted_master_with_recovery.encrypted_data,
        )),
        master_key_decryption_nonce: Some(b64::encode(
            encrypted_master_with_recovery.nonce.as_bytes(),
        )),
        recovery_key_encrypted_with_master_key: Some(b64::encode(
            &encrypted_recovery_with_master.encrypted_data,
        )),
        recovery_key_decryption_nonce: Some(b64::encode(
            encrypted_recovery_with_master.nonce.as_bytes(),
        )),
        pq_key_attributes: None,
    };
    client
        .set_user_key_attributes(key_attributes)
        .await
        .unwrap();

    let srp_user_id = Uuid::new_v4();
    let login_key = kdf::derive_login_key(&kek);
    let srp_setup =
        generate_srp_setup_with_login_key(&login_key, &srp_user_id.to_string()).unwrap();
    let mut srp_session = SrpSession::new(
        &srp_user_id.to_string(),
        &srp_setup.srp_salt,
        &srp_setup.login_sub_key,
    )
    .unwrap();
    let response = client
        .setup_srp(&SetupSrpRequest {
            srp_user_id: srp_user_id.to_string(),
            srp_salt: b64::encode(&srp_setup.srp_salt),
            srp_verifier: b64::encode(&srp_setup.srp_verifier),
            srp_a: b64::encode(&pad_left(&srp_session.public_a(), SRP_A_LEN)),
        })
        .await
        .unwrap();
    let srp_m1 = b64::encode(
        &srp_session
            .compute_m1(&b64::decode(&response.srp_b).unwrap())
            .unwrap(),
    );
    let complete = client
        .complete_srp_setup(&response.setup_id, &srp_m1)
        .await
        .unwrap();
    srp_session
        .verify_m2(&b64::decode(&complete.srp_m2).unwrap())
        .unwrap();

    TestAccount {
        email,
        user_id: verification.id,
        auth_token,
        master_key: master_key.as_bytes().to_vec(),
    }
}

fn pad_left(data: &[u8], len: usize) -> Vec<u8> {
    let mut padded = vec![0; len.saturating_sub(data.len())];
    padded.extend_from_slice(data);
    padded
}
