use anyhow::{Result, ensure};
use ente_accounts::{details, referrals};
use ente_core::Session;
use serde_json::json;

use crate::{
    api,
    args::{App, Options, ReferralCommand},
    output,
    vault::State,
};

pub async fn run(
    command: Option<ReferralCommand>,
    selected: Option<&str>,
    app: Option<App>,
    options: &Options,
) -> Result<()> {
    ensure!(!options.offline, "referrals require network access");
    let state = State::load()?;
    let account = &state.accounts[state.resolve(selected)?];
    let session = api::session(account, account.app(app)?, !options.offline).await?;
    match command {
        Some(ReferralCommand::Claim { code }) => {
            referrals::claim_code(&session, &code).await?;
            output::action(
                options.json,
                &json!({"claimed": true}),
                "Referral code applied.",
            )
        }
        Some(ReferralCommand::Change { code }) => {
            let view = referrals::view(&session).await?;
            ensure!(
                !view.is_family_member,
                "only the family admin can change the referral code"
            );
            let code = code.trim().to_uppercase();
            if !view.code.eq_ignore_ascii_case(&code) {
                referrals::change_code(&session, &code).await?;
            }
            output::action(options.json, &json!({"code": code}), "Referral code saved.")
        }
        None => show(&session, options.json).await,
    }
}

async fn show(session: &Session, as_json: bool) -> Result<()> {
    let (view, account) = tokio::try_join!(referrals::view(session), details::get(session))?;
    let details =
        referrals::details(session, view.claimed_storage, account.referral_storage_cap).await?;
    let stats = details.stats;
    if as_json {
        let mut report = json!({
            "code": view.code,
            "isEnabled": view.plan_info.is_enabled,
            "enableApplyCode": view.enable_apply_code,
            "refCount": stats.ref_count,
            "refUpgradeCount": stats.ref_upgrade_count,
            "hasAppliedCode": stats.has_applied_code,
            "earnedBytes": details.earned_storage,
        });
        if let Some(attempts) = view.remaining_code_change_attempts {
            report["remainingCodeChangeAttempts"] = attempts.into();
        }
        if let Some(bytes) = details.usable_storage {
            report["usableBytes"] = bytes.into();
        }
        return output::json(&report);
    }
    let mut fields = vec![
        ("Code", output::escape_controls(&view.code)),
        (
            "Referrals",
            if view.plan_info.is_enabled {
                "enabled"
            } else {
                "paused"
            }
            .into(),
        ),
        (
            "Can claim code",
            if view.enable_apply_code { "yes" } else { "no" }.into(),
        ),
        ("Used your code", stats.ref_count.to_string()),
        ("Eligible", stats.ref_upgrade_count.to_string()),
    ];
    if let Some(attempts) = view.remaining_code_change_attempts {
        let remaining = if view.is_family_member {
            format!("{attempts} (admin only)")
        } else {
            attempts.to_string()
        };
        fields.push(("Changes left", remaining));
    }
    if stats.has_applied_code {
        fields.push(("Claimed by you", "1".into()));
    }
    fields.push(("Earned", output::storage_size(details.earned_storage)));
    if let Some(bytes) = details.usable_storage {
        fields.push(("Usable", output::storage_size(bytes)));
    }
    output::write_fields(&fields)
}
