use crate::session::{Session, SessionError};
use ente_accounts::sessions;

pub mod types;
pub use types::ActiveSession;

impl Session {
    pub async fn list_active_sessions(&self) -> Result<Vec<ActiveSession>, SessionError> {
        Ok(sessions::list(self.as_ref())
            .await?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    pub async fn revoke_active_session(&self, id: String) -> Result<(), SessionError> {
        sessions::revoke(self.as_ref(), &id)
            .await
            .map_err(Into::into)
    }
}
