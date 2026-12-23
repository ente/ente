use anyhow::{Result, ensure};
use ente_accounts::{details, referrals};
use ente_core::Session;
use serde_json::json;

use crate::{
    api,
    args::{App, Options, ReferralCommand},
    family::confirm,
    output,
    vault::State,
};

pub async fn run(
    command: ReferralCommand,
    selected: Option<&str>,
    app: Option<App>,
    options: &Options,
) -> Result<()> {
    ensure!(!options.offline, "referrals require network access");
    if let ReferralCommand::Change { yes, .. } | ReferralCommand::Claim { yes, .. } = &command {
        ensure!(
            *yes || options.can_prompt(),
            "this change requires confirmation; supply --yes when running without interactive prompts"
        );
    }
    let state = State::load()?;
    let account = &state.accounts[state.resolve(selected)?];
    let session = api::session(account, account.app(app)?, !options.offline).await?;
    match command {
        ReferralCommand::View => show(&session, options.json).await,
        ReferralCommand::Claim { code, yes } => {
            confirm(
                &format!("Apply {code} to your account? This cannot be undone."),
                yes,
            )?;
            referrals::claim_code(&session, &code).await?;
            output::action(
                options.json,
                &json!({"claimed": true}),
                "Referral code applied.",
            )
        }
        ReferralCommand::Change { code, yes } => {
            let view = referrals::view(&session).await?;
            ensure!(
                !view.is_family_member,
                "only the family admin can change the referral code"
            );
            let code = code.trim().to_uppercase();
            if !view.code.eq_ignore_ascii_case(&code) {
                let mut prompt = format!("Change your referral code to {code}?");
                if let Some(attempts) = view.remaining_code_change_attempts
                    && attempts > 0
                {
                    let left = attempts - 1;
                    let plural = if left == 1 { "" } else { "s" };
                    prompt += &format!(" {left} change{plural} left after this.");
                }
                confirm(&prompt, yes)?;
                referrals::change_code(&session, &code).await?;
            }
            output::action(options.json, &json!({"code": code}), "Referral code saved.")
        }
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
            "earnedStorage": details.earned_storage,
        });
        if !view.is_family_member
            && let Some(attempts) = view.remaining_code_change_attempts
        {
            report["remainingCodeChangeAttempts"] = attempts.into();
        }
        if let Some(bytes) = details.usable_storage {
            report["usableStorage"] = bytes.into();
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
    if view.is_family_member {
        fields.push(("Code changes", "Admin only".into()));
    } else if let Some(attempts) = view.remaining_code_change_attempts {
        fields.push(("Changes left", attempts.to_string()));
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
