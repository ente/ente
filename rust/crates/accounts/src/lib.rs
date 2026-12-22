pub mod admin;
pub mod auth;
pub mod client;
pub mod deletion;
pub mod details;
pub mod error;
pub mod family;
pub mod lifecycle;
pub mod login;
pub mod models;
pub mod pq;
pub mod referrals;
pub mod security;
pub mod sessions;
pub mod signup;
#[cfg(not(target_arch = "wasm32"))]
pub mod store;
pub mod types;

#[cfg(test)]
mod test_support;

pub use auth::KeyAttributes;
pub use client::AccountsClient;
pub use error::{Error, Result};
pub use lifecycle::{
    ChangePasswordParams, CheckSessionValidityParams, RecoveryKeyResult, SessionValidity,
    TwoFactorSetup,
};
pub use types::{AccountSecrets, AccountsClientConfig, AuthenticatedAccount, DEFAULT_API_ORIGIN};
