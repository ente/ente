pub use ente_lock::{Attempt, AttemptStatus, SecretHash, SecretMethod, VerifiedSecret};
use flutter_rust_bridge::frb;

#[frb(opaque)]
pub struct LockPolicy {
    pub(crate) legacy_photos: bool,
}

impl LockPolicy {
    #[frb(sync)]
    pub fn attempts(
        &self,
        failed_attempts: i64,
        cooldown_until: Option<i64>,
        now_ms: i64,
        logged_in: bool,
    ) -> AttemptStatus {
        Attempt {
            failed_attempts,
            cooldown_until,
        }
        .status(now_ms, logged_in)
    }

    pub fn create_secret(&self, secret: String) -> Result<SecretHash, String> {
        ente_lock::create_secret(&secret).map_err(|e| e.to_string())
    }

    pub fn verify_secret(
        &self,
        config: String,
        secret: String,
    ) -> Result<Option<VerifiedSecret>, String> {
        ente_lock::Verifier::from_config(&config)
            .and_then(|verifier| verifier.verify(&secret, self.legacy_photos))
            .map_err(|e| e.to_string())
    }
}

#[frb(mirror(Attempt))]
pub struct _Attempt {
    pub failed_attempts: i64,
    pub cooldown_until: Option<i64>,
}

#[frb(mirror(AttemptStatus))]
pub struct _AttemptStatus {
    pub logout: bool,
    pub cooldown_ms: i64,
    pub remaining_ms: i64,
    pub reservation: Option<Attempt>,
}

#[frb(mirror(SecretHash))]
pub struct _SecretHash {
    pub salt: String,
    pub hash: String,
    pub mem_limit: u32,
    pub ops_limit: u32,
}

#[frb(mirror(SecretMethod))]
pub enum _SecretMethod {
    Pin,
    Password,
}

#[frb(mirror(VerifiedSecret))]
pub struct _VerifiedSecret {
    pub method: SecretMethod,
    pub replacement_hash: Option<String>,
}
