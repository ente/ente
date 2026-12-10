use crate::{accounts::AccountsError, session::Session};
use ente_accounts::family;

pub async fn create(session: &Session) -> Result<(), AccountsError> {
    family::create(session.as_ref()).await.map_err(Into::into)
}

pub async fn invite(session: &Session, email: String) -> Result<(), AccountsError> {
    family::invite(session.as_ref(), &email)
        .await
        .map_err(Into::into)
}

pub async fn remove_member(session: &Session, id: String) -> Result<(), AccountsError> {
    family::remove_member(
        session.as_ref(),
        id.parse().map_err(|error| AccountsError::Other {
            message: format!("{error}"),
        })?,
    )
    .await
    .map_err(Into::into)
}

pub async fn revoke_invite(session: &Session, id: String) -> Result<(), AccountsError> {
    family::revoke_invite(
        session.as_ref(),
        id.parse().map_err(|error| AccountsError::Other {
            message: format!("{error}"),
        })?,
    )
    .await
    .map_err(Into::into)
}

pub async fn set_storage_limit(
    session: &Session,
    id: String,
    limit: Option<i64>,
) -> Result<(), AccountsError> {
    family::set_storage_limit(
        session.as_ref(),
        id.parse().map_err(|error| AccountsError::Other {
            message: format!("{error}"),
        })?,
        limit,
    )
    .await
    .map_err(Into::into)
}

pub async fn leave(session: &Session) -> Result<(), AccountsError> {
    family::leave(session.as_ref()).await.map_err(Into::into)
}
