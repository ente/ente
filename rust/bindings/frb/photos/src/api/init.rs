use std::sync::LazyLock;

use ente_core::thread_priority::start_threads_at_default_priority;
use flutter_rust_bridge::{DefaultHandler, SimpleThreadPool};

pub static FLUTTER_RUST_BRIDGE_HANDLER: LazyLock<DefaultHandler<SimpleThreadPool>> =
    LazyLock::new(|| {
        start_threads_at_default_priority(
            || DefaultHandler::new_simple(SimpleThreadPool::default()),
        )
    });

#[flutter_rust_bridge::frb(init)]
pub fn init_app() {
    // Install before FRB claims the process logger.
    #[cfg(feature = "flutter")]
    crate::api::log::install();
    flutter_rust_bridge::setup_default_user_utils();
}
