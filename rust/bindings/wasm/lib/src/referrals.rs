use ente_accounts::referrals;
use serde::Serialize;
use tsify::Tsify;
use wasm_bindgen::prelude::*;

use crate::session::{Error, Session};

#[derive(Serialize, Tsify)]
#[serde(rename_all = "camelCase")]
pub struct ReferralView {
    is_enabled: bool,
    #[serde(rename = "storageInGB")]
    storage_in_gb: i32,
    code: String,
    enable_apply_code: bool,
    is_family_member: bool,
    claimed_storage: i64,
    #[tsify(optional)]
    remaining_code_change_attempts: Option<i32>,
}

#[derive(Serialize, Tsify)]
#[serde(rename_all = "camelCase")]
pub struct ReferralDetails {
    ref_count: i32,
    ref_upgrade_count: i32,
    has_applied_code: bool,
    earned_storage: i64,
    #[tsify(optional)]
    usable_storage: Option<i64>,
}

#[wasm_bindgen(js_name = getReferralView)]
pub async fn get_referral_view(
    session: &Session,
) -> Result<<ReferralView as Tsify>::JsType, Error> {
    let view = referrals::view(session.inner()).await?;
    Ok(ReferralView {
        is_enabled: view.plan_info.is_enabled,
        storage_in_gb: view.plan_info.storage_in_gb,
        code: view.code,
        enable_apply_code: view.enable_apply_code,
        is_family_member: view.is_family_member,
        claimed_storage: view.claimed_storage,
        remaining_code_change_attempts: view.remaining_code_change_attempts,
    }
    .into_js()?)
}

#[wasm_bindgen(js_name = getReferralDetails)]
pub async fn get_referral_details(
    session: &Session,
    earned_storage: i64,
    storage_cap: Option<i64>,
) -> Result<<ReferralDetails as Tsify>::JsType, Error> {
    let details = referrals::details(session.inner(), earned_storage, storage_cap).await?;
    Ok(ReferralDetails {
        ref_count: details.stats.ref_count,
        ref_upgrade_count: details.stats.ref_upgrade_count,
        has_applied_code: details.stats.has_applied_code,
        earned_storage: details.earned_storage,
        usable_storage: details.usable_storage,
    }
    .into_js()?)
}

fn code_error(error: referrals::CodeError) -> JsValue {
    use referrals::CodeError;
    let name = match error {
        CodeError::Invalid => Some("invalid_referral_code"),
        CodeError::Unavailable => Some("referral_code_unavailable"),
        CodeError::ChangeLimitReached => Some("referral_change_limit_reached"),
        CodeError::AlreadyApplied => Some("referral_already_applied"),
        CodeError::NotEligible => Some("referral_not_eligible"),
        CodeError::ClaimRejected => Some("referral_claim_rejected"),
        CodeError::Http(_) => None,
    };
    crate::js_error(&error, name)
}

#[wasm_bindgen(js_name = changeReferralCode)]
pub async fn change_referral_code(session: &Session, code: &str) -> Result<(), JsValue> {
    referrals::change_code(session.inner(), code)
        .await
        .map_err(code_error)
}

#[wasm_bindgen(js_name = claimReferralCode)]
pub async fn claim_referral_code(session: &Session, code: &str) -> Result<(), JsValue> {
    referrals::claim_code(session.inner(), code)
        .await
        .map_err(code_error)
}
