#[cfg(not(target_os = "windows"))]
use std::fs::File;
use std::{
    collections::BTreeMap,
    fs::{self, OpenOptions},
    io::{self, Write},
    path::{Path, PathBuf},
    sync::{Mutex, PoisonError},
};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct CrashCanaryConfig {
    pub(crate) file_prefix: &'static str,
    pub(crate) label: &'static str,
    pub(crate) check_legacy_subdirs: bool,
}

const MAX_CONSECUTIVE_FAILURES: u32 = 3;

static ACTIVE_CANARIES: Mutex<BTreeMap<PathBuf, u32>> = Mutex::new(BTreeMap::new());

pub(crate) fn allowed_for_model(model_path: &str, config: CrashCanaryConfig) -> bool {
    canary_dir(model_path).is_some_and(|dir| !quarantined(&dir, config))
}

// Dropping without disarming intentionally preserves the failed-attempt record.
#[derive(Debug)]
pub(crate) struct ArmedCanary {
    path: PathBuf,
    config: CrashCanaryConfig,
    active: bool,
}

pub(crate) fn arm_canary(
    model_path: &str,
    model_namespace: &str,
    config: CrashCanaryConfig,
) -> io::Result<ArmedCanary> {
    let label = config.label;
    let dir = canary_dir(model_path).ok_or_else(|| {
        io::Error::new(
            io::ErrorKind::InvalidInput,
            format!("cannot derive {label} canary directory from model path"),
        )
    })?;
    let path = dir.join(format!("{}{model_namespace}", config.file_prefix));
    let mut active = ACTIVE_CANARIES
        .lock()
        .unwrap_or_else(PoisonError::into_inner);
    let failures = read_failure_count(&path, label)?;
    persist_failure_count(&path, failures.saturating_add(1), label)?;
    *active.entry(path.clone()).or_default() += 1;
    Ok(ArmedCanary {
        path,
        config,
        active: true,
    })
}

impl ArmedCanary {
    pub(crate) fn defer(self) -> CrashCanaryConfig {
        let mut canary = self;
        let label = canary.config.label;
        let mut active = ACTIVE_CANARIES
            .lock()
            .unwrap_or_else(PoisonError::into_inner);
        canary.active = false;
        retire_canary(&mut active, &canary.path);
        let result = read_failure_count(&canary.path, label).and_then(|failures| {
            update_failure_count(&canary.path, failures.saturating_sub(1), label)
        });
        if let Err(error) = result {
            log::warn!(
                "failed to defer {label} crash canary at '{}': {error}",
                canary.path.display()
            );
        }
        canary.config
    }

    pub(crate) fn disarm(self) {
        let mut canary = self;
        let label = canary.config.label;
        let mut active = ACTIVE_CANARIES
            .lock()
            .unwrap_or_else(PoisonError::into_inner);
        canary.active = false;
        let remaining = retire_canary(&mut active, &canary.path);
        if let Err(error) = update_failure_count(&canary.path, remaining, label) {
            log::warn!(
                "failed to disarm {label} crash canary at '{}': {error}",
                canary.path.display()
            );
        }
    }
}

impl Drop for ArmedCanary {
    fn drop(&mut self) {
        if self.active {
            let mut active = ACTIVE_CANARIES
                .lock()
                .unwrap_or_else(PoisonError::into_inner);
            retire_canary(&mut active, &self.path);
        }
    }
}

fn retire_canary(active: &mut BTreeMap<PathBuf, u32>, path: &Path) -> u32 {
    let Some(count) = active.get_mut(path) else {
        return 0;
    };
    *count -= 1;
    let remaining = *count;
    if remaining == 0 {
        active.remove(path);
    }
    remaining
}

fn update_failure_count(path: &Path, failures: u32, label: &'static str) -> io::Result<()> {
    if failures == 0 {
        remove_file_durably(path, label)
    } else {
        persist_failure_count(path, failures, label)
    }
}

fn canary_dir(model_path: &str) -> Option<PathBuf> {
    if model_path.trim().is_empty() {
        return None;
    }
    Path::new(model_path)
        .parent()?
        .parent()
        .filter(|dir| !dir.as_os_str().is_empty())
        .map(Path::to_path_buf)
}

fn is_canary(entry: &fs::DirEntry, file_prefix: &str) -> bool {
    entry
        .file_name()
        .to_str()
        .is_some_and(|name| name.starts_with(file_prefix))
}

fn quarantined(dir: &Path, config: CrashCanaryConfig) -> bool {
    let _active = ACTIVE_CANARIES
        .lock()
        .unwrap_or_else(PoisonError::into_inner);
    let Ok(entries) = fs::read_dir(dir) else {
        return true;
    };
    let mut failures = 0_u32;
    for entry in entries {
        let Ok(entry) = entry else {
            return true;
        };
        if is_canary(&entry, config.file_prefix) {
            match read_failure_count(&entry.path(), config.label) {
                Ok(count) => failures = failures.saturating_add(count),
                Err(_) => return true,
            }
        } else if config.check_legacy_subdirs {
            let Ok(kind) = entry.file_type() else {
                return true;
            };
            if kind.is_dir() && legacy_model_quarantined(&entry.path(), config) {
                return true;
            }
        }
    }
    failures >= MAX_CONSECUTIVE_FAILURES
}

fn legacy_model_quarantined(model_dir: &Path, config: CrashCanaryConfig) -> bool {
    let Ok(entries) = fs::read_dir(model_dir) else {
        return true;
    };
    entries.into_iter().any(|entry| match entry {
        Err(_) => true,
        Ok(entry) => {
            is_canary(&entry, config.file_prefix)
                && !matches!(
                    read_failure_count(&entry.path(), config.label),
                    Ok(failures) if failures < MAX_CONSECUTIVE_FAILURES
                )
        }
    })
}

fn read_failure_count(path: &Path, label: &'static str) -> io::Result<u32> {
    let contents = match fs::read_to_string(path) {
        Ok(contents) => contents,
        Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(0),
        Err(error) => return Err(error),
    };
    contents.trim().parse::<u32>().map_err(|_| {
        io::Error::new(
            io::ErrorKind::InvalidData,
            format!("invalid {label} canary contents at '{}'", path.display()),
        )
    })
}

fn persist_failure_count(path: &Path, failures: u32, label: &'static str) -> io::Result<()> {
    let mut file = OpenOptions::new()
        .create(true)
        .truncate(true)
        .write(true)
        .open(path)?;
    file.write_all(format!("{failures}\n").as_bytes())?;
    file.sync_all()?;
    sync_parent(path, label)
}

fn remove_file_durably(path: &Path, label: &'static str) -> io::Result<()> {
    match fs::remove_file(path) {
        Ok(()) => sync_parent(path, label),
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(()),
        Err(error) => Err(error),
    }
}

fn sync_parent(path: &Path, label: &'static str) -> io::Result<()> {
    let parent = path.parent().ok_or_else(|| {
        io::Error::new(
            io::ErrorKind::InvalidInput,
            format!("{label} canary path has no parent directory"),
        )
    })?;
    // std cannot fsync directories on Windows.
    #[cfg(not(target_os = "windows"))]
    return File::open(parent)?.sync_all();
    #[cfg(target_os = "windows")]
    {
        let _ = parent;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::{CrashCanaryConfig, MAX_CONSECUTIVE_FAILURES};

    const TEST_CANARY: CrashCanaryConfig = CrashCanaryConfig {
        file_prefix: ".ente-webgpu-canary-v1.",
        label: "WebGPU",
        check_legacy_subdirs: true,
    };

    fn arm_canary(model_path: &str, model_namespace: &str) -> std::io::Result<super::ArmedCanary> {
        super::arm_canary(model_path, model_namespace, TEST_CANARY)
    }

    fn quarantined(dir: &std::path::Path) -> bool {
        super::quarantined(dir, TEST_CANARY)
    }

    fn read_failure_count(path: &std::path::Path) -> std::io::Result<u32> {
        super::read_failure_count(path, TEST_CANARY.label)
    }

    fn model_path(dir: &std::path::Path) -> String {
        model_in(dir, "model")
    }

    fn model_in(dir: &std::path::Path, key: &str) -> String {
        let model_dir = dir.join(key);
        std::fs::create_dir_all(&model_dir).unwrap();
        model_dir.join("model.onnx").to_string_lossy().into_owned()
    }

    fn write_legacy_canary(dir: &std::path::Path, key: &str, failures: u32) {
        std::fs::write(
            dir.join(key)
                .join(format!("{}{key}", TEST_CANARY.file_prefix)),
            format!("{failures}\n"),
        )
        .unwrap();
    }

    #[test]
    fn single_interrupted_attempt_does_not_quarantine() {
        let dir = tempfile::tempdir().unwrap();
        let model = model_path(dir.path());

        drop(arm_canary(&model, "clip-image").unwrap());

        assert!(!quarantined(dir.path()));
    }

    #[test]
    fn consecutive_interrupted_attempts_quarantine() {
        let dir = tempfile::tempdir().unwrap();
        let model = model_path(dir.path());

        for attempt in 1..=MAX_CONSECUTIVE_FAILURES {
            assert!(
                !quarantined(dir.path()),
                "quarantined before attempt {attempt}"
            );
            drop(arm_canary(&model, "clip-image").unwrap());
        }

        assert!(quarantined(dir.path()));
    }

    #[test]
    fn deferred_preloads_preserve_failures_until_quarantine() {
        let dir = tempfile::tempdir().unwrap();
        let model = model_path(dir.path());

        for attempt in 1..=MAX_CONSECUTIVE_FAILURES {
            assert!(!quarantined(dir.path()));
            arm_canary(&model, "ocr-detection").unwrap().defer();
            let canary = arm_canary(&model, "ocr-detection").unwrap();
            assert_eq!(read_failure_count(&canary.path).unwrap(), attempt);
            drop(canary);
        }

        assert!(quarantined(dir.path()));
    }

    #[test]
    fn overlapping_success_and_deferral_clear_prior_failures() {
        for prior_failures in 0..=2 {
            let dir = tempfile::tempdir().unwrap();
            let model = model_path(dir.path());
            for _ in 0..prior_failures {
                drop(arm_canary(&model, "ocr-detection").unwrap());
            }
            let inference = arm_canary(&model, "ocr-detection").unwrap();
            let preload = arm_canary(&model, "ocr-detection").unwrap();
            let path = preload.path.clone();

            inference.disarm();

            assert_eq!(read_failure_count(&path).unwrap(), 1);
            preload.defer();
            assert!(!path.exists());
            assert!(!quarantined(dir.path()));
        }
    }

    #[test]
    fn deferring_preload_preserves_a_newer_attempt() {
        let dir = tempfile::tempdir().unwrap();
        let model = model_path(dir.path());
        let first = arm_canary(&model, "ocr-detection").unwrap();
        let preload = arm_canary(&model, "ocr-detection").unwrap();
        first.disarm();
        let newer = arm_canary(&model, "ocr-detection").unwrap();
        let path = newer.path.clone();

        preload.defer();

        assert_eq!(read_failure_count(&path).unwrap(), 1);
        let newest = arm_canary(&model, "ocr-detection").unwrap();
        newer.disarm();
        assert_eq!(read_failure_count(&path).unwrap(), 1);
        drop(newest);
        assert_eq!(read_failure_count(&path).unwrap(), 1);
    }

    #[test]
    fn preload_deferral_preserves_a_later_inference_failure() {
        for prior_failures in 0..=2 {
            let dir = tempfile::tempdir().unwrap();
            let model = model_path(dir.path());
            for _ in 0..prior_failures {
                drop(arm_canary(&model, "ocr-detection").unwrap());
            }
            let preload = arm_canary(&model, "ocr-detection").unwrap();
            let inference = arm_canary(&model, "ocr-detection").unwrap();
            let path = inference.path.clone();

            preload.defer();
            drop(inference);

            assert_eq!(read_failure_count(&path).unwrap(), prior_failures + 1);
            assert_eq!(quarantined(dir.path()), prior_failures == 2);
        }
    }

    #[test]
    fn overlapping_deferrals_preserve_only_prior_failures() {
        for prior_failures in 0..=2 {
            let dir = tempfile::tempdir().unwrap();
            let model = model_path(dir.path());
            for _ in 0..prior_failures {
                drop(arm_canary(&model, "ocr-detection").unwrap());
            }
            let first = arm_canary(&model, "ocr-detection").unwrap();
            let second = arm_canary(&model, "ocr-detection").unwrap();
            let path = first.path.clone();

            first.defer();
            second.defer();

            assert_eq!(read_failure_count(&path).unwrap(), prior_failures);
            assert!(!quarantined(dir.path()));
        }
    }

    #[test]
    fn successful_attempt_preserves_another_live_attempt() {
        let dir = tempfile::tempdir().unwrap();
        let model = model_path(dir.path());
        let first = arm_canary(&model, "ocr-detection").unwrap();
        let second = arm_canary(&model, "ocr-detection").unwrap();
        let path = second.path.clone();

        first.disarm();
        drop(second);

        assert_eq!(read_failure_count(&path).unwrap(), 1);
        arm_canary(&model, "ocr-detection").unwrap().disarm();
        assert!(!path.exists());
    }

    #[test]
    fn failed_arm_persistence_does_not_register_an_active_attempt() {
        let dir = tempfile::tempdir().unwrap();
        let model = model_path(dir.path());
        let namespace = "missing-directory/ocr-detection";
        let path = dir
            .path()
            .join(format!("{}{namespace}", TEST_CANARY.file_prefix));

        assert!(arm_canary(&model, namespace).is_err());

        assert!(!super::ACTIVE_CANARIES.lock().unwrap().contains_key(&path));
    }

    #[test]
    fn failed_deferral_retires_its_active_attempt() {
        let dir = tempfile::tempdir().unwrap();
        let model = model_path(dir.path());
        let canary = arm_canary(&model, "ocr-detection").unwrap();
        let path = canary.path.clone();
        std::fs::write(&path, "invalid count").unwrap();

        canary.defer();

        assert!(quarantined(dir.path()));
        assert!(!super::ACTIVE_CANARIES.lock().unwrap().contains_key(&path));
        std::fs::remove_file(&path).unwrap();
        arm_canary(&model, "ocr-detection").unwrap().disarm();
        assert!(!path.exists());
    }

    #[test]
    fn failed_disarm_retires_its_active_attempt() {
        let dir = tempfile::tempdir().unwrap();
        let model = model_path(dir.path());
        let canary = arm_canary(&model, "ocr-detection").unwrap();
        let path = canary.path.clone();
        std::fs::remove_file(&path).unwrap();
        std::fs::create_dir(&path).unwrap();

        canary.disarm();

        assert!(quarantined(dir.path()));
        assert!(!super::ACTIVE_CANARIES.lock().unwrap().contains_key(&path));
        std::fs::remove_dir(&path).unwrap();
        arm_canary(&model, "ocr-detection").unwrap().disarm();
        assert!(!path.exists());
    }

    #[test]
    fn successful_attempt_resets_consecutive_failures() {
        let dir = tempfile::tempdir().unwrap();
        let model = model_path(dir.path());

        drop(arm_canary(&model, "clip-image").unwrap());
        drop(arm_canary(&model, "clip-image").unwrap());
        arm_canary(&model, "clip-image").unwrap().disarm();

        assert!(!quarantined(dir.path()));
        drop(arm_canary(&model, "clip-image").unwrap());
        assert!(!quarantined(dir.path()));
    }

    #[test]
    fn canaries_live_in_the_directory_shared_by_all_models() {
        let dir = tempfile::tempdir().unwrap();
        let clip = model_in(dir.path(), "clip");

        drop(arm_canary(&clip, "clip-image").unwrap());

        assert!(
            dir.path()
                .join(format!("{}clip-image", TEST_CANARY.file_prefix))
                .exists()
        );
        assert!(
            !dir.path()
                .join("clip")
                .join(format!("{}clip-image", TEST_CANARY.file_prefix))
                .exists()
        );
    }

    #[test]
    fn failures_accumulate_across_models() {
        let dir = tempfile::tempdir().unwrap();
        let clip = model_in(dir.path(), "clip");
        let detection = model_in(dir.path(), "face-detection");
        let embedding = model_in(dir.path(), "face-embedding");

        drop(arm_canary(&clip, "clip-image").unwrap());
        drop(arm_canary(&detection, "face-detection").unwrap());
        assert!(!quarantined(dir.path()));
        drop(arm_canary(&embedding, "face-embedding").unwrap());

        assert!(quarantined(dir.path()));
    }

    #[test]
    fn success_clears_only_that_models_failures() {
        let dir = tempfile::tempdir().unwrap();
        let clip = model_in(dir.path(), "clip");
        let detection = model_in(dir.path(), "face-detection");

        drop(arm_canary(&detection, "face-detection").unwrap());
        drop(arm_canary(&detection, "face-detection").unwrap());
        arm_canary(&clip, "clip-image").unwrap().disarm();
        assert!(!quarantined(dir.path()));
        drop(arm_canary(&detection, "face-detection").unwrap());

        assert!(quarantined(dir.path()));
    }

    #[test]
    fn full_per_model_quarantine_from_earlier_versions_applies_to_every_model() {
        let dir = tempfile::tempdir().unwrap();
        model_in(dir.path(), "clip");
        model_in(dir.path(), "face-detection");

        write_legacy_canary(dir.path(), "clip", MAX_CONSECUTIVE_FAILURES);

        assert!(quarantined(dir.path()));
    }

    #[test]
    fn partial_per_model_failures_from_earlier_versions_are_not_carried_over() {
        let dir = tempfile::tempdir().unwrap();
        model_in(dir.path(), "clip");
        model_in(dir.path(), "face-detection");
        model_in(dir.path(), "face-embedding");

        write_legacy_canary(dir.path(), "clip", MAX_CONSECUTIVE_FAILURES - 1);
        write_legacy_canary(dir.path(), "face-detection", MAX_CONSECUTIVE_FAILURES - 1);

        assert!(!quarantined(dir.path()));
    }

    #[test]
    fn unlistable_per_model_folder_from_earlier_versions_fails_closed() {
        let dir = tempfile::tempdir().unwrap();

        assert!(super::legacy_model_quarantined(
            &dir.path().join("clip"),
            TEST_CANARY
        ));
    }

    #[test]
    fn unreadable_per_model_canary_from_earlier_versions_fails_closed() {
        let dir = tempfile::tempdir().unwrap();
        model_in(dir.path(), "clip");
        std::fs::write(
            dir.path()
                .join("clip")
                .join(format!("{}clip-image", TEST_CANARY.file_prefix)),
            b"not a number",
        )
        .unwrap();

        assert!(quarantined(dir.path()));
    }

    #[test]
    fn one_tripped_model_quarantines_the_whole_directory() {
        let dir = tempfile::tempdir().unwrap();
        let model = model_path(dir.path());

        for _ in 0..MAX_CONSECUTIVE_FAILURES {
            drop(arm_canary(&model, "clip-image").unwrap());
        }
        arm_canary(&model, "face-detection").unwrap().disarm();

        assert!(quarantined(dir.path()));
    }

    #[test]
    fn unreadable_canary_state_fails_closed() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(
            dir.path()
                .join(format!("{}clip-image", TEST_CANARY.file_prefix)),
            b"not a number",
        )
        .unwrap();

        assert!(quarantined(dir.path()));
    }

    #[test]
    fn arming_and_corrupt_canary_errors_use_backend_label() {
        let missing_dir_err = super::arm_canary("bad.onnx", "clip-image", TEST_CANARY).unwrap_err();
        assert!(
            missing_dir_err
                .to_string()
                .contains("cannot derive WebGPU canary directory")
        );

        let neutral = CrashCanaryConfig {
            file_prefix: ".ente-alt-canary-v1.",
            label: "accelerator",
            check_legacy_subdirs: false,
        };
        let neutral_err = super::arm_canary("bad.onnx", "clip-image", neutral).unwrap_err();
        assert!(
            neutral_err
                .to_string()
                .contains("cannot derive accelerator canary directory")
        );

        let dir = tempfile::tempdir().unwrap();
        let model = model_path(dir.path());
        std::fs::write(
            dir.path()
                .join(format!("{}clip-image", TEST_CANARY.file_prefix)),
            b"not a number",
        )
        .unwrap();
        let corrupt_err = arm_canary(&model, "clip-image").unwrap_err();
        assert!(
            corrupt_err
                .to_string()
                .contains("invalid WebGPU canary contents")
        );
    }

    #[test]
    fn separate_canary_prefixes_keep_independent_failure_budgets() {
        let alt_canary = CrashCanaryConfig {
            file_prefix: ".ente-alt-canary-v1.",
            label: "AltGpu",
            check_legacy_subdirs: false,
        };
        let dir = tempfile::tempdir().unwrap();
        let model = model_path(dir.path());

        for _ in 0..MAX_CONSECUTIVE_FAILURES {
            drop(arm_canary(&model, "clip-image").unwrap());
        }

        assert!(!super::allowed_for_model(&model, TEST_CANARY));
        assert!(super::allowed_for_model(&model, alt_canary));

        for _ in 0..MAX_CONSECUTIVE_FAILURES {
            drop(super::arm_canary(&model, "clip-image", alt_canary).unwrap());
        }
        assert!(!super::allowed_for_model(&model, alt_canary));
    }

    #[test]
    fn disabling_legacy_subdirs_ignores_legacy_canary_directories() {
        let alt_legacy = CrashCanaryConfig {
            file_prefix: TEST_CANARY.file_prefix,
            label: "AltGpu",
            check_legacy_subdirs: false,
        };
        let dir = tempfile::tempdir().unwrap();
        let model = model_in(dir.path(), "clip");
        write_legacy_canary(dir.path(), "clip", MAX_CONSECUTIVE_FAILURES);

        assert!(!super::allowed_for_model(&model, TEST_CANARY));
        assert!(super::allowed_for_model(&model, alt_legacy));
    }
}
