uniffi::setup_scaffolding!("photos_lab_unstable");
accounts::uniffi_reexport_scaffolding!();
local_media_unstable::uniffi_reexport_scaffolding!();

use std::sync::{Arc, Once};

static PANIC_HOOK: Once = Once::new();

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum PhotosLabError {
    #[error("Account store error")]
    AccountStore,
}

/// Abort on the panicking thread so native crash reports retain the Rust stack.
#[uniffi::export]
pub fn install_abort_panic_hook() {
    PANIC_HOOK.call_once(|| {
        std::panic::set_hook(Box::new(|_| {
            std::process::abort();
        }));
    });
}

#[uniffi::export]
pub fn selected_login_id(
    store: Arc<accounts::RustLoginStore>,
) -> Result<Option<String>, PhotosLabError> {
    let snapshot = store
        .inner()
        .snapshot()
        .map_err(|_| PhotosLabError::AccountStore)?;
    Ok(snapshot.selected.map(|id| id.to_string()))
}
