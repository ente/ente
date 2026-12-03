pub fn run_at_background_priority<T>(work: impl FnOnce() -> T) -> T {
    let _priority = platform::BackgroundPriority::enter();
    work()
}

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

    pub(super) struct BackgroundPriority {
        tid: libc::id_t,
        previous_nice: libc::c_int,
    }

    impl BackgroundPriority {
        #[expect(
            unsafe_code,
            reason = "gettid, getpriority and setpriority only read or change the calling thread's nice value, and __errno points at the calling thread's errno"
        )]
        pub(super) fn enter() -> Option<Self> {
            let tid = unsafe { libc::gettid() } as libc::id_t;
            unsafe { *libc::__errno() = 0 };
            let previous_nice = unsafe { libc::getpriority(libc::PRIO_PROCESS, tid) };
            if previous_nice == -1 && unsafe { *libc::__errno() } != 0 {
                return None;
            }
            if previous_nice >= THREAD_PRIORITY_BACKGROUND {
                return None;
            }
            if unsafe { libc::setpriority(libc::PRIO_PROCESS, tid, THREAD_PRIORITY_BACKGROUND) }
                != 0
            {
                log::warn!(
                    "could not lower thread nice value: {}",
                    std::io::Error::last_os_error()
                );
                return None;
            }
            Some(Self { tid, previous_nice })
        }
    }

    impl Drop for BackgroundPriority {
        #[expect(
            unsafe_code,
            reason = "setpriority restores the nice value this thread had before entering"
        )]
        fn drop(&mut self) {
            if unsafe { libc::setpriority(libc::PRIO_PROCESS, self.tid, self.previous_nice) } != 0 {
                log::warn!(
                    "could not restore thread nice value {}: {}",
                    self.previous_nice,
                    std::io::Error::last_os_error()
                );
            }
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

    pub(super) struct BackgroundPriority {
        previous_class: qos_class_t,
        previous_relative_priority: libc::c_int,
    }

    impl BackgroundPriority {
        #[expect(
            unsafe_code,
            reason = "pthread QoS calls only read or change the calling thread's QoS class through valid out-pointers"
        )]
        pub(super) fn enter() -> Option<Self> {
            let mut current_class = qos_class_t::QOS_CLASS_UNSPECIFIED;
            let mut previous_relative_priority = 0;
            let read = unsafe {
                libc::pthread_get_qos_class_np(
                    libc::pthread_self(),
                    &mut current_class,
                    &mut previous_relative_priority,
                )
            };
            if read != 0 {
                return None;
            }
            let previous_class = match current_class {
                qos_class_t::QOS_CLASS_UTILITY | qos_class_t::QOS_CLASS_BACKGROUND => return None,
                qos_class_t::QOS_CLASS_UNSPECIFIED => qos_class_t::QOS_CLASS_DEFAULT,
                class => class,
            };
            let lowered =
                unsafe { libc::pthread_set_qos_class_self_np(qos_class_t::QOS_CLASS_UTILITY, 0) };
            if lowered != 0 {
                log::warn!("could not lower thread QoS class: {lowered}");
                return None;
            }
            Some(Self {
                previous_class,
                previous_relative_priority,
            })
        }
    }

    impl Drop for BackgroundPriority {
        #[expect(
            unsafe_code,
            reason = "pthread_set_qos_class_self_np restores the calling thread's QoS class"
        )]
        fn drop(&mut self) {
            let restored = unsafe {
                libc::pthread_set_qos_class_self_np(
                    self.previous_class,
                    self.previous_relative_priority,
                )
            };
            if restored != 0 {
                log::warn!("could not restore thread QoS class: {restored}");
            }
        }
    }
}

#[cfg(not(any(target_os = "android", target_os = "ios")))]
mod platform {
    pub(super) fn lower_current_thread_to_background_priority() {}

    pub(super) fn start_threads_at_default_priority<T>(start: impl FnOnce() -> T) -> T {
        start()
    }

    pub(super) struct BackgroundPriority;

    impl BackgroundPriority {
        pub(super) fn enter() -> Option<Self> {
            None
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn helpers_preserve_return_values() {
        assert_eq!(run_at_background_priority(|| 42), 42);
        assert_eq!(start_threads_at_default_priority(|| "ok"), "ok");
        lower_current_thread_to_background_priority();
    }
}
