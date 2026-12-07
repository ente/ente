use flutter_rust_bridge::frb;

pub mod types;
use types::LockPolicy;

#[frb(sync)]
pub fn lock_policy(legacy_photos: bool) -> LockPolicy {
    LockPolicy { legacy_photos }
}
