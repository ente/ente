use ente_accounts::{
    AuthenticatedAccount,
    sessions::{self, SessionKeyAttributes},
};
use ente_core::{
    Session, b64,
    crypto::Key,
    http::{ApiConfig, Auth},
};
use ente_test_support::TestResult;

pub fn open_session(
    endpoint: &str,
    account: &AuthenticatedAccount,
    user_agent: Option<&str>,
) -> TestResult<Session> {
    let keys = &account.key_attributes;
    Ok(sessions::open(
        ApiConfig {
            origin: endpoint.into(),
            client_package: Some("io.ente.photos".into()),
            client_version: None,
            user_agent: user_agent.map(str::to_owned),
            auth: Some(Auth::User(b64::encode_url_safe(&account.secrets.token))),
        },
        account.user_id,
        Key::try_from_slice(&account.secrets.master_key)?,
        &SessionKeyAttributes {
            public_key: keys.public_key.clone(),
            encrypted_secret_key: keys.encrypted_secret_key.clone(),
            secret_key_decryption_nonce: keys.secret_key_decryption_nonce.clone(),
            recovery_key_encrypted_with_master_key: keys
                .recovery_key_encrypted_with_master_key
                .clone()
                .ok_or("missing encrypted recovery key")?,
            recovery_key_decryption_nonce: keys
                .recovery_key_decryption_nonce
                .clone()
                .ok_or("missing recovery key nonce")?,
            pq_key_attributes: keys.pq_key_attributes.clone(),
        },
    )?)
}
