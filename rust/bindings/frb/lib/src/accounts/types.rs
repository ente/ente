use ente_accounts::{AccountsClient as InnerClient, Error, auth, lifecycle, login, signup};
pub use ente_accounts::{
    auth::KeyAttributes,
    models::{AuthResponse, TwoFactorRecoveryResponse, TwoFactorSecret, TwoFactorType},
};
pub use ente_core::pq::KeyAttributes as PqKeyAttributes;
use ente_core::{b64, crypto::SecretVec};
use flutter_rust_bridge::frb;

#[frb(non_opaque)]
pub enum AccountsError {
    NotRegistered,
    AlreadyRegistered,
    SignupIncomplete,
    EmailAlreadyInUse,
    SrpNotConfigured,
    IncorrectPassword,
    IncorrectRecoveryKey,
    MalformedRecoveryKey,
    IncorrectEmailCode,
    EmailCodeExpired,
    EmailCodeRateLimited,
    IncorrectTotp,
    TotpRateLimited,
    SessionExpired,
    SessionInvalid,
    TwoFactorRecoveryNotConfigured,
    KeyDerivation,
    Network { timeout: bool },
    Other { message: String },
}

impl From<Error> for AccountsError {
    fn from(error: Error) -> Self {
        match error {
            Error::NotRegistered => Self::NotRegistered,
            Error::AlreadyRegistered | Error::AccountAlreadyExists => Self::AlreadyRegistered,
            Error::SignupIncomplete => Self::SignupIncomplete,
            Error::EmailAlreadyInUse => Self::EmailAlreadyInUse,
            Error::SrpNotConfigured => Self::SrpNotConfigured,
            Error::IncorrectPassword => Self::IncorrectPassword,
            Error::SrpSessionExpired => Self::SessionExpired,
            Error::IncorrectRecoveryKey => Self::IncorrectRecoveryKey,
            Error::MalformedRecoveryKey => Self::MalformedRecoveryKey,
            Error::IncorrectEmailVerificationCode => Self::IncorrectEmailCode,
            Error::EmailVerificationCodeExpired => Self::EmailCodeExpired,
            Error::EmailVerificationRateLimited => Self::EmailCodeRateLimited,
            Error::IncorrectTotp => Self::IncorrectTotp,
            Error::TotpRateLimited => Self::TotpRateLimited,
            Error::SecondFactorSessionExpired => Self::SessionExpired,
            Error::SessionInvalid => Self::SessionInvalid,
            Error::TwoFactorRecoveryNotConfigured => Self::TwoFactorRecoveryNotConfigured,
            Error::InsufficientMemory
            | Error::Crypto(ente_core::crypto::Error::KeyDerivationFailed)
            | Error::Crypto(ente_core::crypto::Error::InvalidKeyDerivationParams(_)) => {
                Self::KeyDerivation
            }
            Error::Http(ref error) if error.is_connect() || error.is_timeout() => Self::Network {
                timeout: error.is_timeout(),
            },
            _ => Self::Other {
                message: ente_core::error::chain(&error),
            },
        }
    }
}

#[frb(non_opaque)]
pub struct AccountsClientConfig {
    pub origin: String,
    pub client_package: String,
    pub client_version: Option<String>,
    pub user_agent: Option<String>,
}

#[frb(opaque)]
pub struct AccountsClient(pub(crate) InnerClient);

impl AccountsClient {
    pub async fn send_otp(
        &self,
        email: String,
        purpose: String,
        mobile: bool,
    ) -> Result<(), AccountsError> {
        self.0
            .send_otp(&email, &purpose, mobile)
            .await
            .map_err(Into::into)
    }

    pub async fn prepare_login(
        &self,
        email: String,
    ) -> Result<Option<PasswordLogin>, AccountsError> {
        Ok(match login::login_method(&self.0, &email).await? {
            login::LoginMethod::EmailCode { .. } => None,
            login::LoginMethod::Password(attributes) => Some(PasswordLogin(attributes)),
        })
    }

    pub async fn verify_email(
        &self,
        email: String,
        code: String,
        source: Option<String>,
    ) -> Result<LoginResult, AccountsError> {
        Ok(
            login::verify_email(&self.0, &email, &code, source.as_deref())
                .await?
                .into(),
        )
    }

    pub async fn login_with_password(
        &self,
        login: &PasswordLogin,
        password: String,
    ) -> Result<LoginResult, AccountsError> {
        Ok(login::login_with_password(&self.0, &login.0, &password)
            .await?
            .into())
    }

    pub async fn verify_totp(
        &self,
        challenge: &LoginChallenge,
        code: String,
    ) -> Result<LoginResult, AccountsError> {
        Ok(challenge.0.verify_totp(&self.0, &code).await?.into())
    }

    pub async fn poll_passkey(
        &self,
        challenge: &LoginChallenge,
    ) -> Result<Option<LoginResult>, AccountsError> {
        Ok(challenge.0.poll_passkey(&self.0).await?.map(Into::into))
    }

    pub async fn finish_signup(&self, signup: &Signup) -> Result<SignupResult, AccountsError> {
        let account = signup.0.finish(&self.0).await?;
        Ok(SignupResult {
            user_id: account.user_id,
            key_attributes: account.key_attributes,
            recovery_key: account.recovery_key,
            account: account.secrets.into(),
        })
    }

    pub async fn unlock_with_password(
        &self,
        response: AuthResponse,
        password: String,
        srp_email: Option<String>,
    ) -> Result<UnlockedAccount, AccountsError> {
        let account =
            login::unlock_password_for_login(&self.0, &response, &password, srp_email.as_deref())
                .await?;
        Ok(account.secrets.into())
    }

    pub fn recover_account(
        &self,
        response: AuthResponse,
        recovery_key: String,
    ) -> Result<UnlockedAccount, AccountsError> {
        let account = login::recover_account(&response, &recovery_key)?;
        Ok(account.secrets.into())
    }

    pub async fn change_password(
        &self,
        token: String,
        password: String,
        master_key: Vec<u8>,
        key_attributes: KeyAttributes,
        log_out_other_devices: bool,
    ) -> Result<KeyAttributes, AccountsError> {
        lifecycle::change_password(
            &self.0.with_auth_token(token),
            lifecycle::ChangePasswordParams {
                password: password.into(),
                master_key: SecretVec::new(master_key),
                key_attributes,
                log_out_other_devices,
            },
        )
        .await
        .map_err(Into::into)
    }

    pub async fn logout(&self, token: String) -> Result<(), AccountsError> {
        self.0
            .with_auth_token(token)
            .logout()
            .await
            .map_err(Into::into)
    }

    pub async fn setup_two_factor(&self, token: String) -> Result<TwoFactorSecret, AccountsError> {
        self.0
            .with_auth_token(token)
            .setup_two_factor()
            .await
            .map_err(Into::into)
    }

    pub async fn enable_two_factor(
        &self,
        token: String,
        secret: String,
        recovery_key: Vec<u8>,
        code: String,
    ) -> Result<(), AccountsError> {
        let recovery_key = SecretVec::new(recovery_key);
        lifecycle::enable_two_factor(
            &self.0.with_auth_token(token),
            &secret,
            &recovery_key,
            &code,
        )
        .await
        .map_err(Into::into)
    }

    pub async fn disable_two_factor(&self, token: String) -> Result<(), AccountsError> {
        self.0
            .with_auth_token(token)
            .disable_two_factor()
            .await
            .map_err(Into::into)
    }

    pub async fn passkey_management_url(
        &self,
        token: String,
        recovery_key: Vec<u8>,
    ) -> Result<String, AccountsError> {
        let recovery_key = SecretVec::new(recovery_key);
        lifecycle::passkey_management_url(&self.0.with_auth_token(token), &recovery_key)
            .await
            .map_err(Into::into)
    }

    pub async fn account_details_json(&self, token: String) -> Result<String, AccountsError> {
        let details = self
            .0
            .with_auth_token(token)
            .account_details()
            .await
            .map_err(|error| match error {
                Error::Http(error) if error.status_code() == Some(401) => {
                    AccountsError::SessionInvalid
                }
                _ => error.into(),
            })?;
        serde_json::to_string(&details).map_err(|error| Error::from(error).into())
    }

    pub async fn set_source(&self, token: String, source: String) -> Result<(), AccountsError> {
        self.0
            .with_auth_token(token)
            .set_source(&source)
            .await
            .map_err(Into::into)
    }

    pub async fn get_two_factor_recovery(
        &self,
        two_factor_type: TwoFactorType,
        challenge: &LoginChallenge,
    ) -> Result<TwoFactorRecoveryResponse, AccountsError> {
        challenge
            .0
            .recovery(&self.0, two_factor_type)
            .await
            .map_err(Into::into)
    }

    pub async fn recover_two_factor(
        &self,
        two_factor_type: TwoFactorType,
        challenge: &LoginChallenge,
        recovery_response: TwoFactorRecoveryResponse,
        recovery_key: String,
    ) -> Result<LoginResult, AccountsError> {
        Ok(challenge
            .0
            .recover(&self.0, two_factor_type, &recovery_response, &recovery_key)
            .await?
            .into())
    }
}

#[frb(opaque)]
pub struct PasswordLogin(auth::SrpAttributes);

#[frb(opaque)]
pub struct LoginChallenge(Box<login::LoginChallenge>);

impl LoginChallenge {
    #[frb(sync)]
    pub fn passkey_url(
        &self,
        client_package: String,
        redirect: String,
    ) -> Result<String, AccountsError> {
        Ok(self.0.passkey_url(&client_package, &redirect)?)
    }
}

#[frb(opaque)]
pub struct Signup(signup::Signup);

impl Signup {
    pub fn prepare(&self, password: String) -> Result<Signup, AccountsError> {
        Ok(Signup(self.0.prepare_keys(&password)?))
    }
}

#[frb(non_opaque)]
pub struct SignupResult {
    pub user_id: i64,
    pub key_attributes: KeyAttributes,
    pub recovery_key: String,
    pub account: UnlockedAccount,
}

#[frb(non_opaque)]
pub enum LoginResult {
    Signup {
        user_id: i64,
        signup: Signup,
    },
    SecondFactor {
        challenge: LoginChallenge,
        passkey_session_id: Option<String>,
        totp_available: bool,
    },
    PasswordRequired {
        response: Box<AuthResponse>,
    },
    Unlocked {
        response: Box<AuthResponse>,
        account: UnlockedAccount,
    },
}

impl From<login::LoginResult> for LoginResult {
    fn from(result: login::LoginResult) -> Self {
        match result {
            login::LoginResult::Signup(signup) => Self::Signup {
                user_id: signup.user_id,
                signup: Signup(*signup),
            },
            login::LoginResult::SecondFactor(challenge) => Self::SecondFactor {
                passkey_session_id: challenge.passkey_session_id().map(str::to_owned),
                totp_available: challenge.totp_available(),
                challenge: LoginChallenge(challenge),
            },
            login::LoginResult::PasswordRequired(response) => Self::PasswordRequired { response },
            login::LoginResult::Unlocked { response, account } => Self::Unlocked {
                response,
                account: account.secrets.into(),
            },
        }
    }
}

#[frb(non_opaque)]
pub struct UnlockedAccount {
    pub master_key: String,
    pub secret_key: String,
    pub token: String,
}

impl From<ente_accounts::AccountSecrets> for UnlockedAccount {
    fn from(secrets: ente_accounts::AccountSecrets) -> Self {
        Self {
            master_key: b64::encode(&secrets.master_key),
            secret_key: b64::encode(&secrets.secret_key),
            token: b64::encode_url_safe(&secrets.token),
        }
    }
}

#[frb(mirror(AuthResponse))]
pub struct _AuthResponse {
    pub id: i64,
    pub key_attributes: Option<KeyAttributes>,
    pub encrypted_token: Option<String>,
    pub pq_encrypted_token: Option<String>,
    pub token: Option<String>,
    pub two_factor_session_id: Option<String>,
    pub two_factor_session_id_v2: Option<String>,
    pub passkey_session_id: Option<String>,
    pub srp_m2: Option<String>,
    pub accounts_url: Option<String>,
}

#[frb(mirror(TwoFactorType))]
pub enum _TwoFactorType {
    Totp,
    Passkey,
}

#[frb(mirror(TwoFactorRecoveryResponse))]
pub struct _TwoFactorRecoveryResponse {
    pub encrypted_secret: String,
    pub secret_decryption_nonce: String,
}

#[frb(mirror(KeyAttributes))]
pub struct _KeyAttributes {
    pub kek_salt: String,
    pub encrypted_key: String,
    pub key_decryption_nonce: String,
    pub public_key: String,
    pub encrypted_secret_key: String,
    pub secret_key_decryption_nonce: String,
    pub mem_limit: u64,
    pub ops_limit: u32,
    pub master_key_encrypted_with_recovery_key: Option<String>,
    pub master_key_decryption_nonce: Option<String>,
    pub recovery_key_encrypted_with_master_key: Option<String>,
    pub recovery_key_decryption_nonce: Option<String>,
    pub pq_key_attributes: Option<PqKeyAttributes>,
}

#[frb(mirror(PqKeyAttributes))]
pub struct _PqKeyAttributes {
    pub public_key: String,
    pub encrypted_secret_key: String,
    pub secret_key_decryption_nonce: String,
}

#[frb(mirror(TwoFactorSecret))]
pub struct _TwoFactorSecret {
    pub secret_code: String,
    pub qr_code: String,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn maps_two_factor_enable_errors_across_bridge() {
        assert!(matches!(
            AccountsError::from(Error::IncorrectTotp),
            AccountsError::IncorrectTotp
        ));
        assert!(matches!(
            AccountsError::from(Error::SessionInvalid),
            AccountsError::SessionInvalid
        ));
    }
}
