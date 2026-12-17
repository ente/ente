use ente_core::{
    b64,
    crypto::{self, SecretVec, secretbox},
    otp,
};
use serde::Serialize;
use std::{
    fmt,
    time::{SystemTime, UNIX_EPOCH},
};
use zeroize::{ZeroizeOnDrop, Zeroizing};

use crate::{
    AccountsClient, Error, Result,
    auth::{self, get_recovery_key_bytes},
    client,
    models::{
        KeyAttributes, RemoveTwoFactorRequest, SetRecoveryKeyRequest, SrpAttributes,
        TwoFactorAuthorizationResponse, TwoFactorRecoveryResponse, TwoFactorType,
    },
    security,
};

pub struct ChangePasswordParams {
    pub password: Zeroizing<String>,
    pub master_key: SecretVec,
    pub key_attributes: KeyAttributes,
    pub log_out_other_devices: bool,
}

impl fmt::Debug for ChangePasswordParams {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("ChangePasswordParams")
            .field("password", &"[REDACTED]")
            .field("master_key", &"[REDACTED]")
            .field("key_attributes", &self.key_attributes)
            .field("log_out_other_devices", &self.log_out_other_devices)
            .finish()
    }
}

#[derive(Debug)]
pub struct CheckSessionValidityParams {
    pub email: String,
    pub local_srp_attributes: Option<SrpAttributes>,
}

#[derive(Debug, Serialize)]
#[serde(
    tag = "status",
    rename_all = "camelCase",
    rename_all_fields = "camelCase"
)]
#[cfg_attr(
    target_pointer_width = "64",
    expect(
        clippy::large_enum_variant,
        reason = "A single session-check result does not need a separate allocation"
    )
)]
pub enum SessionValidity {
    Invalid,
    Valid,
    ValidButPasswordChanged {
        updated_key_attributes: KeyAttributes,
        #[serde(rename = "updatedSRPAttributes")]
        updated_srp_attributes: SrpAttributes,
    },
}

pub struct RecoveryKeyResult {
    pub recovery_key: String,
    pub key_attributes: KeyAttributes,
}

impl fmt::Debug for RecoveryKeyResult {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("RecoveryKeyResult")
            .field("recovery_key", &"[REDACTED]")
            .field("key_attributes", &self.key_attributes)
            .finish()
    }
}

#[derive(ZeroizeOnDrop)]
pub struct TwoFactorSetup {
    pub secret_code: String,
    pub qr_code: String,
    #[zeroize(skip)]
    pub recovery_key: crypto::Key,
}

impl TwoFactorSetup {
    pub fn from_secret(secret_code: String, recovery_key: &[u8]) -> Result<Self> {
        Ok(Self {
            secret_code,
            qr_code: String::new(),
            recovery_key: crypto::Key::try_from_slice(recovery_key)?,
        })
    }

    pub async fn start(
        client: &AccountsClient,
        master_key: &[u8],
        key_attributes: &KeyAttributes,
    ) -> Result<Self> {
        let master_key = crypto::Key::try_from_slice(master_key)?;
        let recovery_key = get_recovery_key_bytes(&master_key, key_attributes)?;
        let secret = client.setup_two_factor().await?;
        Ok(Self {
            secret_code: secret.secret_code,
            qr_code: secret.qr_code,
            recovery_key,
        })
    }

    pub async fn enable(&self, client: &AccountsClient, code: &str) -> Result<()> {
        let time = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_err(|_| Error::InvalidInput("system clock is before the Unix epoch".into()))?
            .as_secs();
        verify_totp(&self.secret_code, code, time)?;
        let request =
            security::encrypt_two_factor_secret(&self.secret_code, &self.recovery_key, code)?;
        client::enable_two_factor(&client.api, &request).await
    }
}

fn verify_totp(secret: &str, code: &str, time: u64) -> Result<()> {
    let secret = otp::decode_secret(secret)?;
    for time in [time.saturating_sub(30), time, time + 30] {
        let expected = Zeroizing::new(otp::totp(&secret, time, 30, 6, otp::Algorithm::Sha1)?);
        if expected.as_str() == code {
            return Ok(());
        }
    }
    Err(Error::IncorrectTotp)
}

pub async fn change_password(
    client: &AccountsClient,
    params: ChangePasswordParams,
) -> Result<KeyAttributes> {
    let master_key = crypto::Key::try_from_slice(&params.master_key)?;
    security::change_password_with_strength(
        &client.api,
        &master_key,
        &params.password,
        &params.key_attributes,
        params.log_out_other_devices,
        auth::KeyDerivationStrength::Sensitive,
    )
    .await
}

pub async fn check_session_validity(
    client: &AccountsClient,
    params: CheckSessionValidityParams,
) -> Result<SessionValidity> {
    let remote = match client.get_session_validity().await {
        Ok(remote) => remote,
        Err(Error::SessionInvalid) => return Ok(SessionValidity::Invalid),
        Err(error) => return Err(error),
    };

    if let Some(remote_key_attributes) = remote.key_attributes {
        let remote_srp_attributes = match client.get_srp_attributes(&params.email).await {
            Ok(attributes) => attributes,
            Err(Error::SrpNotConfigured) => return Ok(SessionValidity::Valid),
            Err(error) => return Err(error),
        };
        if params
            .local_srp_attributes
            .as_ref()
            .is_none_or(|local| remote_srp_attributes.kek_salt != local.kek_salt)
        {
            return Ok(SessionValidity::ValidButPasswordChanged {
                updated_key_attributes: remote_key_attributes,
                updated_srp_attributes: remote_srp_attributes,
            });
        }
    }

    Ok(SessionValidity::Valid)
}

pub async fn create_recovery_key(
    client: &AccountsClient,
    master_key: &[u8],
    existing_attributes: &KeyAttributes,
) -> Result<RecoveryKeyResult> {
    let (
        recovery_key,
        master_key_encrypted_with_recovery_key,
        master_key_decryption_nonce,
        recovery_key_encrypted_with_master_key,
        recovery_key_decryption_nonce,
    ) = auth::create_new_recovery_key(master_key)?;

    let request = SetRecoveryKeyRequest {
        master_key_encrypted_with_recovery_key: master_key_encrypted_with_recovery_key.clone(),
        master_key_decryption_nonce: master_key_decryption_nonce.clone(),
        recovery_key_encrypted_with_master_key: recovery_key_encrypted_with_master_key.clone(),
        recovery_key_decryption_nonce: recovery_key_decryption_nonce.clone(),
    };
    client.set_recovery_key_attributes(request).await?;

    let key_attributes = KeyAttributes {
        master_key_encrypted_with_recovery_key: Some(master_key_encrypted_with_recovery_key),
        master_key_decryption_nonce: Some(master_key_decryption_nonce),
        recovery_key_encrypted_with_master_key: Some(recovery_key_encrypted_with_master_key),
        recovery_key_decryption_nonce: Some(recovery_key_decryption_nonce),
        ..existing_attributes.clone()
    };

    Ok(RecoveryKeyResult {
        recovery_key,
        key_attributes,
    })
}

pub async fn recover_two_factor(
    client: &AccountsClient,
    two_factor_type: TwoFactorType,
    session_id: &str,
    recovery_response: &TwoFactorRecoveryResponse,
    recovery_key_mnemonic_or_hex: &str,
) -> Result<TwoFactorAuthorizationResponse> {
    let recovery_key = auth::recovery_key_from_mnemonic_or_hex(recovery_key_mnemonic_or_hex)?;
    let encrypted_secret = b64::decode(&recovery_response.encrypted_secret)?;
    let nonce = b64::decode(&recovery_response.secret_decryption_nonce)?;
    let secret = secretbox::decrypt(
        &encrypted_secret,
        &crypto::Nonce::try_from_slice(&nonce)?,
        &crypto::Key::try_from_slice(&recovery_key)?,
    )
    .map_err(|_| Error::IncorrectRecoveryKey)?;
    let secret = Zeroizing::new(b64::encode(&secret));
    let proof = auth::payload::recovery_proof(&secret, two_factor_type, session_id)?;
    let request = RemoveTwoFactorRequest {
        session_id: session_id.to_string(),
        proof,
        two_factor_type,
    };
    client.remove_two_factor(&request).await
}

pub async fn enable_two_factor(
    client: &AccountsClient,
    secret: &str,
    recovery_key: &[u8],
    code: &str,
) -> Result<()> {
    let recovery_key = crypto::Key::try_from_slice(recovery_key)?;
    security::enable_two_factor_with_key(&client.api, secret, &recovery_key, code).await
}

pub async fn passkey_management_url(
    client: &AccountsClient,
    recovery_key: &[u8],
) -> Result<String> {
    let recovery_key = crypto::Key::try_from_slice(recovery_key)?;
    security::passkey_management_url_with_key(&client.api, &recovery_key).await
}

#[cfg(test)]
mod tests;
