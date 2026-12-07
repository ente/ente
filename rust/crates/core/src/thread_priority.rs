pub fn lower_current_thread_to_background_priority() {
    platform::lower_current_thread_to_background_priority();
}

pub fn start_threads_at_default_priority<T: Send>(start: impl FnOnce() -> T + Send) -> T {
    platform::start_threads_at_default_priority(start)
}

#[cfg(target_os = "android")]
mod platform {
    const THREAD_PRIORITY_DEFAULT: libc::c_int = 0;
    const THREAD_PRIORITY_BACKGROUND: libc::c_int = 10;

    pub(super) fn lower_current_thread_to_background_priority() {
        set_current_thread_nice(THREAD_PRIORITY_BACKGROUND);
    }

    pub(super) fn start_threads_at_default_priority<T: Send>(
        start: impl FnOnce() -> T + Send,
    ) -> T {
        std::thread::scope(|scope| {
            scope
                .spawn(|| {
                    set_current_thread_nice(THREAD_PRIORITY_DEFAULT);
                    start()
                })
                .join()
                .unwrap_or_else(|panic| std::panic::resume_unwind(panic))
        })
    }

    #[expect(
        unsafe_code,
        reason = "gettid and setpriority only read or change the calling thread's nice value"
    )]
    fn set_current_thread_nice(nice: libc::c_int) {
        let tid = unsafe { libc::gettid() } as libc::id_t;
        if unsafe { libc::setpriority(libc::PRIO_PROCESS, tid, nice) } != 0 {
            log::warn!(
                "could not set thread nice value {nice}: {}",
                std::io::Error::last_os_error()
            );
        }
    }
}

#[cfg(target_os = "ios")]
mod platform {
    use libc::qos_class_t;

    #[expect(
        unsafe_code,
        reason = "pthread_set_qos_class_self_np only changes the calling thread's QoS class"
    )]
    pub(super) fn lower_current_thread_to_background_priority() {
        let lowered =
            unsafe { libc::pthread_set_qos_class_self_np(qos_class_t::QOS_CLASS_UTILITY, 0) };
        if lowered != 0 {
            log::warn!("could not lower thread QoS class: {lowered}");
        }
    }

    pub(super) fn start_threads_at_default_priority<T>(start: impl FnOnce() -> T) -> T {
        start()
    }
}

#[cfg(not(any(target_os = "android", target_os = "ios")))]
mod platform {
    pub(super) fn lower_current_thread_to_background_priority() {}

    pub(super) fn start_threads_at_default_priority<T>(start: impl FnOnce() -> T) -> T {
        start()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn helpers_preserve_return_values() {
        assert_eq!(start_threads_at_default_priority(|| "ok"), "ok");
        lower_current_thread_to_background_priority();
    }
}
