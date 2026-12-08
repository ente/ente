use ente_core::{Session, http};
use serde::Deserialize;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReferralView {
    pub plan_info: ReferralPlan,
    pub code: String,
    pub enable_apply_code: bool,
    pub is_family_member: bool,
    pub claimed_storage: i64,
    pub remaining_code_change_attempts: Option<i32>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReferralPlan {
    pub is_enabled: bool,
    #[serde(rename = "storageInGB")]
    pub storage_in_gb: i32,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReferralStats {
    pub ref_count: i32,
    pub ref_upgrade_count: i32,
    pub has_applied_code: bool,
}

pub struct ReferralDetails {
    pub stats: ReferralStats,
    pub earned_storage: i64,
    pub usable_storage: Option<i64>,
}

pub async fn view(session: &Session) -> crate::Result<ReferralView> {
    Ok(session
        .api
        .get("/storage-bonus/referral-view")
        .send()
        .await?
        .error_for_code()
        .await?
        .json()
        .await?)
}

pub async fn details(
    session: &Session,
    earned_storage: i64,
    storage_cap: Option<i64>,
) -> crate::Result<ReferralDetails> {
    let stats = session
        .api
        .get("/storage-bonus/details")
        .send()
        .await?
        .error_for_code()
        .await?
        .json()
        .await?;
    Ok(ReferralDetails {
        stats,
        earned_storage,
        usable_storage: storage_cap.map(|cap| earned_storage.min(cap)),
    })
}

#[derive(Debug, thiserror::Error)]
pub enum CodeError {
    #[error("Invalid referral code")]
    Invalid,
    #[error("Referral code is unavailable")]
    Unavailable,
    #[error("Referral code change limit reached")]
    ChangeLimitReached,
    #[error("A referral code has already been applied")]
    AlreadyApplied,
    #[error("This account is not eligible to apply a referral code")]
    NotEligible,
    #[error("Could not apply the referral code")]
    ClaimRejected,
    #[error(transparent)]
    Http(#[from] http::Error),
}

pub async fn change_code(session: &Session, code: &str) -> Result<(), CodeError> {
    let code = code.trim().to_ascii_uppercase();
    if !(4..=20).contains(&code.len()) || !code.bytes().all(|byte| byte.is_ascii_alphanumeric()) {
        return Err(CodeError::Invalid);
    }
    session
        .api
        .post("/storage-bonus/change-code")
        .json(&serde_json::json!({ "code": code }))
        .send()
        .await?
        .error_for_code()
        .await
        .map_err(|error| match error.status_code() {
            Some(400) => CodeError::Unavailable,
            Some(429) => CodeError::ChangeLimitReached,
            _ => error.into(),
        })?;
    Ok(())
}

pub async fn claim_code(session: &Session, code: &str) -> Result<(), CodeError> {
    let code = code.trim().to_ascii_uppercase();
    if code.chars().count() < 4 {
        return Err(CodeError::Invalid);
    }
    session
        .api
        .post("/storage-bonus/referral-claim")
        .query(&[("code", code)])
        .send()
        .await?
        .error_for_code()
        .await
        .map_err(|error| match &error {
            http::Error::Api { code, .. } if code == "INVALID_CODE" => CodeError::Invalid,
            http::Error::Api { code, .. } if code == "CODE_ALREADY_APPLIED" => {
                CodeError::AlreadyApplied
            }
            http::Error::Api { code, .. } if code == "ACCOUNT_NOT_ELIGIBLE" => {
                CodeError::NotEligible
            }
            _ if matches!(error.status_code(), Some(400..500)) => CodeError::ClaimRejected,
            _ => error.into(),
        })?;
    Ok(())
}
