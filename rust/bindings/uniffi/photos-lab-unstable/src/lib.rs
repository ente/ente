uniffi::setup_scaffolding!("photos_lab_unstable");
accounts::uniffi_reexport_scaffolding!();
local_media_unstable::uniffi_reexport_scaffolding!();

use std::sync::Once;

static PANIC_HOOK: Once = Once::new();

// Abort on the panicking thread so native crash reports retain the Rust stack.
#[uniffi::export]
pub fn install_abort_panic_hook() {
    PANIC_HOOK.call_once(|| {
        std::panic::set_hook(Box::new(|_| {
            std::process::abort();
        }));
    });
}
