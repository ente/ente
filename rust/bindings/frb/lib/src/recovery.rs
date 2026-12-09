use crate::accounts::AccountsError;
use crate::session::Session;
use ente_accounts::{auth, pq};
use flutter_rust_bridge::frb;

#[frb(sync)]
pub fn recovery_key_to_mnemonic(recovery_key_hex: String) -> Result<String, AccountsError> {
    let recovery_key = hex::decode(&recovery_key_hex)
        .map_err(|e| ente_accounts::Error::Decode(format!("recovery_key: {e}")))?;
    auth::recovery_key_to_mnemonic(&recovery_key).map_err(Into::into)
}

#[frb(sync)]
pub fn verification_id(
    public_key: String,
    pq_public_key: Option<String>,
) -> Result<String, AccountsError> {
    pq::verification_id(&public_key, pq_public_key.as_deref()).map_err(Into::into)
}

#[frb(sync)]
pub fn own_verification_id(session: &Session) -> Result<String, AccountsError> {
    pq::own_verification_id(session.as_ref()).map_err(Into::into)
}
