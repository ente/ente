use std::sync::Arc;

use ente_accounts::auth::{self, KeyAttributes, SrpSession};
use ente_core::crypto::{self, SecretString, SecretVec, secretbox};
use ente_core::http::{self, Api, ApiConfig, Http};
use ente_core::{b64, pq};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use super::{
    LegacyKitRecoveryBundle, LegacyKitRecoverySession, LegacyKitShare, derive_kit_auth_keypair,
    derive_kit_encryption_key, derive_kit_pq_auth_key, reconstruct_secret_2_of_3,
    used_part_indexes,
};
use crate::{Error, Result};

pub struct LegacyKitRecoveryClient {
    api: Arc<Api>,
}

pub struct LegacyKitRecoveryHandle {
    api: Arc<Api>,
    session: LegacyKitRecoverySession,
    session_token: SecretString,
    kit_secret: SecretVec,
}

impl LegacyKitRecoveryClient {
    pub fn new(base_url: impl Into<String>) -> Result<Self> {
        Self::new_with_headers(
            base_url,
            None,
            None,
            Some("ente-rust-legacy-kit".to_string()),
        )
    }

    pub fn new_with_headers(
        base_url: impl Into<String>,
        client_package: Option<String>,
        client_version: Option<String>,
        user_agent: Option<String>,
    ) -> Result<Self> {
        let api = Api::new(
            Http::new()?,
            ApiConfig {
                origin: base_url.into(),
                client_package,
                client_version,
                user_agent,
                auth: None,
            },
        );
        Ok(Self { api: Arc::new(api) })
    }

    pub fn reconstruct_secret(shares: &[LegacyKitShare]) -> Result<SecretVec> {
        reconstruct_secret_2_of_3(shares)
    }

    pub async fn open_from_shares(
        &self,
        shares: &[LegacyKitShare],
        email: Option<&str>,
    ) -> Result<LegacyKitRecoveryHandle> {
        let first_share = shares.first().ok_or_else(|| {
            Error::InvalidInput("at least two legacy kit shares are required".into())
        })?;
        let challenge = self
            .api
            .post("/legacy-kits/recovery/challenge")
            .query(pq::MARKER)
            .json(&LegacyKitChallengeRequest {
                kit_id: first_share.kit_id.clone(),
            })
            .send()
            .await?
            .error_for_status()
            .map_err(map_kit_error)?
            .json::<LegacyKitChallenge>()
            .await?;
        self.open_from_challenge(shares, &challenge, email).await
    }

    pub async fn open_from_challenge(
        &self,
        shares: &[LegacyKitShare],
        challenge: &LegacyKitChallenge,
        email: Option<&str>,
    ) -> Result<LegacyKitRecoveryHandle> {
        let kit_secret = reconstruct_secret_2_of_3(shares)?;
        let first_share = shares.first().ok_or_else(|| {
            Error::InvalidInput("at least two legacy kit shares are required".into())
        })?;
        self.open(
            first_share,
            kit_secret,
            challenge,
            Some(used_part_indexes(shares)?),
            email.map(ToOwned::to_owned),
        )
        .await
    }

    async fn open(
        &self,
        first_share: &LegacyKitShare,
        kit_secret: SecretVec,
        challenge: &LegacyKitChallenge,
        used_part_indexes: Option<Vec<u8>>,
        email: Option<String>,
    ) -> Result<LegacyKitRecoveryHandle> {
        let challenge = open_challenge(&kit_secret, &first_share.kit_id, challenge)?;
        let response = self
            .api
            .post("/legacy-kits/recovery/open")
            .json(&LegacyKitOpenRecoveryRequest {
                kit_id: first_share.kit_id.clone(),
                challenge,
                used_part_indexes,
                email,
            })
            .send()
            .await?
            .error_for_status()
            .map_err(map_kit_error)?
            .json::<LegacyKitOpenRecoveryResponse>()
            .await?;
        Ok(LegacyKitRecoveryHandle {
            api: Arc::clone(&self.api),
            session: response.session,
            session_token: SecretString::new(response.session_token),
            kit_secret,
        })
    }
}

impl LegacyKitRecoveryHandle {
    pub fn session(&self) -> &LegacyKitRecoverySession {
        &self.session
    }

    pub async fn refresh_session(&self) -> Result<LegacyKitRecoverySession> {
        let response = self
            .api
            .post("/legacy-kits/recovery/session")
            .json(&self.session_request())
            .send()
            .await?;
        Ok(response
            .error_for_code()
            .await
            .map_err(map_session_error)?
            .json()
            .await?)
    }

    pub async fn recovery_bundle(&self) -> Result<LegacyKitRecoveryBundle> {
        let response = self
            .api
            .post("/legacy-kits/recovery/info")
            .json(&self.session_request())
            .send()
            .await?
            .error_for_code()
            .await
            .map_err(map_session_error)?
            .json::<LegacyKitRecoveryInfoResponse>()
            .await?;
        let encryption_key = derive_kit_encryption_key(&self.kit_secret)?;
        let encrypted_recovery_blob = b64::decode(&response.encrypted_recovery_blob)?;
        let recovery_key = secretbox::decrypt_combined(
            &encrypted_recovery_blob,
            &crypto::Key::try_from_slice(&encryption_key)?,
        )?;
        Ok(LegacyKitRecoveryBundle {
            recovery_key: SecretVec::new(recovery_key),
            user_key_attributes: response.user_key_attr,
        })
    }

    pub async fn change_password(&self, new_password: &str) -> Result<()> {
        let bundle = self.recovery_bundle().await?;
        let master_key = decrypt_master_key(&bundle.user_key_attributes, &bundle.recovery_key)?;
        let master_key = crypto::Key::try_from_slice(&master_key)?;
        let (updated_key_attrs, login_key) = auth::generate_key_attributes_for_new_password(
            &master_key,
            &bundle.user_key_attributes,
            new_password,
        )?;
        let srp_user_id = Uuid::new_v4().to_string();
        let (mut srp_session, setup_request) = setup_srp(&srp_user_id, &login_key)?;
        let init_response = self
            .api
            .post("/legacy-kits/recovery/init-change-password")
            .json(&LegacyKitInitChangePasswordRequest {
                session_id: self.session.id.clone(),
                session_token: self.session_token.as_ref().to_owned(),
                setup_srp_request: setup_request,
            })
            .send()
            .await?
            .error_for_code()
            .await
            .map_err(map_session_error)?
            .json::<LegacyKitSetupSrpResponse>()
            .await?;
        let srp_m1 = srp_m1(&mut srp_session, &init_response)?;
        let change_response = self
            .api
            .post("/legacy-kits/recovery/change-password")
            .json(&LegacyKitChangePasswordRequest {
                session_id: self.session.id.clone(),
                session_token: self.session_token.as_ref().to_owned(),
                update_srp_and_keys_request: LegacyKitUpdateSrpAndKeysRequest {
                    setup_id: init_response.setup_id,
                    srp_m1,
                    updated_key_attr: LegacyKitUpdatedKeyAttr {
                        kek_salt: updated_key_attrs.kek_salt,
                        encrypted_key: updated_key_attrs.encrypted_key,
                        key_decryption_nonce: updated_key_attrs.key_decryption_nonce,
                        mem_limit: updated_key_attrs.mem_limit,
                        ops_limit: updated_key_attrs.ops_limit,
                    },
                },
            })
            .send()
            .await?
            .error_for_code()
            .await
            .map_err(map_session_error)?
            .json::<LegacyKitChangePasswordResponse>()
            .await?;

        srp_session.verify_m2(&b64::decode(&change_response.srp_m2)?)?;
        Ok(())
    }

    fn session_request(&self) -> LegacyKitSessionRequest {
        LegacyKitSessionRequest {
            session_id: self.session.id.clone(),
            session_token: self.session_token.as_ref().to_owned(),
        }
    }
}

fn map_session_error(error: http::Error) -> Error {
    match &error {
        http::Error::Api { code, .. } if code == "SESSION_EXPIRED" => {
            Error::LegacyKitSessionExpired
        }
        _ => error.into(),
    }
}

fn map_kit_error(error: http::Error) -> Error {
    match error.status_code() {
        Some(404) => Error::LegacyKitInactive,
        _ => error.into(),
    }
}

fn open_challenge(
    kit_secret: &[u8],
    kit_id: &str,
    challenge: &LegacyKitChallenge,
) -> Result<String> {
    let kit_id = Uuid::parse_str(kit_id)
        .map_err(|error| Error::InvalidInput(format!("legacy kit ID: {error}")))?;
    let (_, auth_secret_key) = derive_kit_auth_keypair(kit_secret)?;
    let challenge = pq::open(
        pq::SealedCopy {
            classical: challenge.encrypted_challenge.as_deref(),
            pq: challenge.pq_encrypted_challenge.as_deref(),
            pq_wrapped: None,
        },
        &auth_secret_key,
        Some(&derive_kit_pq_auth_key(kit_secret)?),
        pq::LEGACY_KIT_CHALLENGE,
        kit_id.as_bytes(),
    )?;
    String::from_utf8(challenge).map_err(|error| {
        Error::InvalidInput(format!("legacy kit challenge was not valid UTF-8: {error}"))
    })
}

fn decrypt_master_key(key_attributes: &KeyAttributes, recovery_key: &[u8]) -> Result<SecretVec> {
    let encrypted_master_key = key_attributes
        .master_key_encrypted_with_recovery_key
        .as_ref()
        .ok_or_else(|| {
            Error::InvalidInput(
                "target key attributes missing masterKeyEncryptedWithRecoveryKey".into(),
            )
        })?;
    let nonce = key_attributes
        .master_key_decryption_nonce
        .as_ref()
        .ok_or_else(|| {
            Error::InvalidInput("target key attributes missing masterKeyDecryptionNonce".into())
        })?;
    secretbox::decrypt(
        &b64::decode(encrypted_master_key)?,
        &crypto::Nonce::try_from_slice(&b64::decode(nonce)?)?,
        &crypto::Key::try_from_slice(recovery_key)?,
    )
    .map(SecretVec::new)
    .map_err(Into::into)
}

fn setup_srp(user_id: &str, login_key: &[u8]) -> Result<(SrpSession, LegacyKitSetupSrpRequest)> {
    let generated = auth::generate_srp_setup_with_login_key(login_key, user_id)?;
    let session = SrpSession::new(user_id, &generated.srp_salt, &generated.login_sub_key)?;
    let srp_a = b64::encode(&session.public_a());
    Ok((
        session,
        LegacyKitSetupSrpRequest {
            srp_user_id: user_id.to_string(),
            srp_salt: b64::encode(&generated.srp_salt),
            srp_verifier: b64::encode(&generated.srp_verifier),
            srp_a,
        },
    ))
}

fn srp_m1(session: &mut SrpSession, response: &LegacyKitSetupSrpResponse) -> Result<String> {
    Ok(b64::encode(
        &session.compute_m1(&b64::decode(&response.srp_b)?)?,
    ))
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct LegacyKitChallengeRequest {
    #[serde(rename = "kitID")]
    kit_id: String,
}

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LegacyKitChallenge {
    pub encrypted_challenge: Option<String>,
    pub pq_encrypted_challenge: Option<String>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct LegacyKitOpenRecoveryRequest {
    #[serde(rename = "kitID")]
    kit_id: String,
    challenge: String,
    used_part_indexes: Option<Vec<u8>>,
    email: Option<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct LegacyKitOpenRecoveryResponse {
    session: LegacyKitRecoverySession,
    session_token: String,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct LegacyKitSessionRequest {
    #[serde(rename = "sessionID")]
    session_id: String,
    session_token: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct LegacyKitRecoveryInfoResponse {
    encrypted_recovery_blob: String,
    #[serde(rename = "userKeyAttr")]
    user_key_attr: KeyAttributes,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct LegacyKitSetupSrpRequest {
    #[serde(rename = "srpUserID")]
    srp_user_id: String,
    srp_salt: String,
    srp_verifier: String,
    #[serde(rename = "srpA")]
    srp_a: String,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct LegacyKitInitChangePasswordRequest {
    #[serde(rename = "sessionID")]
    session_id: String,
    session_token: String,
    #[serde(rename = "setupSRPRequest")]
    setup_srp_request: LegacyKitSetupSrpRequest,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct LegacyKitSetupSrpResponse {
    #[serde(rename = "setupID")]
    setup_id: String,
    #[serde(rename = "srpB")]
    srp_b: String,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct LegacyKitUpdatedKeyAttr {
    kek_salt: String,
    encrypted_key: String,
    key_decryption_nonce: String,
    mem_limit: u64,
    ops_limit: u32,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct LegacyKitUpdateSrpAndKeysRequest {
    #[serde(rename = "setupID")]
    setup_id: String,
    #[serde(rename = "srpM1")]
    srp_m1: String,
    #[serde(rename = "updatedKeyAttr")]
    updated_key_attr: LegacyKitUpdatedKeyAttr,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct LegacyKitChangePasswordRequest {
    #[serde(rename = "sessionID")]
    session_id: String,
    session_token: String,
    #[serde(rename = "updateSrpAndKeysRequest")]
    update_srp_and_keys_request: LegacyKitUpdateSrpAndKeysRequest,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct LegacyKitChangePasswordResponse {
    #[serde(rename = "srpM2")]
    srp_m2: String,
}

#[cfg(test)]
mod tests {
    use ente_core::crypto::{hpke, sealed};

    use super::*;

    #[test]
    fn opens_the_challenge_of_an_existing_kit_and_of_a_new_one() {
        let kit_secret = [7u8; 32];
        let kit_id = Uuid::new_v4();
        let other_kit_id = Uuid::new_v4().to_string();

        let (auth_public_key, _) = derive_kit_auth_keypair(&kit_secret).unwrap();
        let existing = LegacyKitChallenge {
            encrypted_challenge: Some(b64::encode(
                &sealed::seal(b"challenge", &auth_public_key).unwrap(),
            )),
            pq_encrypted_challenge: None,
        };
        assert_eq!(
            open_challenge(&kit_secret, &kit_id.to_string(), &existing).unwrap(),
            "challenge"
        );

        let new = LegacyKitChallenge {
            encrypted_challenge: None,
            pq_encrypted_challenge: Some(b64::encode(
                &hpke::seal(
                    b"challenge",
                    &derive_kit_pq_auth_key(&kit_secret).unwrap().public_key(),
                    pq::LEGACY_KIT_CHALLENGE.as_bytes(),
                    kit_id.as_bytes(),
                )
                .unwrap(),
            )),
        };
        assert_eq!(
            open_challenge(&kit_secret, &kit_id.to_string(), &new).unwrap(),
            "challenge"
        );
        assert!(open_challenge(&kit_secret, &other_kit_id, &new).is_err());
        assert!(open_challenge(&[8u8; 32], &kit_id.to_string(), &new).is_err());

        let seed: [u8; 32] = std::array::from_fn(|i| i as u8);
        assert_eq!(
            b64::encode(derive_kit_pq_auth_key(&seed).unwrap().as_bytes()),
            "X4zxSEol1rbE9WIBelwdspvO9g36WG5CE6GcVELEeeA="
        );
    }
}
