#[cfg(any(target_os = "android", target_os = "ios"))]
pub(crate) fn run_at_background_priority<T: Send>(work: impl FnOnce() -> T + Send) -> T {
    use std::sync::OnceLock;

    use ente_core::thread_priority::{self, lower_current_thread_to_background_priority};
    use rayon::{ThreadPool, ThreadPoolBuilder};

    static POOL: OnceLock<Option<ThreadPool>> = OnceLock::new();
    let pool = POOL.get_or_init(|| {
        ThreadPoolBuilder::new()
            .thread_name(|index| format!("ml-background-{index}"))
            .start_handler(|_| lower_current_thread_to_background_priority())
            .build()
            .ok()
    });
    match pool {
        Some(pool) => pool.install(work),
        None => thread_priority::run_at_background_priority(work),
    }
}

#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub(crate) fn run_at_background_priority<T: Send>(work: impl FnOnce() -> T + Send) -> T {
    work()
}
