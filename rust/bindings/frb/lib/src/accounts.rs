use flutter_rust_bridge::frb;

pub mod types;
pub use types::{AccountsClient, AccountsClientConfig, AccountsError};

use crate::session::Session;
use types::PqKeyAttributes;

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
