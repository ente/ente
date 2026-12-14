#[derive(Clone, Copy)]
pub(crate) enum BackgroundPool {
    Decode,
    Inference,
}

#[cfg(any(target_os = "android", target_os = "ios"))]
pub(crate) fn run_at_background_priority<T: Send>(
    pool: BackgroundPool,
    work: impl FnOnce() -> T + Send,
) -> T {
    use std::num::NonZeroUsize;
    use std::sync::OnceLock;

    use ente_core::thread_priority::lower_current_thread_to_background_priority;
    use rayon::{ThreadPool, ThreadPoolBuilder};

    const MAX_ML_BACKGROUND_THREADS: usize = 4;

    static INFERENCE_POOL: OnceLock<Option<ThreadPool>> = OnceLock::new();
    static DECODE_POOL: OnceLock<Option<ThreadPool>> = OnceLock::new();

    fn build_pool(name: &'static str) -> Option<ThreadPool> {
        let num_threads = std::thread::available_parallelism()
            .map(NonZeroUsize::get)
            .unwrap_or(MAX_ML_BACKGROUND_THREADS)
            .min(MAX_ML_BACKGROUND_THREADS);
        ThreadPoolBuilder::new()
            .num_threads(num_threads)
            .thread_name(move |index| format!("{name}-{index}"))
            .start_handler(|_| lower_current_thread_to_background_priority())
            .build()
            .ok()
    }

    let inference_pool = INFERENCE_POOL
        .get_or_init(|| build_pool("ml-background"))
        .as_ref();
    let thread_pool = match pool {
        BackgroundPool::Inference => inference_pool,
        BackgroundPool::Decode => DECODE_POOL
            .get_or_init(|| build_pool("ml-decode"))
            .as_ref()
            .or(inference_pool),
    };
    match thread_pool {
        Some(thread_pool) => thread_pool.install(work),
        None => work(),
    }
}

#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub(crate) fn run_at_background_priority<T: Send>(
    _pool: BackgroundPool,
    work: impl FnOnce() -> T + Send,
) -> T {
    work()
}
