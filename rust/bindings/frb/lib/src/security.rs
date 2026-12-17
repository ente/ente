use crate::{
    accounts::{AccountsError, types::KeyAttributes},
    session::Session,
};
use ente_accounts::{models::TwoFactorSecret, security};

pub async fn change_email(
    session: &Session,
    email: String,
    ott: String,
) -> Result<(), AccountsError> {
    security::change_email(session.as_ref(), &email, &ott)
        .await
        .map_err(Into::into)
}

pub async fn set_email_mfa(session: &Session, enabled: bool) -> Result<(), AccountsError> {
    security::set_email_mfa(session.as_ref(), enabled)
        .await
        .map_err(Into::into)
}

pub async fn setup_srp(
    session: &Session,
    password: String,
    key_attributes: KeyAttributes,
) -> Result<(), AccountsError> {
    security::setup_srp(session.as_ref(), &password, &key_attributes)
        .await
        .map_err(Into::into)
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

pub async fn passkey_management_url(session: &Session) -> Result<String, AccountsError> {
    security::passkey_management_url(session.as_ref())
        .await
        .map_err(Into::into)
}
