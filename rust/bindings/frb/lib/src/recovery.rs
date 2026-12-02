use crate::accounts::AccountsError;
use ente_accounts::auth;
use ente_core::b64;
use flutter_rust_bridge::frb;

#[frb(sync)]
pub fn recovery_key_to_mnemonic(recovery_key_hex: String) -> Result<String, AccountsError> {
    let recovery_key = hex::decode(&recovery_key_hex)
        .map_err(|e| ente_accounts::Error::Decode(format!("recovery_key: {e}")))?;
    auth::recovery_key_to_mnemonic(&recovery_key).map_err(Into::into)
}

#[frb(sync)]
pub fn verification_id(public_key: String) -> Result<String, AccountsError> {
    let public_key = b64::decode(&public_key)
        .map_err(|e| ente_accounts::Error::Decode(format!("public_key: {e}")))?;
    auth::verification_id(&public_key).map_err(Into::into)
}
