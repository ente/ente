use ente_core::{Session, pq};
use serde::{Deserialize, Serialize};

use super::map_recovery_notice_error;
use crate::{Error, Result};

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "SCREAMING_SNAKE_CASE")]
pub enum LegacyContactState {
    Invited,
    Revoked,
    Accepted,
    ContactLeft,
    ContactDenied,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "SCREAMING_SNAKE_CASE")]
pub enum LegacyRecoveryStatus {
    Initiated,
    Waiting,
    Rejected,
    Recovered,
    Stopped,
    Ready,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct LegacyUser {
    pub id: i64,
    pub email: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct LegacyContactRecord {
    pub user: LegacyUser,
    pub emergency_contact: LegacyUser,
    pub state: LegacyContactState,
    pub recovery_notice_in_days: i32,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct LegacyRecoverySession {
    pub id: String,
    pub user: LegacyUser,
    pub emergency_contact: LegacyUser,
    pub status: LegacyRecoveryStatus,
    pub wait_till: i64,
    pub created_at: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct LegacyInfo {
    pub contacts: Vec<LegacyContactRecord>,
    #[serde(rename = "recoverSessions")]
    pub recover_sessions: Vec<LegacyRecoverySession>,
    pub others_emergency_contact: Vec<LegacyContactRecord>,
    #[serde(rename = "othersRecoverySession")]
    pub others_recovery_session: Vec<LegacyRecoverySession>,
}

pub async fn info(session: &Session) -> Result<LegacyInfo> {
    Ok(session
        .api
        .get("/emergency-contacts/info")
        .send()
        .await?
        .error_for_status()?
        .json::<LegacyInfo>()
        .await?)
}

pub async fn public_keys(session: &Session, email: &str) -> Result<Option<LegacyPublicKeys>> {
    let response = session
        .api
        .get("/users/public-key")
        .query(&[("email", email.trim())])
        .send()
        .await?;
    if response.status() == 404 {
        return Ok(None);
    }
    Ok(Some(response.error_for_status()?.json().await?))
}

pub async fn add_contact(
    session: &Session,
    email: &str,
    public_keys: &LegacyPublicKeys,
    recovery_notice_in_days: Option<i32>,
) -> Result<()> {
    let sealed = pq::seal(
        session.recovery_key.as_bytes(),
        &pq::Recipient::new(
            &public_keys.public_key,
            public_keys.pq_public_key.as_deref(),
        )?,
        pq::RECOVERY_KEY,
        &pq::aad(session.user_id),
    )?;

    let response = session
        .api
        .post("/emergency-contacts/add")
        .json(&LegacyAddContactRequest {
            email: email.trim().to_string(),
            encrypted_key: sealed.classical,
            pq_encrypted_key: sealed.pq,
            recovery_notice_in_days,
        })
        .send()
        .await?;
    if response.status() == 404 {
        return Err(Error::ContactNotOnEnte);
    }
    response.error_for_status()?;
    Ok(())
}

pub async fn update_contact(
    session: &Session,
    user_id: i64,
    emergency_contact_id: i64,
    state: LegacyContactState,
) -> Result<()> {
    session
        .api
        .post("/emergency-contacts/update")
        .json(&LegacyUpdateContactRequest {
            user_id,
            emergency_contact_id,
            state,
        })
        .send()
        .await?
        .error_for_status()?;
    Ok(())
}

pub async fn update_recovery_notice(
    session: &Session,
    emergency_contact_id: i64,
    recovery_notice_in_days: i32,
) -> Result<()> {
    session
        .api
        .post("/emergency-contacts/update-recovery-notice")
        .json(&LegacyUpdateRecoveryNoticeRequest {
            emergency_contact_id,
            recovery_notice_in_days,
        })
        .send()
        .await?
        .error_for_code()
        .await
        .map_err(map_recovery_notice_error)?;
    Ok(())
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct LegacyPublicKeys {
    pub public_key: String,
    pub pq_public_key: Option<String>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct LegacyAddContactRequest {
    email: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    encrypted_key: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pq_encrypted_key: Option<String>,
    recovery_notice_in_days: Option<i32>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct LegacyUpdateContactRequest {
    #[serde(rename = "userID")]
    user_id: i64,
    #[serde(rename = "emergencyContactID")]
    emergency_contact_id: i64,
    state: LegacyContactState,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct LegacyUpdateRecoveryNoticeRequest {
    #[serde(rename = "emergencyContactID")]
    emergency_contact_id: i64,
    recovery_notice_in_days: i32,
}
