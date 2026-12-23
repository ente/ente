uniffi::setup_scaffolding!("accounts");

use ente_accounts::store::{self, AuthenticationStep, Request};
use std::sync::Arc;

#[uniffi::export]
pub fn default_api_origin() -> String {
    ente_accounts::DEFAULT_API_ORIGIN.into()
}

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum AuthenticationError {
    #[error("Incorrect password")]
    IncorrectPassword,
    #[error("Incorrect verification code")]
    IncorrectCode,
    #[error("Email code expired; request another")]
    CodeExpired,
    #[error("Verification expired; restart authentication")]
    RestartRequired,
    #[error("Too many attempts; try again later")]
    RateLimited,
    #[error("Account already has keys; sign in instead")]
    AccountExists,
    #[error("Account is not registered")]
    NotRegistered,
    #[error("Account setup is incomplete")]
    SignupIncomplete,
    #[error("Invalid authentication state")]
    InvalidState,
    #[error("The saved login belongs to a different account")]
    IdentityMismatch,
    #[error("Invalid saved account")]
    Corrupt,
    #[error("Storage locked")]
    Locked,
    #[error("Unable to access saved login")]
    Storage,
    #[error("Login cancelled")]
    Cancelled,
    #[error("Unable to reach the server")]
    Offline,
    #[error("Authentication service unavailable")]
    Unavailable,
}

impl From<ente_accounts::Error> for AuthenticationError {
    fn from(error: ente_accounts::Error) -> Self {
        use ente_accounts::Error;
        match error {
            Error::IncorrectPassword => Self::IncorrectPassword,
            Error::IncorrectEmailVerificationCode | Error::IncorrectTotp => Self::IncorrectCode,
            Error::EmailVerificationCodeExpired => Self::CodeExpired,
            Error::SrpSessionExpired
            | Error::SecondFactorSessionExpired
            | Error::SessionInvalid => Self::RestartRequired,
            Error::AccountAlreadyExists | Error::AlreadyRegistered | Error::EmailAlreadyInUse => {
                Self::AccountExists
            }
            Error::NotRegistered => Self::NotRegistered,
            Error::SignupIncomplete => Self::SignupIncomplete,
            Error::EmailVerificationRateLimited | Error::TotpRateLimited => Self::RateLimited,
            Error::InvalidInput(_) => Self::InvalidState,
            Error::Http(ente_core::http::Error::Network(_)) => Self::Offline,
            _ => Self::Unavailable,
        }
    }
}

impl From<store::Error> for AuthenticationError {
    fn from(error: store::Error) -> Self {
        match error {
            store::Error::Auth(error) => error.into(),
            store::Error::Storage => Self::Storage,
            store::Error::Locked => Self::Locked,
            store::Error::Cancelled => Self::Cancelled,
            store::Error::Invalid => Self::InvalidState,
            store::Error::IdentityMismatch => Self::IdentityMismatch,
            store::Error::Corrupt => Self::Corrupt,
        }
    }
}

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum StorageError {
    #[error("Storage locked")]
    Locked,
    #[error("Storage unavailable")]
    Failed,
    #[error("Damaged credential")]
    Corrupt,
}

impl From<StorageError> for store::Error {
    fn from(error: StorageError) -> Self {
        match error {
            StorageError::Locked => Self::Locked,
            StorageError::Failed => Self::Storage,
            StorageError::Corrupt => Self::Corrupt,
        }
    }
}

#[derive(Clone, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum AccountItem {
    Index,
    Login { id: String },
    Signup { id: String },
}

impl From<store::Item> for AccountItem {
    fn from(value: store::Item) -> Self {
        match value {
            store::Item::Index => Self::Index,
            store::Item::Login(id) => Self::Login { id: id.to_string() },
            store::Item::Signup(id) => Self::Signup { id: id.to_string() },
        }
    }
}

#[uniffi::export(with_foreign)]
pub trait AccountStorage: Send + Sync {
    fn read(&self, item: AccountItem) -> Result<Option<Vec<u8>>, StorageError>;
    fn write(&self, item: AccountItem, bytes: Vec<u8>) -> Result<(), StorageError>;
    fn remove(&self, item: AccountItem) -> Result<(), StorageError>;
}

struct Storage(Arc<dyn AccountStorage>);

impl store::Storage for Storage {
    fn read(&self, item: store::Item) -> store::Result<Option<Vec<u8>>> {
        Ok(self.0.read(item.into())?)
    }
    fn write(&self, item: store::Item, bytes: &[u8]) -> store::Result<()> {
        Ok(self.0.write(item.into(), bytes.to_vec())?)
    }
    fn remove(&self, item: store::Item) -> store::Result<()> {
        Ok(self.0.remove(item.into())?)
    }
}

#[uniffi::remote(Enum)]
pub enum AuthenticationStep {
    EmailCode,
    Password,
    SecondFactor {
        totp: bool,
        passkey_url: Option<String>,
    },
    Waiting,
    RetrySave,
    Complete,
}

#[derive(uniffi::Record)]
pub struct SavedLogin {
    pub id: String,
    pub server: String,
    pub user_id: i64,
    pub paused: bool,
    pub email: String,
}

#[derive(uniffi::Record)]
pub struct PendingSignup {
    pub id: String,
    pub email: String,
    pub server: String,
}

#[derive(uniffi::Record)]
pub struct AccountSnapshot {
    pub logins: Vec<SavedLogin>,
    pub signup: Option<PendingSignup>,
    pub selected: Option<String>,
}

#[derive(uniffi::Record)]
pub struct DeviceSession {
    pub device: String,
    pub current: bool,
    pub last_used_micros: i64,
}

#[derive(uniffi::Object)]
pub struct Revocation(store::Revocation);

#[uniffi::export]
impl Revocation {
    #[uniffi::method(async_runtime = "tokio")]
    pub async fn revoke(&self) -> Result<(), AuthenticationError> {
        Ok(self.0.revoke().await?)
    }
}

#[derive(uniffi::Object)]
pub struct RustLoginStore(Arc<store::LoginStore>);

#[uniffi::export]
impl RustLoginStore {
    #[uniffi::constructor]
    pub fn new(
        package: String,
        version: String,
        passkey_redirect: String,
        storage: Arc<dyn AccountStorage>,
    ) -> Arc<Self> {
        Arc::new(Self(store::LoginStore::new(
            store::Client { package, version },
            passkey_redirect,
            Box::new(Storage(storage)),
        )))
    }

    pub fn snapshot(&self) -> Result<AccountSnapshot, AuthenticationError> {
        let s = self.0.snapshot()?;
        Ok(AccountSnapshot {
            logins: s
                .logins
                .into_iter()
                .map(|l| SavedLogin {
                    id: l.id.to_string(),
                    server: l.server,
                    user_id: l.user_id,
                    paused: l.paused,
                    email: l.email,
                })
                .collect(),
            signup: s.signup.map(|pending| PendingSignup {
                id: pending.id.to_string(),
                email: pending.email,
                server: pending.server,
            }),
            selected: s.selected.map(|id| id.to_string()),
        })
    }

    pub fn select(&self, id: String) -> Result<(), AuthenticationError> {
        let id = id.parse().map_err(|_| AuthenticationError::InvalidState)?;
        Ok(self.0.select(id)?)
    }
    pub fn recovery_words(&self, id: String) -> Result<String, AuthenticationError> {
        let id = id.parse().map_err(|_| AuthenticationError::InvalidState)?;
        Ok(self.0.recovery_words(id)?)
    }

    #[uniffi::method(async_runtime = "tokio")]
    pub async fn devices(&self, id: String) -> Result<Vec<DeviceSession>, AuthenticationError> {
        let id = id.parse().map_err(|_| AuthenticationError::InvalidState)?;
        Ok(self
            .0
            .devices(id)
            .await?
            .into_iter()
            .map(Into::into)
            .collect())
    }
    pub fn logout(&self, id: String) -> Result<Option<Arc<Revocation>>, AuthenticationError> {
        let id = id.parse().map_err(|_| AuthenticationError::InvalidState)?;
        Ok(self.0.logout(id)?.map(|r| Arc::new(Revocation(r))))
    }
    pub fn auth_flow(&self) -> Arc<RustAuthentication> {
        Arc::new(RustAuthentication(self.0.auth_flow()))
    }
}

#[derive(uniffi::Object)]
pub struct AccountReader(store::Reader);

#[uniffi::export]
impl AccountReader {
    #[uniffi::constructor]
    pub fn new(package: String, version: String, storage: Arc<dyn AccountStorage>) -> Arc<Self> {
        Arc::new(Self(store::Reader::new(
            store::Client { package, version },
            Box::new(Storage(storage)),
        )))
    }

    #[uniffi::method(async_runtime = "tokio")]
    pub async fn devices(&self, id: String) -> Result<Vec<DeviceSession>, AuthenticationError> {
        let id = id.parse().map_err(|_| AuthenticationError::InvalidState)?;
        Ok(self
            .0
            .devices(id)
            .await?
            .into_iter()
            .map(Into::into)
            .collect())
    }
}

impl From<ente_accounts::sessions::ActiveSession> for DeviceSession {
    fn from(s: ente_accounts::sessions::ActiveSession) -> Self {
        Self {
            device: s.pretty_user_agent,
            current: s.is_current,
            last_used_micros: s.last_used_at,
        }
    }
}

#[derive(uniffi::Object)]
pub struct RustAuthentication(Arc<store::Authentication>);

#[uniffi::export]
impl RustAuthentication {
    pub fn cancel(&self) {
        self.0.cancel()
    }
}

#[uniffi::export(async_runtime = "tokio")]
impl RustAuthentication {
    pub async fn login(
        &self,
        email: String,
        server: Option<String>,
    ) -> Result<AuthenticationStep, AuthenticationError> {
        self.submit(Request::Login { email, server }).await
    }
    pub async fn reauthenticate(
        &self,
        id: String,
    ) -> Result<AuthenticationStep, AuthenticationError> {
        let id = id.parse().map_err(|_| AuthenticationError::InvalidState)?;
        self.submit(Request::Reauthenticate(id)).await
    }
    pub async fn signup(
        &self,
        email: String,
        server: Option<String>,
    ) -> Result<AuthenticationStep, AuthenticationError> {
        self.submit(Request::Signup { email, server }).await
    }
    pub async fn resume_signup(
        &self,
        id: String,
    ) -> Result<AuthenticationStep, AuthenticationError> {
        let id = id.parse().map_err(|_| AuthenticationError::InvalidState)?;
        self.submit(Request::ResumeSignup(id)).await
    }
    pub async fn submit_password(
        &self,
        password: String,
    ) -> Result<AuthenticationStep, AuthenticationError> {
        self.submit(Request::Password(password)).await
    }
    pub async fn submit_code(
        &self,
        code: String,
    ) -> Result<AuthenticationStep, AuthenticationError> {
        self.submit(Request::Code(code)).await
    }
    pub async fn poll_passkey(&self) -> Result<AuthenticationStep, AuthenticationError> {
        self.submit(Request::Passkey).await
    }
    pub async fn resend_code(&self) -> Result<(), AuthenticationError> {
        self.submit(Request::Resend).await.map(|_| ())
    }
    pub async fn retry_save(&self) -> Result<AuthenticationStep, AuthenticationError> {
        self.submit(Request::RetrySave).await
    }
}

impl RustAuthentication {
    async fn submit(&self, request: Request) -> Result<AuthenticationStep, AuthenticationError> {
        Ok(self.0.submit(request).await?)
    }
}
