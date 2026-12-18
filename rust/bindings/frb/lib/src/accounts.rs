use ente_accounts::security;
use ente_core::crypto::SecretString;
use flutter_rust_bridge::frb;

pub mod types;
pub use types::{AccountsClient, AccountsClientConfig, AccountsError};

use crate::session::Session;
use types::{KeyAttributes, PqKeyAttributes, TwoFactorSecret};

#[frb(sync)]
pub fn create_accounts_client(
    config: AccountsClientConfig,
) -> Result<AccountsClient, AccountsError> {
    Ok(AccountsClient(ente_accounts::AccountsClient::new(
        ente_accounts::AccountsClientConfig {
            origin: config.origin,
            client_package: config.client_package,
            client_version: config.client_version,
            user_agent: config.user_agent,
            auth_token: None,
        },
    )?))
}

pub async fn request_pq_key(session: &Session) -> Result<Option<PqKeyAttributes>, AccountsError> {
    Ok(ente_accounts::pq::request_pq_key(session.as_ref()).await?)
}

#[frb(sync)]
pub fn free_storage(
    total_storage: i64,
    used_storage: i64,
    user_usage: i64,
    member_limit: Option<i64>,
) -> i64 {
    ente_accounts::details::free_storage(total_storage, used_storage, user_usage, member_limit)
}

pub async fn setup_two_factor(session: &Session) -> Result<TwoFactorSecret, AccountsError> {
    security::setup_two_factor(session.as_ref())
        .await
        .map_err(Into::into)
}

pub async fn enable_two_factor(
    session: &Session,
    secret: String,
    code: String,
) -> Result<(), AccountsError> {
    security::enable_two_factor(session.as_ref(), &secret, &code)
        .await
        .map_err(Into::into)
}

pub async fn disable_two_factor(session: &Session) -> Result<(), AccountsError> {
    security::disable_two_factor(session.as_ref())
        .await
        .map_err(Into::into)
}

impl Session {
    pub async fn account_details_json(&self) -> Result<String, AccountsError> {
        let details = ente_accounts::details::get(self.as_ref()).await?;
        serde_json::to_string(&details).map_err(|error| ente_accounts::Error::from(error).into())
    }

    pub async fn change_email(&self, email: String, ott: String) -> Result<(), AccountsError> {
        security::change_email(self.as_ref(), &email, &ott)
            .await
            .map_err(Into::into)
    }

    pub async fn change_password(
        &self,
        password: String,
        key_attributes: KeyAttributes,
        log_out_other_devices: bool,
    ) -> Result<KeyAttributes, AccountsError> {
        security::change_password(
            self.as_ref(),
            &SecretString::new(password),
            &key_attributes,
            log_out_other_devices,
        )
        .await
        .map_err(Into::into)
    }

    pub async fn set_email_mfa(&self, enabled: bool) -> Result<(), AccountsError> {
        security::set_email_mfa(self.as_ref(), enabled)
            .await
            .map_err(Into::into)
    }

    pub async fn setup_srp(
        &self,
        password: String,
        key_attributes: KeyAttributes,
    ) -> Result<(), AccountsError> {
        security::setup_srp(self.as_ref(), &password, &key_attributes)
            .await
            .map_err(Into::into)
    }

    pub async fn passkey_management_url(&self) -> Result<String, AccountsError> {
        security::passkey_management_url(self.as_ref())
            .await
            .map_err(Into::into)
    }
}
