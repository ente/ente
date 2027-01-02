uniffi::setup_scaffolding!("photos_lab_unstable");
accounts::uniffi_reexport_scaffolding!();
local_media_unstable::uniffi_reexport_scaffolding!();

use std::{
    path::Path,
    sync::{Arc, Once},
};

use accounts::RustLoginStore;
pub use ente_photos_lab_native_unstable::SyncError;

#[uniffi::remote(Error)]
#[uniffi(flat_error)]
pub enum SyncError {
    SignedOut,
    Locked,
    Account,
    Superseded,
    Remote,
    Io,
    Database,
    Encoding,
}

#[uniffi::export(async_runtime = "tokio")]
pub async fn sync_catalog(
    logins: Arc<RustLoginStore>,
    login_id: String,
    root: String,
) -> Result<(), SyncError> {
    let id = login_id.parse().map_err(|_| SyncError::SignedOut)?;
    ente_photos_lab_native_unstable::sync_catalog(&logins.inner(), id, Path::new(&root)).await
}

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
