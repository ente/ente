use std::{marker::PhantomData, path::Path};

use crate::error::{MlError, MlResult};

mod backend;
mod canary;
mod golden_test;
mod litert;
mod onnx;
mod tensor;

pub use golden_test::tooling as golden_tooling;
pub(crate) use litert::{set_gpu_program_cache_dir, set_library_path as set_litert_library_path};
pub(crate) use onnx::{set_kleidiai_enabled, set_webgpu_enabled};

use backend::ProviderPlan;
pub(crate) use backend::{
    AccelerationValidation, BackendSession, ExecutionMode, GpuOptions, GpuPrecision,
    InferenceBackend, PreflightCheck, ProviderUsage, SessionBuildRequest, SessionRunError,
    SessionRunResult,
};
use canary::CrashCanaryConfig;
pub(crate) use tensor::{
    BorrowedFloatTensor, FloatTensorData, NamedInput, NamedInputData, PreparedF32Input,
};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum EngineKind {
    Onnx,
    LiteRt,
    #[cfg(test)]
    Fake,
}

impl EngineKind {
    pub(crate) fn from_model_path(model_path: &str) -> Option<Self> {
        let extension = Path::new(model_path).extension()?.to_str()?;
        if extension.eq_ignore_ascii_case("tflite") {
            Some(Self::LiteRt)
        } else if extension.eq_ignore_ascii_case("onnx") {
            Some(Self::Onnx)
        } else {
            None
        }
    }

    pub(crate) fn for_model_path(model_path: &str) -> Self {
        Self::from_model_path(model_path).unwrap_or(Self::Onnx)
    }
}

#[cfg(test)]
pub(crate) fn is_supported_model_file(file_name: &str) -> bool {
    EngineKind::from_model_path(file_name).is_some()
}

#[derive(Debug)]
pub(crate) enum ActiveSession<'a> {
    Onnx(&'a mut onnx::OrtSession),
    LiteRt(&'a mut litert::LiteRtSession),
    #[cfg(test)]
    Fake(&'a mut tests::FakeSession),
}

#[derive(Debug)]
pub(crate) enum EngineSession {
    Onnx(onnx::OrtSession),
    LiteRt(litert::LiteRtSession),
    #[cfg(test)]
    Fake(tests::FakeSession),
}

macro_rules! impl_backend_session_enum {
    ($($ty:tt)*) => {
        impl $($ty)* {
            fn run_f32(
                &mut self,
                input: &PreparedF32Input,
                input_shape: &[i64],
            ) -> SessionRunResult<(Vec<i64>, Vec<f32>)> {
                match self {
                    Self::Onnx(session) => session.run_f32(input, input_shape),
                    Self::LiteRt(session) => session.run_f32(input, input_shape),
                    #[cfg(test)]
                    Self::Fake(session) => session.run_f32(input, input_shape),
                }
            }

            fn with_prepared_float_output<T>(
                &mut self,
                input: &PreparedF32Input,
                input_shape: &[i64],
                consume: impl FnOnce(&[i64], BorrowedFloatTensor<'_>) -> MlResult<T>,
            ) -> SessionRunResult<T> {
                match self {
                    Self::Onnx(session) => {
                        session.with_prepared_float_output(input, input_shape, consume)
                    }
                    Self::LiteRt(session) => {
                        session.with_prepared_float_output(input, input_shape, consume)
                    }
                    #[cfg(test)]
                    Self::Fake(session) => {
                        session.with_prepared_float_output(input, input_shape, consume)
                    }
                }
            }

            fn run_i32_f32(
                &mut self,
                input: &[i32],
                input_shape: &[i64],
            ) -> SessionRunResult<(Vec<i64>, Vec<f32>)> {
                match self {
                    Self::Onnx(session) => session.run_i32_f32(input, input_shape),
                    Self::LiteRt(session) => session.run_i32_f32(input, input_shape),
                    #[cfg(test)]
                    Self::Fake(session) => session.run_i32_f32(input, input_shape),
                }
            }

            fn run_named_f32(
                &mut self,
                inputs: &[NamedInput<'_>],
            ) -> SessionRunResult<(Vec<i64>, Vec<f32>)> {
                match self {
                    Self::Onnx(session) => session.run_named_f32(inputs),
                    Self::LiteRt(session) => session.run_named_f32(inputs),
                    #[cfg(test)]
                    Self::Fake(session) => session.run_named_f32(inputs),
                }
            }

            fn run_golden(
                &mut self,
                input_shape: &[i64],
                input: &golden_test::PreparedGoldenInput,
            ) -> SessionRunResult<Vec<f32>> {
                match self {
                    Self::Onnx(session) => session.run_golden(input_shape, input),
                    Self::LiteRt(session) => session.run_golden(input_shape, input),
                    #[cfg(test)]
                    Self::Fake(session) => session.run_golden(input_shape, input),
                }
            }

            fn static_input_shape(&self, file_name: &str) -> Result<Vec<i64>, String> {
                match self {
                    Self::Onnx(session) => session.static_input_shape(file_name),
                    Self::LiteRt(session) => session.static_input_shape(file_name),
                    #[cfg(test)]
                    Self::Fake(session) => session.static_input_shape(file_name),
                }
            }
        }
    };
}

impl_backend_session_enum!(BackendSession for ActiveSession<'_>);
impl_backend_session_enum!(BackendSession for EngineSession);

#[derive(Debug)]
pub(crate) struct InferenceSession(SessionInner);

#[derive(Debug)]
enum SessionInner {
    Onnx(SessionRunner<onnx::OrtBackend>),
    LiteRt(SessionRunner<litert::LiteRtBackend>),
    #[cfg(test)]
    Fake(SessionRunner<tests::FakeBackend>),
}

impl InferenceSession {
    pub(crate) fn new(model_path: &str, model_namespace: &str, mode: ExecutionMode) -> Self {
        Self::for_engine(
            EngineKind::for_model_path(model_path),
            model_path,
            model_namespace,
            mode,
        )
    }

    pub(crate) fn for_engine(
        engine: EngineKind,
        model_path: &str,
        model_namespace: &str,
        mode: ExecutionMode,
    ) -> Self {
        let inner = match engine {
            EngineKind::Onnx => {
                SessionInner::Onnx(SessionRunner::new(model_path, model_namespace, mode))
            }
            EngineKind::LiteRt => {
                SessionInner::LiteRt(SessionRunner::new(model_path, model_namespace, mode))
            }
            #[cfg(test)]
            EngineKind::Fake => {
                SessionInner::Fake(SessionRunner::new(model_path, model_namespace, mode))
            }
        };
        Self(inner)
    }

    pub(crate) fn with_unvalidated_acceleration(self) -> Self {
        Self(match self.0 {
            SessionInner::Onnx(runner) => {
                SessionInner::Onnx(runner.with_unvalidated_acceleration())
            }
            SessionInner::LiteRt(runner) => {
                SessionInner::LiteRt(runner.with_unvalidated_acceleration())
            }
            #[cfg(test)]
            SessionInner::Fake(runner) => {
                SessionInner::Fake(runner.with_unvalidated_acceleration())
            }
        })
    }

    pub(crate) fn with_gpu_options(self, options: GpuOptions) -> Self {
        Self(match self.0 {
            SessionInner::Onnx(runner) => SessionInner::Onnx(runner.with_gpu_options(options)),
            SessionInner::LiteRt(runner) => SessionInner::LiteRt(runner.with_gpu_options(options)),
            #[cfg(test)]
            SessionInner::Fake(runner) => SessionInner::Fake(runner.with_gpu_options(options)),
        })
    }

    pub(crate) fn model_path(&self) -> &str {
        match &self.0 {
            SessionInner::Onnx(runner) => runner.model_path(),
            SessionInner::LiteRt(runner) => runner.model_path(),
            #[cfg(test)]
            SessionInner::Fake(runner) => runner.model_path(),
        }
    }

    pub(crate) fn unload(&mut self) {
        match &mut self.0 {
            SessionInner::Onnx(runner) => runner.unload(),
            SessionInner::LiteRt(runner) => runner.unload(),
            #[cfg(test)]
            SessionInner::Fake(runner) => runner.unload(),
        }
    }

    pub(crate) fn load(&mut self) -> MlResult<()> {
        match &mut self.0 {
            SessionInner::Onnx(runner) => runner.load(),
            SessionInner::LiteRt(runner) => runner.load(),
            #[cfg(test)]
            SessionInner::Fake(runner) => runner.load(),
        }
    }

    pub(crate) fn run<T>(
        &mut self,
        mut operation: impl FnMut(&mut ActiveSession<'_>) -> SessionRunResult<T>,
    ) -> MlResult<(T, ProviderUsage)> {
        match &mut self.0 {
            SessionInner::Onnx(runner) => {
                runner.run(|session| operation(&mut ActiveSession::Onnx(session)))
            }
            SessionInner::LiteRt(runner) => {
                runner.run(|session| operation(&mut ActiveSession::LiteRt(session)))
            }
            #[cfg(test)]
            SessionInner::Fake(runner) => {
                runner.run(|session| operation(&mut ActiveSession::Fake(session)))
            }
        }
    }

    #[cfg(test)]
    pub(crate) fn engine(&self) -> EngineKind {
        match &self.0 {
            SessionInner::Onnx(_) => EngineKind::Onnx,
            SessionInner::LiteRt(_) => EngineKind::LiteRt,
            SessionInner::Fake(_) => EngineKind::Fake,
        }
    }

    #[cfg(test)]
    pub(crate) fn is_loaded(&self) -> bool {
        match &self.0 {
            SessionInner::Onnx(runner) => runner.is_loaded(),
            SessionInner::LiteRt(runner) => runner.is_loaded(),
            SessionInner::Fake(runner) => runner.is_loaded(),
        }
    }

    #[cfg(test)]
    pub(crate) fn has_load_state(&self) -> bool {
        match &self.0 {
            SessionInner::Onnx(runner) => runner.has_load_state(),
            SessionInner::LiteRt(runner) => runner.has_load_state(),
            SessionInner::Fake(runner) => runner.has_load_state(),
        }
    }

    #[cfg(test)]
    pub(crate) fn initialize_load_state(&mut self) {
        match &mut self.0 {
            SessionInner::Onnx(runner) => runner.initialize_load_state(),
            SessionInner::LiteRt(runner) => runner.initialize_load_state(),
            SessionInner::Fake(runner) => runner.initialize_load_state(),
        }
    }
}

#[derive(Debug)]
struct SessionRunner<B: InferenceBackend> {
    model_path: String,
    model_namespace: String,
    mode: ExecutionMode,
    validation: AccelerationValidation,
    gpu_options: Option<GpuOptions>,
    provider_plan: Option<ProviderPlan<B::Provider>>,
    session: Option<(B::Session, B::Provider)>,
    first_run_canary: Option<canary::ArmedCanary>,
    deferred_first_run_canary: Option<CrashCanaryConfig>,
    _backend: PhantomData<fn() -> B>,
}

impl<B: InferenceBackend> SessionRunner<B> {
    fn new(model_path: &str, model_namespace: &str, mode: ExecutionMode) -> Self {
        Self {
            model_path: model_path.to_string(),
            model_namespace: model_namespace.to_string(),
            mode,
            validation: AccelerationValidation::GoldenRequired,
            gpu_options: None,
            provider_plan: None,
            session: None,
            first_run_canary: None,
            deferred_first_run_canary: None,
            _backend: PhantomData,
        }
    }

    // Only for models whose output is not indexed and so cannot
    // silently poison stored data.
    fn with_unvalidated_acceleration(mut self) -> Self {
        self.validation = AccelerationValidation::Unvalidated;
        self
    }

    fn with_gpu_options(mut self, options: GpuOptions) -> Self {
        self.gpu_options = Some(options);
        self
    }

    fn model_path(&self) -> &str {
        &self.model_path
    }

    fn unload(&mut self) {
        self.provider_plan = None;
        self.session = None;
        self.deferred_first_run_canary = None;
        self.leave_first_run_canary_armed();
    }

    fn load(&mut self) -> MlResult<()> {
        self.ensure_loaded()?;
        self.defer_first_run_canary();
        Ok(())
    }

    #[cfg(test)]
    fn is_loaded(&self) -> bool {
        self.session.is_some()
    }

    #[cfg(test)]
    fn has_load_state(&self) -> bool {
        self.provider_plan.is_some() || self.session.is_some() || self.first_run_canary.is_some()
    }

    #[cfg(test)]
    fn initialize_load_state(&mut self) {
        self.provider_plan = Some(ProviderPlan::new::<B>(
            self.mode,
            &self.model_path,
            self.validation,
        ));
    }

    fn run<T>(
        &mut self,
        mut operation: impl FnMut(&mut B::Session) -> SessionRunResult<T>,
    ) -> MlResult<(T, ProviderUsage)> {
        loop {
            if let Err(error) = self.arm_deferred_first_run_canary() {
                if self.retry_after_provider_failure(&error) {
                    continue;
                }
                return Err(error.into_ml_error());
            }
            let (session, execution_provider) = self.ensure_loaded()?;
            match operation(session) {
                Ok(value) => {
                    self.disarm_first_run_canary();
                    return Ok((value, B::provider_usage(execution_provider)));
                }
                Err(error) => {
                    if error.is_retryable() {
                        self.leave_first_run_canary_armed();
                    } else {
                        self.disarm_first_run_canary();
                    }
                    if self.retry_after_provider_failure(&error) {
                        continue;
                    }
                    return Err(error.into_ml_error());
                }
            }
        }
    }

    fn ensure_loaded(&mut self) -> MlResult<(&mut B::Session, B::Provider)> {
        let slot = match &mut self.session {
            Some((session, provider)) => return Ok((session, *provider)),
            slot => slot,
        };

        let model_path = self.model_path.as_str();
        let model_namespace = self.model_namespace.as_str();
        let provider_plan = self
            .provider_plan
            .get_or_insert_with(|| ProviderPlan::new::<B>(self.mode, model_path, self.validation));
        let model_name = model_file_label(model_path);
        log::info!("loading {model_name} with {:?} execution", self.mode);
        let started_at = std::time::Instant::now();
        let (loaded, execution_provider) = build_next_session::<B>(
            model_path,
            provider_plan,
            model_namespace,
            self.validation,
            self.gpu_options.as_ref(),
        )?;
        log::info!(
            "loaded {model_name} with {execution_provider:?} in {:?}",
            started_at.elapsed()
        );
        self.first_run_canary = loaded.first_run_canary;
        let (session, provider) = slot.insert((loaded.session, execution_provider));
        Ok((session, *provider))
    }

    fn defer_first_run_canary(&mut self) {
        if let Some(canary) = self.first_run_canary.take() {
            self.deferred_first_run_canary = Some(canary.defer());
        }
    }

    fn arm_deferred_first_run_canary(&mut self) -> SessionRunResult<()> {
        if let Some(config) = self.deferred_first_run_canary {
            self.first_run_canary = Some(
                canary::arm_canary(&self.model_path, &self.model_namespace, config).map_err(
                    |error| {
                        SessionRunError::retryable(B::backend_error(format!(
                            "failed to arm {} crash canary: {error}",
                            config.label
                        )))
                    },
                )?,
            );
            self.deferred_first_run_canary = None;
        }
        Ok(())
    }

    fn disarm_first_run_canary(&mut self) {
        if let Some(canary) = self.first_run_canary.take() {
            canary.disarm();
        }
    }

    fn leave_first_run_canary_armed(&mut self) {
        self.first_run_canary = None;
    }

    fn retry_after_provider_failure(&mut self, error: &SessionRunError) -> bool {
        if !error.is_retryable()
            || !self
                .provider_plan
                .as_ref()
                .is_some_and(ProviderPlan::has_fallback)
        {
            return false;
        }

        self.session = None;
        self.deferred_first_run_canary = None;
        log::warn!(
            "execution provider failed, retrying model with the next provider fallback: {error}"
        );
        true
    }
}

struct LoadedSession<S> {
    session: S,
    first_run_canary: Option<canary::ArmedCanary>,
}

fn build_next_session<B: InferenceBackend>(
    model_path: &str,
    plan: &mut ProviderPlan<B::Provider>,
    model_namespace: &str,
    validation: AccelerationValidation,
    gpu_options: Option<&GpuOptions>,
) -> MlResult<(LoadedSession<B::Session>, B::Provider)> {
    let stop_on_error = |error: &MlError| matches!(error, MlError::CorruptModel(_));
    let result = backend::run_provider_plan(plan, stop_on_error, |execution_provider| {
        // Keep the canary armed across preflight and golden self-testing so
        // native crashes or soft validation failures count toward quarantine.
        let canary = if let Some(config) = B::crash_canary(execution_provider) {
            // Fail closed: without a durable failure record, a crash during the
            // attempt would go unnoticed and the crash loop protection would be lost.
            match canary::arm_canary(model_path, model_namespace, config) {
                Ok(canary) => Some(canary),
                Err(error) => {
                    let error = B::backend_error(format!(
                        "failed to arm {} crash canary: {error}",
                        config.label
                    ));
                    record_provider_attempt_failure::<B>(
                        execution_provider,
                        model_path,
                        "crash-canary setup",
                        &error,
                    );
                    return Err(error);
                }
            }
        } else {
            None
        };

        match B::preflight_check(execution_provider) {
            PreflightCheck::Allowed => {}
            #[cfg(any(target_os = "android", test))]
            PreflightCheck::Denied(reason) => {
                if let Some(canary) = canary {
                    canary.disarm();
                }
                return Err(B::backend_error(reason.to_string()));
            }
            #[cfg(any(target_os = "android", test))]
            PreflightCheck::Failed(reason) => {
                let error = B::backend_error(reason);
                record_provider_attempt_failure::<B>(
                    execution_provider,
                    model_path,
                    "adapter probe",
                    &error,
                );
                return Err(error);
            }
        }

        let cache = B::prepare_cache(execution_provider, model_path, model_namespace);
        let request = SessionBuildRequest {
            provider: execution_provider,
            model_path,
            gpu_options,
        };
        let mut session = match B::build_session(&request, cache.as_ref()) {
            Ok(session) => session,
            Err(error) => {
                if let Some(cache) = cache {
                    B::invalidate_cache(cache, model_path);
                }
                if stop_on_error(&error) {
                    if let Some(canary) = canary {
                        canary.defer();
                    }
                    return Err(error);
                }
                record_provider_attempt_failure::<B>(
                    execution_provider,
                    model_path,
                    "session construction",
                    &error,
                );
                return Err(error);
            }
        };

        let ran_golden = if B::requires_golden_self_test(execution_provider)
            && validation == AccelerationValidation::GoldenRequired
        {
            let provider_label = B::provider_label(execution_provider).unwrap_or("Accelerated");
            if let Err(error) = run_session_self_test::<B>(model_path, &mut session, provider_label)
            {
                // Self-test failure counts as a construction failure; drop the
                // rejected session before invalidating any persistent cache.
                drop(session);
                if let Some(cache) = cache {
                    B::invalidate_cache(cache, model_path);
                }
                return Err(error);
            }
            true
        } else {
            false
        };

        if let Some(cache) = cache {
            B::finalize_cache(cache, model_path);
        }

        let first_run_canary = match canary {
            Some(canary) if ran_golden => {
                canary.disarm();
                None
            }
            other => other,
        };

        Ok(LoadedSession {
            session,
            first_run_canary,
        })
    });

    let errors = match result {
        Ok(session) => return Ok(session),
        Err(errors) => errors,
    };

    if errors.last().is_some_and(stop_on_error) {
        return Err(MlError::CorruptModel(model_path.to_string()));
    }

    Err(B::backend_error(format!(
        "failed to create {} session for model '{model_path}' across EP fallbacks: {}",
        B::SESSION_KIND,
        errors
            .iter()
            .map(ToString::to_string)
            .collect::<Vec<_>>()
            .join(" | ")
    )))
}

pub(crate) fn build_cpu_session(model_path: &str) -> MlResult<EngineSession> {
    build_cpu_session_for_engine(EngineKind::for_model_path(model_path), model_path)
}

fn build_cpu_session_for_engine(engine: EngineKind, model_path: &str) -> MlResult<EngineSession> {
    match engine {
        EngineKind::Onnx => {
            build_backend_cpu_session::<onnx::OrtBackend>(model_path).map(EngineSession::Onnx)
        }
        EngineKind::LiteRt => build_backend_cpu_session::<litert::LiteRtBackend>(model_path)
            .map(EngineSession::LiteRt),
        #[cfg(test)]
        EngineKind::Fake => {
            build_backend_cpu_session::<tests::FakeBackend>(model_path).map(EngineSession::Fake)
        }
    }
}

fn build_backend_cpu_session<B: InferenceBackend>(model_path: &str) -> MlResult<B::Session> {
    let mut plan = ProviderPlan::new::<B>(
        ExecutionMode::CpuOnly,
        model_path,
        AccelerationValidation::GoldenRequired,
    );
    build_next_session::<B>(
        model_path,
        &mut plan,
        "golden-tooling",
        AccelerationValidation::GoldenRequired,
        None,
    )
    .map(|(loaded, _)| loaded.session)
}

// Missing goldens fail closed, usually indicating they were not regenerated
// after an update.
pub(super) fn accelerated_provider_allowed(
    model_path: &str,
    provider_label: &str,
    validation: AccelerationValidation,
) -> bool {
    if validation == AccelerationValidation::Unvalidated
        || golden_test::lookup(model_path).is_some()
    {
        return true;
    }
    log::error!(
        "no golden self-test entry for '{}'; {provider_label} disabled for this model",
        model_file_label(model_path)
    );
    false
}

fn record_provider_attempt_failure<B: InferenceBackend>(
    provider: B::Provider,
    model_path: &str,
    stage: &str,
    error: &MlError,
) {
    if let Some(message) = provider_attempt_failure_message::<B>(provider, model_path, stage, error)
    {
        log::warn!("{message}");
    }
}

fn provider_attempt_failure_message<B: InferenceBackend>(
    provider: B::Provider,
    model_path: &str,
    stage: &str,
    error: &MlError,
) -> Option<String> {
    let provider_label = B::provider_label(provider)?;
    Some(format!(
        "{provider_label} {stage} failed for '{}': {error}; falling back to the next execution provider",
        model_file_label(model_path)
    ))
}

fn run_session_self_test<B: InferenceBackend>(
    model_path: &str,
    session: &mut B::Session,
    provider_label: &str,
) -> MlResult<()> {
    let model_file = model_file_label(model_path);
    let Some(entry) = golden_test::lookup(model_path) else {
        return Err(B::backend_error(format!(
            "golden self-test entry missing for '{model_file}'"
        )));
    };
    let golden_input = golden_test::prepare_input(entry).map_err(|reason| {
        B::backend_error(format!(
            "golden self-test input invalid for '{model_file}': {reason}"
        ))
    })?;
    let zero_input = golden_input.zeroed();

    // Warm up pipeline creation and the first dispatch with an input that is
    // deliberately different from the golden. If a later dispatch reuses
    // this result, the golden comparison below rejects the session.
    let zero_output = match session.run_golden(entry.input_shape, &zero_input) {
        Ok(output) => output,
        Err(error) => {
            log::warn!(
                "{provider_label} zero-input warm-up inference failed for '{model_file}': \
                 {error}; falling back to the next execution provider"
            );
            return Err(error.into());
        }
    };
    if let Err(reason) = golden_test::validate_output(entry, &zero_output) {
        log::error!(
            "{provider_label} zero-input warm-up failed for '{model_file}': {reason}; \
             falling back to the next execution provider"
        );
        return Err(B::backend_error(format!(
            "zero-input warm-up failed for '{model_file}': {reason}"
        )));
    }
    log::info!("{provider_label} zero-input warm-up for '{model_file}' passed");

    let golden_output = match session.run_golden(entry.input_shape, &golden_input) {
        Ok(output) => output,
        Err(error) => {
            // Surface inference failures too: without this, a provider that
            // cannot execute the golden input would fall back invisibly (the
            // session-build error is swallowed once the next attempt succeeds).
            log::warn!(
                "{provider_label} golden self-test inference failed for '{model_file}': \
                 {error}; falling back to the next execution provider"
            );
            return Err(error.into());
        }
    };
    match golden_test::compare_output(entry, &golden_output) {
        Ok(distance) => {
            log::info!(
                "{provider_label} golden self-test for '{model_file}' passed \
                 ({} {distance:.2e})",
                entry.metric.label()
            );
            Ok(())
        }
        Err(reason) => {
            log::error!(
                "{provider_label} golden self-test failed for '{model_file}': {reason}; \
                 falling back to the next execution provider"
            );
            Err(B::backend_error(format!(
                "golden self-test failed for '{model_file}': {reason}"
            )))
        }
    }
}

pub(crate) fn model_file_label(model_path: &str) -> &str {
    Path::new(model_path)
        .file_name()
        .and_then(|name| name.to_str())
        .unwrap_or(model_path)
}

#[cfg(test)]
mod tests {
    use std::cell::RefCell;

    use crate::error::{MlError, MlResult};

    use super::{
        AccelerationValidation, BackendSession, BorrowedFloatTensor, CrashCanaryConfig, EngineKind,
        EngineSession, ExecutionMode, InferenceBackend, InferenceSession, NamedInput,
        PreflightCheck, PreparedF32Input, ProviderPlan, ProviderUsage, SessionBuildRequest,
        SessionRunError, SessionRunResult, SessionRunner, build_cpu_session_for_engine, canary,
        golden_test,
        onnx::{ExecutionProvider, OrtBackend},
        provider_attempt_failure_message,
    };

    const FAKE_CANARY: CrashCanaryConfig = CrashCanaryConfig {
        file_prefix: ".ente-fake-canary-v1.",
        label: "FakeGpu",
        check_legacy_subdirs: false,
    };

    #[test]
    fn unvalidated_acceleration_does_not_enable_ocr_gpu_options() {
        let indexing: SessionRunner<OrtBackend> =
            SessionRunner::new("model.onnx", "indexing", ExecutionMode::PlatformDefault);
        assert!(indexing.gpu_options.is_none());
        assert_eq!(
            indexing.validation,
            super::AccelerationValidation::GoldenRequired
        );

        let scanner = indexing.with_unvalidated_acceleration();
        assert!(scanner.gpu_options.is_none());
        assert_eq!(
            scanner.validation,
            super::AccelerationValidation::Unvalidated
        );
        assert_eq!(scanner.mode, ExecutionMode::PlatformDefault);
    }

    fn model_in(temp: &tempfile::TempDir) -> std::path::PathBuf {
        temp.path().join("scanner").join("model.onnx")
    }

    fn webgpu_canary_config() -> CrashCanaryConfig {
        OrtBackend::crash_canary(ExecutionProvider::WebGpu).expect("WebGPU uses a crash canary")
    }

    fn first_run_canary(temp: &tempfile::TempDir) -> canary::ArmedCanary {
        canary::arm_canary(
            &model_in(temp).to_string_lossy(),
            "scanner",
            webgpu_canary_config(),
        )
        .unwrap()
    }

    fn has_canary(temp: &tempfile::TempDir) -> bool {
        std::fs::read_dir(temp.path()).unwrap().next().is_some()
    }

    #[test]
    fn successful_first_run_disarms_the_canary() {
        let temp = tempfile::tempdir().unwrap();
        let mut session: SessionRunner<OrtBackend> =
            SessionRunner::new("model.onnx", "scanner", ExecutionMode::CpuOnly);
        session.first_run_canary = Some(first_run_canary(&temp));

        session.disarm_first_run_canary();

        assert!(!has_canary(&temp));
    }

    #[test]
    fn retryable_first_run_failure_leaves_the_canary_armed() {
        let temp = tempfile::tempdir().unwrap();
        let mut session: SessionRunner<OrtBackend> =
            SessionRunner::new("model.onnx", "scanner", ExecutionMode::CpuOnly);
        session.first_run_canary = Some(first_run_canary(&temp));

        session.leave_first_run_canary_armed();

        assert!(has_canary(&temp));
    }

    #[test]
    fn unused_preloaded_session_does_not_leave_a_crash_canary() {
        let temp = tempfile::tempdir().unwrap();
        let model = model_in(&temp);
        let mut session: SessionRunner<OrtBackend> = SessionRunner::new(
            model.to_str().unwrap(),
            "scanner",
            ExecutionMode::GpuPreferred,
        );
        session.first_run_canary = Some(first_run_canary(&temp));

        session.defer_first_run_canary();
        session.defer_first_run_canary();

        assert_eq!(
            session.deferred_first_run_canary,
            Some(webgpu_canary_config())
        );
        assert!(!has_canary(&temp));
        drop(session);
        assert!(!has_canary(&temp));
    }

    #[test]
    fn preloaded_session_rearms_canary_only_for_first_inference() {
        let temp = tempfile::tempdir().unwrap();
        let model = model_in(&temp);
        let mut session: SessionRunner<OrtBackend> = SessionRunner::new(
            model.to_str().unwrap(),
            "scanner",
            ExecutionMode::GpuPreferred,
        );
        session.first_run_canary = Some(first_run_canary(&temp));
        session.defer_first_run_canary();

        session.arm_deferred_first_run_canary().unwrap();

        assert!(has_canary(&temp));
        assert!(session.deferred_first_run_canary.is_none());
        session.disarm_first_run_canary();
        session.arm_deferred_first_run_canary().unwrap();
        assert!(!has_canary(&temp));
    }

    #[test]
    fn preload_preserves_prior_failures_until_successful_inference() {
        for previous_failures in 1..=2 {
            let temp = tempfile::tempdir().unwrap();
            let model = model_in(&temp);
            let mut session: SessionRunner<OrtBackend> = SessionRunner::new(
                model.to_str().unwrap(),
                "scanner",
                ExecutionMode::GpuPreferred,
            );
            for _ in 0..previous_failures {
                drop(first_run_canary(&temp));
            }
            session.first_run_canary = Some(first_run_canary(&temp));

            session.defer_first_run_canary();
            session.defer_first_run_canary();

            let canary = std::fs::read_dir(temp.path())
                .unwrap()
                .next()
                .unwrap()
                .unwrap()
                .path();
            assert_eq!(
                std::fs::read_to_string(&canary).unwrap().trim(),
                previous_failures.to_string()
            );
            session.arm_deferred_first_run_canary().unwrap();
            assert_eq!(
                std::fs::read_to_string(&canary).unwrap().trim(),
                (previous_failures + 1).to_string()
            );
            session.disarm_first_run_canary();
            assert!(!has_canary(&temp));
        }
    }

    #[test]
    fn failed_canary_rearm_remains_required_on_retry() {
        let temp = tempfile::tempdir().unwrap();
        let parent = temp.path().join("not-a-directory");
        std::fs::write(&parent, []).unwrap();
        let model = parent.join("scanner").join("model.onnx");
        let mut session: SessionRunner<OrtBackend> = SessionRunner::new(
            model.to_str().unwrap(),
            "scanner",
            ExecutionMode::GpuPreferred,
        );
        session.deferred_first_run_canary = Some(webgpu_canary_config());

        for _ in 0..2 {
            let error = session.arm_deferred_first_run_canary().unwrap_err();
            assert!(error.is_retryable());
            assert!(
                error
                    .to_string()
                    .contains("failed to arm WebGPU crash canary")
            );
            assert!(session.deferred_first_run_canary.is_some());
        }
    }

    #[test]
    fn unloading_preloaded_session_clears_deferred_canary() {
        let temp = tempfile::tempdir().unwrap();
        let model = model_in(&temp);
        let mut session: SessionRunner<OrtBackend> = SessionRunner::new(
            model.to_str().unwrap(),
            "ocr-detection-fixed-v1",
            ExecutionMode::GpuPreferred,
        );
        session.initialize_load_state();
        session.first_run_canary = Some(first_run_canary(&temp));
        session.defer_first_run_canary();

        session.unload();
        session.arm_deferred_first_run_canary().unwrap();

        assert!(!session.has_load_state());
        assert!(session.deferred_first_run_canary.is_none());
        assert!(!has_canary(&temp));
    }

    #[test]
    fn unload_preserves_model_identity_and_armed_canary() {
        let temp = tempfile::tempdir().unwrap();
        let mut session: SessionRunner<OrtBackend> = SessionRunner::new(
            "/models/document.onnx",
            "document-segmentation",
            ExecutionMode::CpuOnly,
        );
        session.initialize_load_state();
        session.first_run_canary = Some(first_run_canary(&temp));

        session.unload();

        assert_eq!(session.model_path, "/models/document.onnx");
        assert_eq!(session.model_namespace, "document-segmentation");
        assert!(!session.is_loaded());
        assert!(!session.has_load_state());
        assert!(has_canary(&temp));
    }

    #[test]
    fn reports_accelerated_provider_attempt_failures_with_model_context() {
        let error = super::MlError::Ort("provider registration failed".to_string());
        let message = provider_attempt_failure_message::<OrtBackend>(
            ExecutionProvider::CoreMl,
            "/models/face.onnx",
            "session construction",
            &error,
        )
        .unwrap();

        assert!(message.contains("CoreML session construction failed"));
        assert!(message.contains("'face.onnx'"));
        assert!(message.contains("provider registration failed"));
        assert!(message.contains("falling back"));
    }

    #[test]
    fn does_not_report_final_cpu_construction_failure_as_a_fallback() {
        let error = super::MlError::Ort("session construction failed".to_string());

        assert!(
            provider_attempt_failure_message::<OrtBackend>(
                ExecutionProvider::Cpu,
                "/models/face.onnx",
                "session construction",
                &error,
            )
            .is_none()
        );
    }

    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    pub(crate) enum FakeProvider {
        CoreMl,
        WebGpu,
        UncanaryPreflight,
        Cpu,
    }

    #[derive(Default)]
    struct FakeBackendState {
        providers: Vec<FakeProvider>,
        preflight: Option<PreflightCheck>,
        build_results: Vec<(FakeProvider, Result<(), MlError>)>,
        run_results: Vec<(FakeProvider, SessionRunResult<Vec<f32>>)>,
        golden_outputs: Vec<SessionRunResult<Vec<f32>>>,
        prepared_caches: Vec<FakeProvider>,
        finalized_caches: Vec<FakeProvider>,
        invalidated_caches: Vec<FakeProvider>,
        built_providers: Vec<FakeProvider>,
        golden_checks: Vec<FakeProvider>,
        events: Vec<String>,
    }

    std::thread_local! {
        static FAKE_STATE: RefCell<FakeBackendState> = RefCell::new(FakeBackendState::default());
    }

    fn with_fake_state<R>(f: impl FnOnce(&mut FakeBackendState) -> R) -> R {
        FAKE_STATE.with(|state| f(&mut state.borrow_mut()))
    }

    fn reset_fake_state(state: FakeBackendState) {
        FAKE_STATE.with(|cell| *cell.borrow_mut() = state);
    }

    #[derive(Debug)]
    pub(crate) struct FakeBackend;

    #[derive(Debug)]
    pub(crate) struct FakeSession {
        provider: FakeProvider,
    }

    impl Drop for FakeSession {
        fn drop(&mut self) {
            with_fake_state(|state| state.events.push(format!("drop:{:?}", self.provider)));
        }
    }

    impl BackendSession for FakeSession {
        fn run_f32(
            &mut self,
            _input: &PreparedF32Input,
            _input_shape: &[i64],
        ) -> SessionRunResult<(Vec<i64>, Vec<f32>)> {
            let result = with_fake_state(|state| {
                let index = state
                    .run_results
                    .iter()
                    .position(|(provider, _)| *provider == self.provider)
                    .expect("configured run result for provider");
                state.run_results.remove(index).1
            })?;
            Ok((vec![1, result.len() as i64], result))
        }

        fn with_prepared_float_output<T>(
            &mut self,
            input: &PreparedF32Input,
            input_shape: &[i64],
            consume: impl FnOnce(&[i64], BorrowedFloatTensor<'_>) -> MlResult<T>,
        ) -> SessionRunResult<T> {
            let (shape, values) = self.run_f32(input, input_shape)?;
            consume(&shape, BorrowedFloatTensor::F32(&values)).map_err(Into::into)
        }

        fn run_i32_f32(
            &mut self,
            _input: &[i32],
            _input_shape: &[i64],
        ) -> SessionRunResult<(Vec<i64>, Vec<f32>)> {
            unreachable!("not used in fake tests")
        }

        fn run_named_f32(
            &mut self,
            _inputs: &[NamedInput<'_>],
        ) -> SessionRunResult<(Vec<i64>, Vec<f32>)> {
            unreachable!("not used in fake tests")
        }

        fn run_golden(
            &mut self,
            _input_shape: &[i64],
            _input: &golden_test::PreparedGoldenInput,
        ) -> SessionRunResult<Vec<f32>> {
            with_fake_state(|state| {
                assert!(
                    !state.golden_outputs.is_empty(),
                    "missing fake golden output"
                );
                state.golden_outputs.remove(0)
            })
        }

        fn static_input_shape(&self, _file_name: &str) -> Result<Vec<i64>, String> {
            Ok(vec![1, 4])
        }
    }

    impl InferenceBackend for FakeBackend {
        type Provider = FakeProvider;
        type Session = FakeSession;
        type CacheHandle = FakeProvider;

        const SESSION_KIND: &'static str = "Fake";

        fn plan_providers(_mode: ExecutionMode) -> Vec<Self::Provider> {
            with_fake_state(|state| state.providers.clone())
        }

        fn provider_label(provider: Self::Provider) -> Option<&'static str> {
            match provider {
                FakeProvider::CoreMl => Some("CoreML"),
                FakeProvider::WebGpu => Some("WebGPU"),
                FakeProvider::UncanaryPreflight => Some("UncanaryPreflight"),
                FakeProvider::Cpu => None,
            }
        }

        fn provider_usage(provider: Self::Provider) -> ProviderUsage {
            ProviderUsage {
                coreml: provider == FakeProvider::CoreMl,
                webgpu: provider == FakeProvider::WebGpu,
                litert: false,
            }
        }

        fn crash_canary(provider: Self::Provider) -> Option<CrashCanaryConfig> {
            (provider == FakeProvider::WebGpu).then_some(FAKE_CANARY)
        }

        fn requires_golden_self_test(provider: Self::Provider) -> bool {
            with_fake_state(|state| state.golden_checks.push(provider));
            matches!(provider, FakeProvider::CoreMl | FakeProvider::WebGpu)
        }

        fn preflight_check(provider: Self::Provider) -> PreflightCheck {
            if matches!(
                provider,
                FakeProvider::WebGpu | FakeProvider::UncanaryPreflight
            ) {
                with_fake_state(|state| match state.preflight.take() {
                    Some(PreflightCheck::Denied(msg)) => PreflightCheck::Denied(msg),
                    Some(PreflightCheck::Failed(msg)) => PreflightCheck::Failed(msg),
                    Some(PreflightCheck::Allowed) | None => PreflightCheck::Allowed,
                })
            } else {
                PreflightCheck::Allowed
            }
        }

        fn prepare_cache(
            provider: Self::Provider,
            _model_path: &str,
            _model_namespace: &str,
        ) -> Option<Self::CacheHandle> {
            if provider == FakeProvider::CoreMl {
                with_fake_state(|state| state.prepared_caches.push(provider));
                Some(provider)
            } else {
                None
            }
        }

        fn finalize_cache(cache: Self::CacheHandle, _model_path: &str) {
            with_fake_state(|state| {
                state.finalized_caches.push(cache);
                state.events.push(format!("finalize:{cache:?}"));
            });
        }

        fn invalidate_cache(cache: Self::CacheHandle, _model_path: &str) {
            with_fake_state(|state| {
                state.invalidated_caches.push(cache);
                state.events.push(format!("invalidate:{cache:?}"));
            });
        }

        fn build_session(
            request: &SessionBuildRequest<'_, Self::Provider>,
            _cache: Option<&Self::CacheHandle>,
        ) -> MlResult<Self::Session> {
            with_fake_state(|state| {
                state.built_providers.push(request.provider);
                let index = state
                    .build_results
                    .iter()
                    .position(|(provider, _)| *provider == request.provider)
                    .expect("configured build result for provider");
                state.build_results.remove(index).1?;
                Ok(FakeSession {
                    provider: request.provider,
                })
            })
        }
    }

    #[test]
    fn fake_backend_construction_failure_invalidates_cache_and_falls_back() {
        reset_fake_state(FakeBackendState {
            providers: vec![FakeProvider::CoreMl, FakeProvider::Cpu],
            build_results: vec![
                (
                    FakeProvider::CoreMl,
                    Err(MlError::Ort("coreml failed".to_string())),
                ),
                (FakeProvider::Cpu, Ok(())),
            ],
            run_results: vec![(FakeProvider::Cpu, Ok(vec![1.0, 2.0]))],
            ..FakeBackendState::default()
        });

        let mut session =
            SessionRunner::<FakeBackend>::new("model.onnx", "test", ExecutionMode::PlatformDefault)
                .with_unvalidated_acceleration();
        let input = PreparedF32Input::new(vec![1.0]);
        let ((_, values), usage) = session
            .run(|backend| backend.run_f32(&input, &[1, 1]))
            .unwrap();

        assert_eq!(values, [1.0, 2.0]);
        assert_eq!(usage, ProviderUsage::default());
        with_fake_state(|state| {
            assert_eq!(state.prepared_caches, [FakeProvider::CoreMl]);
            assert_eq!(state.invalidated_caches, [FakeProvider::CoreMl]);
            assert!(state.finalized_caches.is_empty());
            assert_eq!(
                state.built_providers,
                [FakeProvider::CoreMl, FakeProvider::Cpu]
            );
        });
    }

    #[test]
    fn fake_backend_retryable_inference_failure_falls_back_while_terminal_does_not() {
        reset_fake_state(FakeBackendState {
            providers: vec![FakeProvider::WebGpu, FakeProvider::Cpu],
            build_results: vec![(FakeProvider::WebGpu, Ok(())), (FakeProvider::Cpu, Ok(()))],
            run_results: vec![
                (
                    FakeProvider::WebGpu,
                    Err(SessionRunError::retryable(MlError::Ort(
                        "transient gpu failure".to_string(),
                    ))),
                ),
                (FakeProvider::Cpu, Ok(vec![3.0])),
            ],
            ..FakeBackendState::default()
        });

        let temp = tempfile::tempdir().unwrap();
        let model = model_in(&temp);
        let mut session = SessionRunner::<FakeBackend>::new(
            model.to_str().unwrap(),
            "test",
            ExecutionMode::PlatformDefault,
        )
        .with_unvalidated_acceleration();
        let input = PreparedF32Input::new(vec![1.0]);
        let ((_, values), usage) = session
            .run(|backend| backend.run_f32(&input, &[1, 1]))
            .unwrap();

        assert_eq!(values, [3.0]);
        assert_eq!(usage, ProviderUsage::default());
        assert!(has_canary(&temp));

        reset_fake_state(FakeBackendState {
            providers: vec![FakeProvider::WebGpu, FakeProvider::Cpu],
            build_results: vec![(FakeProvider::WebGpu, Ok(())), (FakeProvider::Cpu, Ok(()))],
            run_results: vec![(
                FakeProvider::WebGpu,
                Err(SessionRunError::Terminal(MlError::Postprocess(
                    "bad shape".to_string(),
                ))),
            )],
            ..FakeBackendState::default()
        });

        let temp = tempfile::tempdir().unwrap();
        let model = model_in(&temp);
        let mut session = SessionRunner::<FakeBackend>::new(
            model.to_str().unwrap(),
            "test",
            ExecutionMode::PlatformDefault,
        )
        .with_unvalidated_acceleration();
        let error = session
            .run(|backend| backend.run_f32(&input, &[1, 1]))
            .unwrap_err();

        assert!(matches!(error, MlError::Postprocess(_)), "{error}");
        assert!(!has_canary(&temp));
        with_fake_state(|state| {
            assert_eq!(state.built_providers, [FakeProvider::WebGpu]);
        });
    }

    #[test]
    fn fake_backend_coreml_golden_failure_drops_session_before_invalidating_cache() {
        let entry = golden_test::lookup("mobilefacenet_portable_static_b1.onnx").unwrap();
        reset_fake_state(FakeBackendState {
            providers: vec![FakeProvider::CoreMl, FakeProvider::Cpu],
            build_results: vec![(FakeProvider::CoreMl, Ok(())), (FakeProvider::Cpu, Ok(()))],
            golden_outputs: vec![
                Ok(vec![0.0; entry.output_len]),
                Err(SessionRunError::retryable(MlError::Ort(
                    "golden inference failed".to_string(),
                ))),
            ],
            run_results: vec![(FakeProvider::Cpu, Ok(vec![4.0]))],
            ..FakeBackendState::default()
        });

        let mut session = SessionRunner::<FakeBackend>::new(
            "mobilefacenet_portable_static_b1.onnx",
            "face-embedding",
            ExecutionMode::PlatformDefault,
        );
        let input = PreparedF32Input::new(vec![1.0]);
        let ((_, values), usage) = session
            .run(|backend| backend.run_f32(&input, &[1, 1]))
            .unwrap();

        assert_eq!(values, [4.0]);
        assert_eq!(usage, ProviderUsage::default());
        with_fake_state(|state| {
            assert_eq!(state.prepared_caches, [FakeProvider::CoreMl]);
            assert_eq!(state.invalidated_caches, [FakeProvider::CoreMl]);
            assert!(state.finalized_caches.is_empty());
            assert_eq!(state.events, ["drop:CoreMl", "invalidate:CoreMl"]);
        });
    }

    #[test]
    fn fake_backend_coreml_golden_success_finalizes_cache() {
        let entry = golden_test::lookup("mobilefacenet_portable_static_b1.onnx").unwrap();
        reset_fake_state(FakeBackendState {
            providers: vec![FakeProvider::CoreMl, FakeProvider::Cpu],
            build_results: vec![(FakeProvider::CoreMl, Ok(()))],
            golden_outputs: vec![
                Ok(vec![0.0; entry.output_len]),
                Ok(entry.expected_sample.to_vec()),
            ],
            run_results: vec![(FakeProvider::CoreMl, Ok(vec![4.5]))],
            ..FakeBackendState::default()
        });

        let mut session = SessionRunner::<FakeBackend>::new(
            "mobilefacenet_portable_static_b1.onnx",
            "face-embedding",
            ExecutionMode::PlatformDefault,
        );
        let input = PreparedF32Input::new(vec![1.0]);
        let ((_, values), usage) = session
            .run(|backend| backend.run_f32(&input, &[1, 1]))
            .unwrap();
        drop(session);

        assert_eq!(values, [4.5]);
        assert_eq!(
            usage,
            ProviderUsage {
                coreml: true,
                webgpu: false,
                litert: false,
            }
        );
        with_fake_state(|state| {
            assert_eq!(state.prepared_caches, [FakeProvider::CoreMl]);
            assert_eq!(state.finalized_caches, [FakeProvider::CoreMl]);
            assert!(state.invalidated_caches.is_empty());
            assert_eq!(state.built_providers, [FakeProvider::CoreMl]);
            assert_eq!(state.events, ["finalize:CoreMl", "drop:CoreMl"]);
        });
    }

    #[test]
    fn fake_backend_golden_self_test_success_disarms_canary() {
        let entry = golden_test::lookup("mobilefacenet_portable_static_b1.onnx").unwrap();
        reset_fake_state(FakeBackendState {
            providers: vec![FakeProvider::WebGpu, FakeProvider::Cpu],
            build_results: vec![(FakeProvider::WebGpu, Ok(()))],
            golden_outputs: vec![
                Ok(vec![0.0; entry.output_len]),
                Ok(entry.expected_sample.to_vec()),
            ],
            run_results: vec![(FakeProvider::WebGpu, Ok(vec![5.0]))],
            ..FakeBackendState::default()
        });

        let temp = tempfile::tempdir().unwrap();
        let model = temp
            .path()
            .join("face-embedding")
            .join("mobilefacenet_portable_static_b1.onnx");

        let mut session = SessionRunner::<FakeBackend>::new(
            model.to_str().unwrap(),
            "face-embedding",
            ExecutionMode::PlatformDefault,
        );
        let input = PreparedF32Input::new(vec![1.0]);
        let ((_, values), usage) = session
            .run(|backend| backend.run_f32(&input, &[1, 1]))
            .unwrap();

        assert_eq!(values, [5.0]);
        assert_eq!(
            usage,
            ProviderUsage {
                coreml: false,
                webgpu: true,
                litert: false,
            }
        );
        assert!(!has_canary(&temp));
    }

    #[test]
    fn fake_backend_golden_self_test_failure_leaves_canary_armed_and_falls_back() {
        let entry = golden_test::lookup("mobilefacenet_portable_static_b1.onnx").unwrap();
        reset_fake_state(FakeBackendState {
            providers: vec![FakeProvider::WebGpu, FakeProvider::Cpu],
            build_results: vec![(FakeProvider::WebGpu, Ok(())), (FakeProvider::Cpu, Ok(()))],
            golden_outputs: vec![
                Ok(vec![0.0; entry.output_len]),
                Err(SessionRunError::retryable(MlError::Ort(
                    "golden inference failed".to_string(),
                ))),
            ],
            run_results: vec![(FakeProvider::Cpu, Ok(vec![5.5]))],
            ..FakeBackendState::default()
        });

        let temp = tempfile::tempdir().unwrap();
        let model = temp
            .path()
            .join("face-embedding")
            .join("mobilefacenet_portable_static_b1.onnx");

        let mut session = SessionRunner::<FakeBackend>::new(
            model.to_str().unwrap(),
            "face-embedding",
            ExecutionMode::PlatformDefault,
        );
        let input = PreparedF32Input::new(vec![1.0]);
        let ((_, values), usage) = session
            .run(|backend| backend.run_f32(&input, &[1, 1]))
            .unwrap();

        assert_eq!(values, [5.5]);
        assert_eq!(usage, ProviderUsage::default());
        assert!(has_canary(&temp));
    }

    #[test]
    fn fake_backend_preflight_denied_disarms_canary_while_failed_keeps_it_armed() {
        let temp = tempfile::tempdir().unwrap();
        let model = model_in(&temp);
        reset_fake_state(FakeBackendState {
            providers: vec![FakeProvider::WebGpu, FakeProvider::Cpu],
            preflight: Some(PreflightCheck::Denied("not allowlisted")),
            build_results: vec![(FakeProvider::Cpu, Ok(()))],
            run_results: vec![(FakeProvider::Cpu, Ok(vec![6.0]))],
            ..FakeBackendState::default()
        });

        let mut session = SessionRunner::<FakeBackend>::new(
            model.to_str().unwrap(),
            "test",
            ExecutionMode::PlatformDefault,
        )
        .with_unvalidated_acceleration();
        let input = PreparedF32Input::new(vec![1.0]);
        let ((_, values), _) = session
            .run(|backend| backend.run_f32(&input, &[1, 1]))
            .unwrap();
        assert_eq!(values, [6.0]);
        assert!(!has_canary(&temp));

        reset_fake_state(FakeBackendState {
            providers: vec![FakeProvider::WebGpu, FakeProvider::Cpu],
            preflight: Some(PreflightCheck::Failed("probe crashed".to_string())),
            build_results: vec![(FakeProvider::Cpu, Ok(()))],
            run_results: vec![(FakeProvider::Cpu, Ok(vec![7.0]))],
            ..FakeBackendState::default()
        });

        let mut session = SessionRunner::<FakeBackend>::new(
            model.to_str().unwrap(),
            "test",
            ExecutionMode::PlatformDefault,
        )
        .with_unvalidated_acceleration();
        let ((_, values), _) = session
            .run(|backend| backend.run_f32(&input, &[1, 1]))
            .unwrap();
        assert_eq!(values, [7.0]);
        assert!(has_canary(&temp));
    }

    #[test]
    fn fake_backend_preflight_runs_without_crash_canary() {
        reset_fake_state(FakeBackendState {
            providers: vec![FakeProvider::UncanaryPreflight, FakeProvider::Cpu],
            preflight: Some(PreflightCheck::Denied("unsupported device")),
            build_results: vec![(FakeProvider::Cpu, Ok(()))],
            run_results: vec![(FakeProvider::Cpu, Ok(vec![8.0]))],
            ..FakeBackendState::default()
        });

        let mut session =
            SessionRunner::<FakeBackend>::new("model.onnx", "test", ExecutionMode::PlatformDefault)
                .with_unvalidated_acceleration();
        let input = PreparedF32Input::new(vec![1.0]);
        let ((_, values), _) = session
            .run(|backend| backend.run_f32(&input, &[1, 1]))
            .unwrap();

        assert_eq!(values, [8.0]);
        with_fake_state(|state| {
            assert_eq!(state.built_providers, [FakeProvider::Cpu]);
        });
    }

    #[test]
    fn fake_backend_corrupt_model_propagates_without_wrapping() {
        let temp = tempfile::tempdir().unwrap();
        let model = model_in(&temp);
        let model_str = model.to_string_lossy().into_owned();

        reset_fake_state(FakeBackendState {
            providers: vec![FakeProvider::WebGpu, FakeProvider::Cpu],
            build_results: vec![
                (
                    FakeProvider::WebGpu,
                    Err(MlError::Ort("webgpu skipped".to_string())),
                ),
                (
                    FakeProvider::Cpu,
                    Err(MlError::CorruptModel(model_str.clone())),
                ),
            ],
            ..FakeBackendState::default()
        });

        let mut session =
            SessionRunner::<FakeBackend>::new(&model_str, "test", ExecutionMode::PlatformDefault)
                .with_unvalidated_acceleration();
        let error = session.load().unwrap_err();
        assert!(matches!(error, MlError::CorruptModel(path) if path == model_str));
        with_fake_state(|state| {
            assert_eq!(
                state.built_providers,
                [FakeProvider::WebGpu, FakeProvider::Cpu]
            );
        });
    }

    #[test]
    fn fake_backend_rechecks_corrupt_source_before_inference_and_recovers() {
        let temp = tempfile::tempdir().unwrap();
        let model = model_in(&temp);
        let model_str = model.to_string_lossy().into_owned();
        let corrupt_model = || Err(MlError::CorruptModel(model_str.clone()));
        for _ in 0..2 {
            drop(canary::arm_canary(&model_str, "test", FAKE_CANARY).unwrap());
        }
        let canary_path = temp.path().join(format!("{}test", FAKE_CANARY.file_prefix));

        reset_fake_state(FakeBackendState {
            providers: vec![FakeProvider::WebGpu, FakeProvider::Cpu],
            build_results: vec![
                (FakeProvider::WebGpu, corrupt_model()),
                (FakeProvider::WebGpu, corrupt_model()),
                (FakeProvider::WebGpu, Ok(())),
                (FakeProvider::Cpu, Ok(())),
            ],
            run_results: vec![(FakeProvider::WebGpu, Ok(vec![8.0]))],
            ..FakeBackendState::default()
        });

        let mut session =
            SessionRunner::<FakeBackend>::new(&model_str, "test", ExecutionMode::PlatformDefault)
                .with_unvalidated_acceleration();
        let error = session.load().unwrap_err();
        assert!(matches!(error, MlError::CorruptModel(path) if path == model_str));
        assert_eq!(std::fs::read_to_string(&canary_path).unwrap().trim(), "2");

        let input = PreparedF32Input::new(vec![1.0]);
        let error = session
            .run(|backend| backend.run_f32(&input, &[1, 1]))
            .unwrap_err();
        assert!(matches!(error, MlError::CorruptModel(path) if path == model_str));
        assert_eq!(std::fs::read_to_string(&canary_path).unwrap().trim(), "2");

        let ((_, values), usage) = session
            .run(|backend| backend.run_f32(&input, &[1, 1]))
            .unwrap();
        assert_eq!(values, [8.0]);
        assert!(usage.webgpu);
        assert!(!has_canary(&temp));
        with_fake_state(|state| {
            assert_eq!(state.built_providers, [FakeProvider::WebGpu; 3]);
        });
    }

    #[test]
    fn fake_backend_exhausted_fallbacks_report_neutral_runtime_error() {
        let temp = tempfile::tempdir().unwrap();
        let model = model_in(&temp);
        let model_str = model.to_string_lossy().into_owned();

        reset_fake_state(FakeBackendState {
            providers: vec![FakeProvider::WebGpu, FakeProvider::Cpu],
            preflight: Some(PreflightCheck::Denied("unsupported device")),
            build_results: vec![(
                FakeProvider::Cpu,
                Err(MlError::Runtime("cpu init failed".to_string())),
            )],
            ..FakeBackendState::default()
        });

        let mut session =
            SessionRunner::<FakeBackend>::new(&model_str, "test", ExecutionMode::PlatformDefault)
                .with_unvalidated_acceleration();
        let error = session.load().unwrap_err();
        assert!(matches!(
            error,
            MlError::Runtime(ref message)
                if message.contains("failed to create Fake session")
                    && message.contains("unsupported device")
                    && message.contains("cpu init failed")
        ));
    }

    #[test]
    fn fake_backend_golden_self_test_failure_reports_neutral_runtime_error() {
        let entry = golden_test::lookup("mobilefacenet_portable_static_b1.onnx").unwrap();
        reset_fake_state(FakeBackendState {
            providers: vec![FakeProvider::CoreMl],
            build_results: vec![(FakeProvider::CoreMl, Ok(()))],
            golden_outputs: vec![
                Ok(vec![0.0; entry.output_len]),
                Ok(vec![0.0; entry.output_len]),
            ],
            ..FakeBackendState::default()
        });

        let mut session = SessionRunner::<FakeBackend>::new(
            "mobilefacenet_portable_static_b1.onnx",
            "face-embedding",
            ExecutionMode::PlatformDefault,
        );
        let error = session.load().unwrap_err();
        assert!(matches!(
            error,
            MlError::Runtime(ref message)
                if message.contains("failed to create Fake session")
                    && message.contains("golden self-test failed for 'mobilefacenet_portable_static_b1.onnx'")
        ));
    }

    #[test]
    fn provider_plan_filters_out_quarantined_provider_using_backends_own_prefix() {
        let temp = tempfile::tempdir().unwrap();
        let model = temp
            .path()
            .join("face-embedding")
            .join("mobilefacenet_portable_static_b1.onnx");
        let model_str = model.to_string_lossy().into_owned();

        reset_fake_state(FakeBackendState {
            providers: vec![FakeProvider::WebGpu, FakeProvider::Cpu],
            ..FakeBackendState::default()
        });

        for _ in 0..3 {
            drop(canary::arm_canary(&model_str, "face-embedding", webgpu_canary_config()).unwrap());
        }
        let mut plan = ProviderPlan::new::<FakeBackend>(
            ExecutionMode::PlatformDefault,
            &model_str,
            AccelerationValidation::GoldenRequired,
        );
        let mut selected = Vec::new();
        super::backend::run_provider_plan(
            &mut plan,
            |_| false,
            |provider| {
                selected.push(provider);
                Err::<(), ()>(())
            },
        )
        .unwrap_err();
        assert_eq!(selected, [FakeProvider::WebGpu, FakeProvider::Cpu]);

        for _ in 0..3 {
            drop(canary::arm_canary(&model_str, "face-embedding", FAKE_CANARY).unwrap());
        }
        let mut plan = ProviderPlan::new::<FakeBackend>(
            ExecutionMode::PlatformDefault,
            &model_str,
            AccelerationValidation::GoldenRequired,
        );
        selected.clear();
        super::backend::run_provider_plan(
            &mut plan,
            |_| false,
            |provider| {
                selected.push(provider);
                Err::<(), ()>(())
            },
        )
        .unwrap_err();
        assert_eq!(selected, [FakeProvider::Cpu]);
    }

    #[test]
    fn quarantined_provider_short_circuits_before_golden_check() {
        let temp = tempfile::tempdir().unwrap();
        let model = temp
            .path()
            .join("face-embedding")
            .join("unknown-model.onnx");
        let model_str = model.to_string_lossy().into_owned();

        reset_fake_state(FakeBackendState {
            providers: vec![FakeProvider::WebGpu, FakeProvider::Cpu],
            ..FakeBackendState::default()
        });

        for _ in 0..3 {
            drop(canary::arm_canary(&model_str, "face-embedding", FAKE_CANARY).unwrap());
        }

        let mut plan = ProviderPlan::new::<FakeBackend>(
            ExecutionMode::PlatformDefault,
            &model_str,
            AccelerationValidation::GoldenRequired,
        );
        let mut selected = Vec::new();
        super::backend::run_provider_plan(
            &mut plan,
            |_| false,
            |provider| {
                selected.push(provider);
                Err::<(), ()>(())
            },
        )
        .unwrap_err();

        assert_eq!(selected, [FakeProvider::Cpu]);
        with_fake_state(|state| assert_eq!(state.golden_checks, [FakeProvider::Cpu]));
    }

    #[test]
    fn provider_plan_filters_out_unvalidated_golden_required_provider() {
        reset_fake_state(FakeBackendState {
            providers: vec![FakeProvider::CoreMl, FakeProvider::Cpu],
            ..FakeBackendState::default()
        });

        let mut gated = ProviderPlan::new::<FakeBackend>(
            ExecutionMode::PlatformDefault,
            "unknown-model.onnx",
            AccelerationValidation::GoldenRequired,
        );
        let mut gated_selected = Vec::new();
        super::backend::run_provider_plan(
            &mut gated,
            |_| false,
            |provider| {
                gated_selected.push(provider);
                Err::<(), ()>(())
            },
        )
        .unwrap_err();
        assert_eq!(gated_selected, [FakeProvider::Cpu]);

        let mut unvalidated = ProviderPlan::new::<FakeBackend>(
            ExecutionMode::PlatformDefault,
            "unknown-model.onnx",
            AccelerationValidation::Unvalidated,
        );
        let mut unvalidated_selected = Vec::new();
        super::backend::run_provider_plan(
            &mut unvalidated,
            |_| false,
            |provider| {
                unvalidated_selected.push(provider);
                Err::<(), ()>(())
            },
        )
        .unwrap_err();
        assert_eq!(
            unvalidated_selected,
            [FakeProvider::CoreMl, FakeProvider::Cpu]
        );
    }

    #[test]
    fn inference_session_dispatches_across_engines_at_runtime() {
        let onnx = InferenceSession::new("model.onnx", "indexing", ExecutionMode::CpuOnly);
        assert_eq!(onnx.engine(), EngineKind::Onnx);
        assert_eq!(onnx.model_path(), "model.onnx");
        assert!(!onnx.is_loaded());

        let litert = InferenceSession::new("model.tflite", "indexing", ExecutionMode::CpuOnly);
        assert_eq!(litert.engine(), EngineKind::LiteRt);
        assert_eq!(litert.model_path(), "model.tflite");
        assert!(!litert.is_loaded());

        assert!(super::is_supported_model_file("model.onnx"));
        assert!(super::is_supported_model_file("model.tflite"));
        assert!(super::is_supported_model_file("MODEL.TFLITE"));
        assert!(!super::is_supported_model_file("vocab.txt"));

        reset_fake_state(FakeBackendState {
            providers: vec![FakeProvider::Cpu],
            build_results: vec![(FakeProvider::Cpu, Ok(()))],
            run_results: vec![(FakeProvider::Cpu, Ok(vec![9.0, 10.0]))],
            ..FakeBackendState::default()
        });

        let mut fake = InferenceSession::for_engine(
            EngineKind::Fake,
            "model.fake",
            "indexing",
            ExecutionMode::CpuOnly,
        )
        .with_unvalidated_acceleration();
        assert_eq!(fake.engine(), EngineKind::Fake);
        assert_eq!(fake.model_path(), "model.fake");
        fake.initialize_load_state();

        let input = PreparedF32Input::new(vec![1.0]);
        let ((shape, values), usage) = fake
            .run(|session| session.run_f32(&input, &[1, 1]))
            .unwrap();
        assert_eq!(shape, [1, 2]);
        assert_eq!(values, [9.0, 10.0]);
        assert_eq!(usage, ProviderUsage::default());
        assert!(fake.is_loaded());
        fake.unload();
        assert!(!fake.is_loaded());

        reset_fake_state(FakeBackendState {
            providers: vec![FakeProvider::Cpu],
            build_results: vec![(FakeProvider::Cpu, Ok(()))],
            ..FakeBackendState::default()
        });
        let cpu_session: EngineSession =
            build_cpu_session_for_engine(EngineKind::Fake, "model.fake").unwrap();
        assert_eq!(
            cpu_session.static_input_shape("model.fake").unwrap(),
            [1, 4]
        );
    }
}
