use ente_accounts::referrals;
use flutter_rust_bridge::frb;

use crate::session::{Session, SessionError};

#[frb(non_opaque)]
pub struct ReferralView {
    pub is_enabled: bool,
    pub storage_in_gb: i32,
    pub code: String,
    pub is_family_member: bool,
    pub enable_apply_code: bool,
    pub claimed_storage: i64,
}

#[frb(non_opaque)]
pub struct ReferralDetails {
    pub ref_count: i32,
    pub ref_upgrade_count: i32,
    pub has_applied_code: bool,
    pub earned_storage: i64,
    pub usable_storage: Option<i64>,
}

pub async fn get_referral_view(session: &Session) -> Result<ReferralView, SessionError> {
    let view = referrals::view(session.as_ref()).await?;
    Ok(ReferralView {
        is_enabled: view.plan_info.is_enabled,
        storage_in_gb: view.plan_info.storage_in_gb,
        code: view.code,
        is_family_member: view.is_family_member,
        enable_apply_code: view.enable_apply_code,
        claimed_storage: view.claimed_storage,
    })
}

pub async fn get_referral_details(
    session: &Session,
    earned_storage: i64,
    storage_cap: Option<i64>,
) -> Result<ReferralDetails, SessionError> {
    let details = referrals::details(session.as_ref(), earned_storage, storage_cap).await?;
    Ok(ReferralDetails {
        ref_count: details.stats.ref_count,
        ref_upgrade_count: details.stats.ref_upgrade_count,
        has_applied_code: details.stats.has_applied_code,
        earned_storage: details.earned_storage,
        usable_storage: details.usable_storage,
    })
}

#[frb(non_opaque)]
pub enum ReferralCodeError {
    Invalid,
    Unavailable,
    ChangeLimitReached,
    AlreadyApplied,
    NotEligible,
    ClaimRejected,
    Other { message: String },
}

impl From<referrals::CodeError> for ReferralCodeError {
    fn from(error: referrals::CodeError) -> Self {
        use referrals::CodeError;
        match error {
            CodeError::Invalid => Self::Invalid,
            CodeError::Unavailable => Self::Unavailable,
            CodeError::ChangeLimitReached => Self::ChangeLimitReached,
            CodeError::AlreadyApplied => Self::AlreadyApplied,
            CodeError::NotEligible => Self::NotEligible,
            CodeError::ClaimRejected => Self::ClaimRejected,
            CodeError::Http(error) => Self::Other {
                message: ente_core::error::chain(&error),
            },
        }
    }
}

pub async fn change_referral_code(
    session: &Session,
    code: String,
) -> Result<(), ReferralCodeError> {
    referrals::change_code(session.as_ref(), &code)
        .await
        .map_err(Into::into)
}

pub async fn claim_referral_code(session: &Session, code: String) -> Result<(), ReferralCodeError> {
    referrals::claim_code(session.as_ref(), &code)
        .await
        .map_err(Into::into)
}
