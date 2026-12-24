use crate::session::{Session, SessionError};
use ente_accounts::deletion;

pub mod types;
pub use types::AccountDeletionSummary;

impl Session {
    pub async fn get_deletion_summary(
        &self,
    ) -> Result<Option<AccountDeletionSummary>, SessionError> {
        Ok(deletion::get_deletion_summary(self.as_ref())
            .await?
            .map(|summary| AccountDeletionSummary {
                photos_and_videos_count: summary.photos_and_videos_count,
                authenticator_codes_count: summary.authenticator_codes_count,
                locker_records_count: summary.locker_records_count,
            }))
    }

    pub async fn get_delete_challenge(&self) -> Result<String, SessionError> {
        Ok(deletion::get_delete_challenge(self.as_ref()).await?)
    }

    pub async fn delete_account(
        &self,
        challenge: String,
        reason: String,
        feedback: Option<String>,
    ) -> Result<(), SessionError> {
        deletion::delete_account(self.as_ref(), &challenge, &reason, feedback.as_deref())
            .await
            .map_err(Into::into)
    }
}
