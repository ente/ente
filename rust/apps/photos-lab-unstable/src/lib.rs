mod catalog;
mod sync;

use std::path::Path;

use ente_accounts::store::LoginStore;
use ente_collections::Error as CollectionError;
use ente_core::http;
use uuid::Uuid;

#[derive(Debug, thiserror::Error)]
pub enum SyncError {
    #[error("The login is no longer active")]
    SignedOut,
    #[error("Account storage is locked")]
    Locked,
    #[error("Unable to open the saved login")]
    Account,
    #[error("A newer sync started")]
    Superseded,
    #[error("Unable to fetch changes")]
    Remote(#[from] CollectionError),
    #[error("Unable to create the catalog directory")]
    Io(#[from] std::io::Error),
    #[error("Unable to store the catalog page")]
    Database(#[from] rusqlite::Error),
    #[error("Unable to encode the remote record")]
    Encoding(#[from] serde_json::Error),
}

type Result<T> = std::result::Result<T, SyncError>;

impl From<ente_accounts::store::Error> for SyncError {
    fn from(error: ente_accounts::store::Error) -> Self {
        use ente_accounts::store::Error;
        match error {
            Error::Invalid
            | Error::Cancelled
            | Error::Auth(ente_accounts::Error::SessionInvalid) => Self::SignedOut,
            Error::Locked => Self::Locked,
            _ => Self::Account,
        }
    }
}

pub async fn sync_catalog(logins: &LoginStore, login_id: Uuid, root: &Path) -> Result<()> {
    let mut catalog = catalog::Catalog::open(logins, login_id, root)?;
    match catalog.sync().await {
        Ok(()) => catalog.finish(),
        Err(SyncError::Remote(CollectionError::Http(http::Error::Api {
            status: 401,
            code,
            ..
        }))) if code == "AUTH_TOKEN_INVALID" => {
            let _ = logins.pause_session(catalog.login.revision);
            Err(SyncError::SignedOut)
        }
        Err(error) => Err(error),
    }
}
