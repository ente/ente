uniffi::setup_scaffolding!("ente_auth_autofill_uniffi");

use std::sync::Arc;

use ente_auth::{autofill, codes};
use ente_lock::{Attempt, Config, LockMethod};

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum AutoFillError {
    #[error("invalid autofill data")]
    InvalidData,
    #[error("invalid app lock record")]
    InvalidLock,
    #[error("app lock key derivation failed")]
    LockDerivationFailed,
}

impl From<codes::Error> for AutoFillError {
    fn from(_: codes::Error) -> Self {
        Self::InvalidData
    }
}

#[derive(uniffi::Record)]
pub struct AutoFillEntry {
    pub id: String,
    pub issuer: String,
    pub account: String,
}

impl From<&codes::Entry> for AutoFillEntry {
    fn from(entry: &codes::Entry) -> Self {
        Self {
            id: entry.id.clone(),
            issuer: entry.issuer.clone(),
            account: entry.account.clone(),
        }
    }
}

#[derive(uniffi::Record)]
pub struct AutoFillPartition {
    pub suggested: Vec<AutoFillEntry>,
    pub others: Vec<AutoFillEntry>,
}

#[derive(uniffi::Object)]
pub struct AutoFillCodes(autofill::Payload);

#[uniffi::export]
pub fn decode_autofill(data: Vec<u8>) -> Result<Arc<AutoFillCodes>, AutoFillError> {
    Ok(Arc::new(AutoFillCodes(autofill::Payload::decode(&data)?)))
}

#[uniffi::export]
impl AutoFillCodes {
    pub fn is_empty(&self) -> bool {
        self.0.snapshot.entries.is_empty()
    }

    pub fn logged_in(&self) -> bool {
        self.0.logged_in
    }

    pub fn entries(&self) -> Vec<AutoFillEntry> {
        self.0
            .snapshot
            .entries
            .iter()
            .map(AutoFillEntry::from)
            .collect()
    }

    pub fn partition(&self, query: String, site: Option<String>) -> AutoFillPartition {
        let (suggested, others) =
            autofill::filter_entries(&self.0.snapshot.entries, &query, site.as_deref());
        AutoFillPartition {
            suggested: suggested.into_iter().map(AutoFillEntry::from).collect(),
            others: others.into_iter().map(AutoFillEntry::from).collect(),
        }
    }

    pub fn code(&self, id: String, unix_ms: i64) -> Option<String> {
        self.0.code(&id, unix_ms)
    }
}

#[uniffi::export]
pub fn autofill_site_name(service_identifier: String, is_url: bool) -> Option<String> {
    autofill::site_name(&service_identifier, is_url)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum LockKind {
    None,
    Device,
    Pin,
    Password,
}

#[derive(uniffi::Record)]
pub struct LockPolicyInfo {
    pub kind: LockKind,
    pub pin_length: Option<u8>,
}

#[derive(uniffi::Record)]
pub struct LockAttemptInfo {
    pub logout: bool,
    pub cooldown_ms: i64,
    pub remaining_ms: i64,
    pub can_attempt: bool,
    pub failed_attempts: i64,
    pub next_state_json: Option<String>,
    pub clamped_state_json: Option<String>,
}

#[derive(uniffi::Record)]
pub struct LockVerifyResult {
    pub matched: bool,
    pub replacement_config_json: Option<String>,
}

#[uniffi::export]
pub fn parse_lock_config(config_json: String) -> Result<LockPolicyInfo, AutoFillError> {
    let config = Config::decode(&config_json).map_err(|_| AutoFillError::InvalidLock)?;
    let kind = match config.method() {
        None => LockKind::None,
        Some(LockMethod::Device) => LockKind::Device,
        Some(LockMethod::Pin) => LockKind::Pin,
        Some(LockMethod::Password) => LockKind::Password,
    };
    Ok(LockPolicyInfo {
        kind,
        pin_length: config.pin_length(),
    })
}

#[uniffi::export]
pub fn check_lock_attempts(
    state_json: Option<String>,
    now_ms: i64,
    logged_in: bool,
) -> Result<LockAttemptInfo, AutoFillError> {
    let attempt = state_json
        .as_deref()
        .map(Attempt::decode)
        .transpose()
        .map_err(|_| AutoFillError::InvalidLock)?
        .unwrap_or_default();
    let clamped = attempt.clamped(now_ms);
    let effective = clamped.unwrap_or(attempt);
    let status = effective.status(now_ms, logged_in);
    let clamped_state_json = clamped
        .map(|a| a.encode())
        .transpose()
        .map_err(|_| AutoFillError::InvalidLock)?;
    let next_state_json = status
        .reservation
        .map(|a| a.encode())
        .transpose()
        .map_err(|_| AutoFillError::InvalidLock)?;
    Ok(LockAttemptInfo {
        logout: status.logout,
        cooldown_ms: status.cooldown_ms,
        remaining_ms: status.remaining_ms,
        can_attempt: status.reservation.is_some(),
        failed_attempts: effective.failed_attempts,
        next_state_json,
        clamped_state_json,
    })
}

#[uniffi::export]
pub fn verify_lock_secret(
    config_json: String,
    secret: String,
) -> Result<LockVerifyResult, AutoFillError> {
    let config = Config::decode(&config_json).map_err(|_| AutoFillError::InvalidLock)?;
    let verified = config.verify(&secret, false).map_err(|err| match err {
        ente_lock::Error::Derivation(_) => AutoFillError::LockDerivationFailed,
        _ => AutoFillError::InvalidLock,
    })?;
    let replacement_config_json = verified
        .as_ref()
        .and_then(|v| v.replacement.as_ref())
        .map(Config::encode)
        .transpose()
        .map_err(|_| AutoFillError::InvalidLock)?;
    Ok(LockVerifyResult {
        matched: verified.is_some(),
        replacement_config_json,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use ente_lock::SecretMethod;

    const PAYLOAD: &[u8] = br#"{"v":1,"timeOffsetMs":30000,"loggedIn":true,"snapshot":{"entries":[{"id":"7","issuer":"github.com","account":"a","secret":"MTIzNDU2Nzg5MDEyMzQ1Njc4OTA=","generator":"totp","algorithm":"sha1","digits":6,"period":30,"pinned":false,"tags":[]},{"id":"8","issuer":"Ente","account":"b","secret":"MTIzNDU2Nzg5MDEyMzQ1Njc4OTA=","generator":"totp","algorithm":"sha1","digits":6,"period":30,"pinned":false,"tags":[]}]}}"#;

    #[test]
    fn decodes_codes_and_matches_site_through_binding() {
        let codes = decode_autofill(PAYLOAD.to_vec()).unwrap();
        assert!(!codes.is_empty());
        assert!(codes.logged_in());
        let site = autofill_site_name("https://login.github.com/session".into(), true);
        assert_eq!(site.as_deref(), Some("github"));
        let partition = codes.partition(String::new(), site);
        assert_eq!(partition.suggested.len(), 1);
        assert_eq!(partition.suggested[0].id, "7");
        assert_eq!(partition.others.len(), 1);
        assert_eq!(codes.code("7".into(), 29_000).as_deref(), Some("287082"));
    }

    #[test]
    fn enforces_lock_attempts_cooldown_and_logout_through_binding() {
        let config = Config::with_secret(SecretMethod::Pin, "123456", 5000)
            .unwrap()
            .encode()
            .unwrap();
        let policy = parse_lock_config(config.clone()).unwrap();
        assert_eq!(policy.kind, LockKind::Pin);
        assert_eq!(policy.pin_length, Some(6));

        let mut state_json = None;
        let mut now_ms = 1_000;
        for attempt in 1..=10 {
            let info = check_lock_attempts(state_json.clone(), now_ms, true).unwrap();
            assert!(!info.logout);
            assert!(info.can_attempt);
            state_json = info.next_state_json;
            if attempt >= 5 {
                let cooldown = check_lock_attempts(state_json.clone(), now_ms, true).unwrap();
                assert!(!cooldown.can_attempt);
                assert!(cooldown.remaining_ms > 0);
                now_ms += cooldown.remaining_ms;
            }
        }
        let locked_out = check_lock_attempts(state_json, now_ms, true).unwrap();
        assert!(locked_out.logout);
        assert!(!locked_out.can_attempt);

        assert!(!verify_lock_secret(config.clone(), "000000".into()).unwrap().matched);
        assert!(verify_lock_secret(config, "123456".into()).unwrap().matched);
    }
}
