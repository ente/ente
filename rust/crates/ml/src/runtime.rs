use std::{
    sync::{Mutex, MutexGuard, PoisonError},
    thread,
    time::{Duration, Instant},
};

use once_cell::sync::Lazy;

use crate::{
    background_priority::{BackgroundPool, run_at_background_priority},
    error::{MlError, MlResult},
    inference::{
        self, ActiveSession, EngineKind, GpuOptions, GpuPrecision, InferenceSession, ProviderUsage,
        SessionRunResult,
    },
    models::{Model, ModelPaths},
};

#[cfg(test)]
#[derive(Debug, PartialEq, Eq)]
struct ModelRuntimeSnapshot {
    path: String,
    session_loaded: bool,
    has_load_state: bool,
}

#[derive(Debug)]
struct ModelRuntime {
    model: Model,
    session: Mutex<Option<InferenceSession>>,
}

pub(crate) struct MlRuntimeView<'a> {
    runtime: &'a MlRuntime,
    model_paths: &'a ModelPaths,
    provider_usage: Mutex<ProviderUsage>,
}

impl ModelRuntime {
    fn new(model: Model) -> Self {
        Self {
            model,
            session: Mutex::new(None),
        }
    }

    fn lock_session(&self) -> MutexGuard<'_, Option<InferenceSession>> {
        match self.session.lock() {
            Ok(guard) => guard,
            Err(poisoned) => poisoned.into_inner(),
        }
    }

    #[cfg(test)]
    fn snapshot(&self) -> ModelRuntimeSnapshot {
        let session = self.lock_session();
        match session.as_ref() {
            Some(session) => ModelRuntimeSnapshot {
                path: session.model_path().to_string(),
                session_loaded: session.is_loaded(),
                has_load_state: session.has_load_state(),
            },
            None => ModelRuntimeSnapshot {
                path: String::new(),
                session_loaded: false,
                has_load_state: false,
            },
        }
    }

    fn configure_if_requested(&self, path: &str) {
        if path.trim().is_empty() {
            return;
        }
        let mut session = self.lock_session();
        self.configure_locked(&mut session, path);
    }

    fn sync_indexing_residency(&self, path: &str) {
        let mut session = self.lock_session();
        if path.trim().is_empty() {
            *session = None;
            return;
        }

        self.configure_locked(&mut session, path);
    }

    fn release_residency(&self) {
        let mut session = self.lock_session();
        if let Some(session) = session.as_mut() {
            session.unload();
        }
    }

    fn run<T>(
        &self,
        path: &str,
        operation: impl FnMut(&mut ActiveSession<'_>) -> SessionRunResult<T>,
    ) -> MlResult<(T, ProviderUsage)> {
        if path.trim().is_empty() {
            return Err(MlError::InvalidRequest(self.model.missing_path_error()));
        }

        let mut session = self.lock_session();
        self.configure_locked(&mut session, path).run(operation)
    }

    fn configure_locked<'a>(
        &self,
        session: &'a mut Option<InferenceSession>,
        path: &str,
    ) -> &'a mut InferenceSession {
        let new_session = || {
            let session = InferenceSession::new(
                path,
                self.model.namespace(),
                default_execution_mode(self.model),
            );
            match litert_gpu_options(self.model, path) {
                Some(options) => session.with_gpu_options(options),
                None => session,
            }
        };
        let session = session.get_or_insert_with(new_session);
        if session.model_path() != path {
            *session = new_session();
        }
        session
    }
}

#[derive(Debug)]
struct MlRuntime {
    models: [ModelRuntime; Model::COUNT],
}

static GLOBAL_RUNTIME: Lazy<MlRuntime> = Lazy::new(MlRuntime::new);

/// Longer than the idle timers of the apps, which release models sooner but
/// are lost when Android destroys the engine of a background job.
const IDLE_RELEASE_AFTER: Duration = Duration::from_secs(150);

static IDLE_RELEASE: IdleRelease = IdleRelease::new();

/// Runs a release once nothing has used the runtime for a while.
struct IdleRelease(Mutex<IdleState>);

struct IdleState {
    active: usize,
    last_used: Option<Instant>,
    watching: bool,
}

struct IdleReleaseGuard(&'static IdleRelease);

impl IdleRelease {
    const fn new() -> Self {
        Self(Mutex::new(IdleState {
            active: 0,
            last_used: None,
            watching: false,
        }))
    }

    fn lock(&self) -> MutexGuard<'_, IdleState> {
        self.0.lock().unwrap_or_else(PoisonError::into_inner)
    }

    fn enter(&'static self, after: Duration, release: fn()) -> IdleReleaseGuard {
        let mut state = self.lock();
        state.active += 1;
        if !state.watching {
            state.watching = thread::Builder::new()
                .name("ml-idle-release".to_string())
                .spawn(move || self.watch(after, release))
                .is_ok();
        }
        IdleReleaseGuard(self)
    }

    fn watch(&self, after: Duration, release: fn()) {
        let mut wait = after;
        loop {
            thread::sleep(wait);
            let mut state = self.lock();
            let idle = match state.last_used {
                Some(last_used) if state.active == 0 => last_used.elapsed(),
                _ => Duration::ZERO,
            };
            if idle >= after {
                // Still locked, so a new use waits instead of being released.
                release();
                state.watching = false;
                return;
            }
            wait = after - idle;
        }
    }
}

impl Drop for IdleReleaseGuard {
    fn drop(&mut self) {
        let mut state = self.0.lock();
        state.active -= 1;
        state.last_used = Some(Instant::now());
    }
}

fn release_all_models() {
    for model in Model::ALL {
        GLOBAL_RUNTIME.model(model).release_residency();
    }
}

impl MlRuntime {
    fn new() -> Self {
        Self {
            models: Model::ALL.map(ModelRuntime::new),
        }
    }

    fn model(&self, model: Model) -> &ModelRuntime {
        &self.models[model.index()]
    }

    fn configure_requested_models(&self, model_paths: &ModelPaths) {
        for model in Model::ALL {
            self.model(model)
                .configure_if_requested(model_paths.get(model));
        }
    }

    fn prepare_indexing_models(&self, model_paths: &ModelPaths) {
        for model in Model::INDEXING {
            self.model(model)
                .sync_indexing_residency(model_paths.get(model));
        }
    }

    fn preload_litert_models(&self, model_paths: &ModelPaths) {
        run_at_background_priority(BackgroundPool::Inference, || {
            rayon::scope(|scope| {
                for model in Model::INDEXING {
                    let path = model_paths.get(model);
                    if EngineKind::for_model_path(path) != EngineKind::LiteRt {
                        continue;
                    }
                    let runtime = self.model(model);
                    scope.spawn(move |_| {
                        let mut session = runtime.lock_session();
                        if let Err(error) = runtime.configure_locked(&mut session, path).load() {
                            log::warn!("could not preload {}: {error}", model.namespace());
                        }
                    });
                }
            });
        });
    }

    fn release_indexing_models(&self) {
        for model in Model::INDEXING {
            self.model(model).release_residency();
        }
    }

    fn release_clip_text(&self) {
        self.model(Model::ClipText).release_residency();
    }
}

impl<'a> MlRuntimeView<'a> {
    pub(crate) fn provider_usage(&self) -> ProviderUsage {
        *self.lock_provider_usage()
    }

    pub(crate) fn model_path(&self, model: Model) -> &str {
        self.model_paths.get(model)
    }

    fn lock_provider_usage(&self) -> MutexGuard<'_, ProviderUsage> {
        self.provider_usage
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
    }

    pub(crate) fn run<T>(
        &self,
        model: Model,
        operation: impl FnMut(&mut ActiveSession<'_>) -> SessionRunResult<T>,
    ) -> MlResult<T> {
        let (value, provider_usage) = self
            .runtime
            .model(model)
            .run(self.model_paths.get(model), operation)?;
        let mut usage = self.lock_provider_usage();
        *usage = usage.merge(provider_usage);
        Ok(value)
    }
}

fn litert_gpu_options(model: Model, path: &str) -> Option<GpuOptions> {
    if EngineKind::for_model_path(path) != EngineKind::LiteRt {
        return None;
    }
    let precision = match model {
        Model::FaceDetection => GpuPrecision::Fp32,
        _ => GpuPrecision::Fp16,
    };
    Some(GpuOptions {
        precision,
        ..GpuOptions::default()
    })
}

fn default_execution_mode(model: Model) -> inference::ExecutionMode {
    match model {
        Model::FaceDetection | Model::FaceEmbedding | Model::ClipImage => {
            inference::ExecutionMode::GpuPreferred
        }
        // Accelerators heavily partition the quantized CLIP text graph.
        Model::ClipText => inference::ExecutionMode::CpuOnly,
        // Pet models have device-specific FP16 failures.
        Model::PetFaceDetection
        | Model::PetFaceEmbeddingDog
        | Model::PetFaceEmbeddingCat
        | Model::PetBodyDetection
        | Model::PetBodyEmbeddingDog
        | Model::PetBodyEmbeddingCat => inference::ExecutionMode::CpuOnly,
    }
}

pub(crate) fn prepare_runtime(model_paths: &ModelPaths) {
    let _in_use = IDLE_RELEASE.enter(IDLE_RELEASE_AFTER, release_all_models);
    GLOBAL_RUNTIME.prepare_indexing_models(model_paths);
    GLOBAL_RUNTIME.preload_litert_models(model_paths);
}

pub(crate) fn with_runtime<R>(
    model_paths: &ModelPaths,
    func: impl FnOnce(&MlRuntimeView<'_>) -> MlResult<R>,
) -> MlResult<R> {
    let _in_use = IDLE_RELEASE.enter(IDLE_RELEASE_AFTER, release_all_models);
    GLOBAL_RUNTIME.configure_requested_models(model_paths);

    let runtime_view = MlRuntimeView {
        runtime: &GLOBAL_RUNTIME,
        model_paths,
        provider_usage: Mutex::new(ProviderUsage::default()),
    };
    func(&runtime_view)
}

pub(crate) fn release_runtime() {
    GLOBAL_RUNTIME.release_indexing_models();
}

pub(crate) fn release_clip_text() {
    GLOBAL_RUNTIME.release_clip_text();
}

#[cfg(test)]
mod tests {
    use std::sync::atomic::{AtomicUsize, Ordering};

    use super::*;

    #[test]
    fn idle_release_waits_for_active_use_and_runs_once() {
        static IDLE: IdleRelease = IdleRelease::new();
        static RELEASES: AtomicUsize = AtomicUsize::new(0);
        let after = Duration::from_millis(100);
        let enter = || {
            IDLE.enter(after, || {
                RELEASES.fetch_add(1, Ordering::SeqCst);
            })
        };

        let in_use = enter();
        thread::sleep(after * 3);
        assert_eq!(RELEASES.load(Ordering::SeqCst), 0);

        drop(in_use);
        thread::sleep(after * 5);
        assert_eq!(RELEASES.load(Ordering::SeqCst), 1);

        drop(enter());
        thread::sleep(after * 5);
        assert_eq!(RELEASES.load(Ordering::SeqCst), 2);
    }

    #[test]
    fn configure_requested_models_preserves_unrequested_models() {
        let runtime = MlRuntime::new();

        runtime.configure_requested_models(&ModelPaths {
            clip_text: "clip_text.onnx".to_string(),
            ..ModelPaths::default()
        });

        runtime.configure_requested_models(&ModelPaths {
            face_detection: "face.onnx".to_string(),
            ..ModelPaths::default()
        });

        assert_eq!(
            runtime.model(Model::ClipText).snapshot().path,
            "clip_text.onnx"
        );
        assert_eq!(
            runtime.model(Model::FaceDetection).snapshot().path,
            "face.onnx"
        );
    }

    #[test]
    fn runtime_accepts_single_use_operation() {
        let value = String::from("once");

        let result = with_runtime(&ModelPaths::default(), move |_| Ok(value));

        assert_eq!(result.unwrap(), "once");
    }

    #[test]
    fn release_indexing_models_preserves_clip_text_configuration() {
        let runtime = MlRuntime::new();
        let model_paths = ModelPaths {
            face_detection: "face.onnx".to_string(),
            clip_text: "clip_text.onnx".to_string(),
            ..ModelPaths::default()
        };

        runtime.configure_requested_models(&model_paths);
        runtime.release_indexing_models();

        assert_eq!(
            runtime.model(Model::ClipText).snapshot(),
            ModelRuntimeSnapshot {
                path: "clip_text.onnx".to_string(),
                session_loaded: false,
                has_load_state: false,
            }
        );
        assert_eq!(
            runtime.model(Model::FaceDetection).snapshot(),
            ModelRuntimeSnapshot {
                path: "face.onnx".to_string(),
                session_loaded: false,
                has_load_state: false,
            }
        );
    }

    #[test]
    fn release_clip_text_unloads_only_clip_text() {
        let runtime = MlRuntime::new();
        runtime.configure_requested_models(&ModelPaths {
            face_detection: "face.onnx".to_string(),
            clip_text: "clip_text.onnx".to_string(),
            ..ModelPaths::default()
        });
        for model in [Model::ClipText, Model::FaceDetection] {
            runtime
                .model(model)
                .lock_session()
                .as_mut()
                .unwrap()
                .initialize_load_state();
        }

        runtime.release_clip_text();

        assert_eq!(
            runtime.model(Model::ClipText).snapshot(),
            unloaded_snapshot("clip_text.onnx")
        );
        assert!(
            runtime
                .model(Model::FaceDetection)
                .snapshot()
                .has_load_state
        );
    }

    #[test]
    fn prepare_indexing_models_configures_without_loading_sessions() {
        let runtime = MlRuntime::new();

        runtime.prepare_indexing_models(&ModelPaths {
            face_detection: "face.onnx".to_string(),
            face_embedding: "embed.onnx".to_string(),
            clip_image: "clip.onnx".to_string(),
            ..ModelPaths::default()
        });

        assert_eq!(
            runtime.model(Model::FaceDetection).snapshot(),
            unloaded_snapshot("face.onnx")
        );
        assert_eq!(
            runtime.model(Model::FaceEmbedding).snapshot(),
            unloaded_snapshot("embed.onnx")
        );
        assert_eq!(
            runtime.model(Model::ClipImage).snapshot(),
            unloaded_snapshot("clip.onnx")
        );
    }

    #[test]
    fn disabling_an_indexing_model_clears_its_runtime() {
        let runtime = MlRuntime::new();
        runtime.prepare_indexing_models(&ModelPaths {
            clip_image: "clip.onnx".to_string(),
            ..ModelPaths::default()
        });

        runtime.prepare_indexing_models(&ModelPaths::default());

        assert_eq!(
            runtime.model(Model::ClipImage).snapshot(),
            unloaded_snapshot("")
        );
    }

    #[test]
    fn changing_model_path_discards_stale_session_state() {
        let runtime = MlRuntime::new();
        let model_runtime = runtime.model(Model::ClipText);
        let first_path = "first.onnx";
        let second_path = "second.onnx";
        model_runtime.configure_if_requested(first_path);
        model_runtime
            .lock_session()
            .as_mut()
            .unwrap()
            .initialize_load_state();

        assert!(model_runtime.snapshot().has_load_state);

        model_runtime.configure_if_requested(first_path);

        assert!(model_runtime.snapshot().has_load_state);

        model_runtime.configure_if_requested(second_path);

        assert_eq!(model_runtime.snapshot(), unloaded_snapshot(second_path));
    }

    fn unloaded_snapshot(path: &str) -> ModelRuntimeSnapshot {
        ModelRuntimeSnapshot {
            path: path.to_string(),
            session_loaded: false,
            has_load_state: false,
        }
    }
}
