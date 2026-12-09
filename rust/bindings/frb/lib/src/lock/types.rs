pub use ente_lock::{Attempt, AttemptStatus, LockMethod, SecretMethod};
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

    #[frb(sync)]
    pub fn read_config(&self, encoded: String) -> Result<LockRecord, String> {
        ente_lock::Config::decode(&encoded)
            .map(LockRecord)
            .map_err(|e| e.to_string())
    }

    #[frb(sync)]
    pub fn migrate(
        &self,
        legacy: LegacyLock,
        wall_now_ms: i64,
        boot_now_ms: i64,
    ) -> Option<Migration> {
        legacy
            .migrate(wall_now_ms, boot_now_ms)
            .map(|(config, attempts)| Migration {
                config: LockRecord(config),
                attempts,
            })
    }

    #[frb(sync)]
    pub fn without_secret(&self, device_lock: bool, auto_lock_ms: Option<i64>) -> LockRecord {
        LockRecord(ente_lock::Config::without_secret(device_lock, auto_lock_ms))
    }

    #[frb(sync)]
    pub fn new_pin_length(&self, debug_build: bool) -> u8 {
        ente_lock::new_pin_length(debug_build)
    }

    pub fn create_secret(
        &self,
        method: SecretMethod,
        secret: String,
        auto_lock_ms: i64,
    ) -> Result<LockRecord, String> {
        ente_lock::Config::with_secret(method, &secret, auto_lock_ms)
            .map(LockRecord)
            .map_err(|e| e.to_string())
    }

    pub fn verify_secret(
        &self,
        config: &LockRecord,
        secret: String,
    ) -> Result<Option<Verification>, String> {
        config
            .0
            .verify(&secret, self.legacy_photos)
            .map(|result| {
                result.map(|v| Verification {
                    replacement: v.replacement.map(LockRecord),
                })
            })
            .map_err(|e| e.to_string())
    }
}

#[frb(opaque)]
pub struct LockRecord(ente_lock::Config);

impl LockRecord {
    #[frb(sync)]
    pub fn encode(&self) -> Result<String, String> {
        self.0.encode().map_err(|e| e.to_string())
    }

    #[frb(sync)]
    pub fn method(&self) -> Option<LockMethod> {
        self.0.method()
    }

    #[frb(sync)]
    pub fn has_legacy_pin(&self) -> bool {
        self.0.has_legacy_pin()
    }

    #[frb(sync)]
    pub fn pin_length(&self) -> Option<u8> {
        self.0.pin_length()
    }

    #[frb(sync)]
    pub fn auto_lock_ms(&self) -> i64 {
        self.0.auto_lock_ms()
    }

    #[frb(sync)]
    pub fn with_auto_lock(&self, auto_lock_ms: i64) -> LockRecord {
        LockRecord(self.0.with_auto_lock(auto_lock_ms))
    }
}

#[frb(non_opaque)]
pub struct Migration {
    pub config: LockRecord,
    pub attempts: Attempt,
}

pub struct Verification {
    pub replacement: Option<LockRecord>,
}

pub use ente_lock::LegacyLock;

#[frb(mirror(LegacyLock))]
pub struct _LegacyLock {
    pub salt: Option<String>,
    pub pin_hash: Option<String>,
    pub password_hash: Option<String>,
    pub device_lock: bool,
    pub marked_locked: bool,
    pub auto_lock_ms: Option<i64>,
    pub attempts: Attempt,
}

#[frb(mirror(LockMethod))]
pub enum _LockMethod {
    Device,
    Pin,
    Password,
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

#[frb(mirror(SecretMethod))]
pub enum _SecretMethod {
    Pin,
    Password,
}
