use std::fmt;

use crate::error::{MlError, MlResult};

use super::{
    canary::{self, CrashCanaryConfig},
    golden_test::PreparedGoldenInput,
    tensor::{BorrowedFloatTensor, NamedInput, PreparedF32Input},
};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum ExecutionMode {
    PlatformDefault,
    GpuPreferred,
    CpuOnly,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) struct ProviderUsage {
    pub(crate) coreml: bool,
    pub(crate) webgpu: bool,
    pub(crate) litert: bool,
}

impl ProviderUsage {
    pub(crate) fn merge(self, other: Self) -> Self {
        Self {
            coreml: self.coreml || other.coreml,
            webgpu: self.webgpu || other.webgpu,
            litert: self.litert || other.litert,
        }
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) enum GpuPrecision {
    #[default]
    Fp16,
    Fp32,
}

#[derive(Clone, Debug, Default)]
pub(crate) struct GpuOptions {
    pub(crate) subgraphs: bool,
    #[cfg(any(target_os = "android", target_os = "linux", target_os = "windows"))]
    pub(crate) prefer_nhwc: bool,
    pub(crate) precision: GpuPrecision,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum AccelerationValidation {
    GoldenRequired,
    Unvalidated,
}

#[derive(Debug)]
pub(crate) enum SessionRunError {
    Retryable(MlError),
    Terminal(MlError),
}

pub(crate) type SessionRunResult<T> = Result<T, SessionRunError>;

impl SessionRunError {
    pub(crate) fn retryable(error: MlError) -> Self {
        Self::Retryable(error)
    }

    pub(crate) fn is_retryable(&self) -> bool {
        matches!(self, Self::Retryable(_))
    }

    pub(crate) fn into_ml_error(self) -> MlError {
        match self {
            Self::Retryable(error) | Self::Terminal(error) => error,
        }
    }
}

impl fmt::Display for SessionRunError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Retryable(error) | Self::Terminal(error) => error.fmt(formatter),
        }
    }
}

impl From<MlError> for SessionRunError {
    fn from(error: MlError) -> Self {
        Self::Terminal(error)
    }
}

impl From<SessionRunError> for MlError {
    fn from(error: SessionRunError) -> Self {
        error.into_ml_error()
    }
}

#[derive(Debug, PartialEq, Eq)]
pub(crate) enum PreflightCheck {
    Allowed,
    #[cfg(any(target_os = "android", test))]
    Denied(&'static str),
    #[cfg(any(target_os = "android", test))]
    Failed(String),
}

pub(crate) struct SessionBuildRequest<'a, P> {
    pub(crate) provider: P,
    pub(crate) model_path: &'a str,
    pub(crate) gpu_options: Option<&'a GpuOptions>,
}

pub(crate) trait BackendSession: Send + fmt::Debug {
    fn run_f32(
        &mut self,
        input: &PreparedF32Input,
        input_shape: &[i64],
    ) -> SessionRunResult<(Vec<i64>, Vec<f32>)>;

    fn with_prepared_float_output<T>(
        &mut self,
        input: &PreparedF32Input,
        input_shape: &[i64],
        consume: impl FnOnce(&[i64], BorrowedFloatTensor<'_>) -> MlResult<T>,
    ) -> SessionRunResult<T>;

    fn run_i32_f32(
        &mut self,
        input: &[i32],
        input_shape: &[i64],
    ) -> SessionRunResult<(Vec<i64>, Vec<f32>)>;

    fn run_named_f32(
        &mut self,
        inputs: &[NamedInput<'_>],
    ) -> SessionRunResult<(Vec<i64>, Vec<f32>)>;

    fn run_golden(
        &mut self,
        input_shape: &[i64],
        input: &PreparedGoldenInput,
    ) -> SessionRunResult<Vec<f32>>;

    fn static_input_shape(&self, file_name: &str) -> Result<Vec<i64>, String>;
}

pub(crate) trait InferenceBackend: Send + fmt::Debug + 'static {
    type Provider: Copy + Eq + fmt::Debug + Send;
    type Session: BackendSession;
    type CacheHandle: Send;

    const SESSION_KIND: &'static str;

    fn plan_providers(mode: ExecutionMode) -> Vec<Self::Provider>;

    fn provider_label(provider: Self::Provider) -> Option<&'static str>;

    fn provider_usage(provider: Self::Provider) -> ProviderUsage;

    fn backend_error(message: String) -> MlError {
        MlError::Runtime(message)
    }

    fn crash_canary(_provider: Self::Provider) -> Option<CrashCanaryConfig> {
        None
    }

    fn requires_golden_self_test(provider: Self::Provider) -> bool;

    fn preflight_check(_provider: Self::Provider) -> PreflightCheck {
        PreflightCheck::Allowed
    }

    fn prepare_cache(
        _provider: Self::Provider,
        _model_path: &str,
        _model_namespace: &str,
    ) -> Option<Self::CacheHandle> {
        None
    }

    fn finalize_cache(_cache: Self::CacheHandle, _model_path: &str) {}

    fn invalidate_cache(_cache: Self::CacheHandle, _model_path: &str) {}

    fn build_session(
        request: &SessionBuildRequest<'_, Self::Provider>,
        cache: Option<&Self::CacheHandle>,
    ) -> MlResult<Self::Session>;
}

#[derive(Debug)]
pub(crate) struct ProviderPlan<P> {
    providers: Vec<P>,
    next: usize,
}

impl<P: Copy> ProviderPlan<P> {
    pub(crate) fn new<B: InferenceBackend<Provider = P>>(
        mode: ExecutionMode,
        model_path: &str,
        validation: AccelerationValidation,
    ) -> Self {
        let providers = B::plan_providers(mode)
            .into_iter()
            .filter(|provider| {
                if let Some(canary) = B::crash_canary(*provider)
                    && !canary::allowed_for_model(model_path, canary)
                {
                    return false;
                }
                if B::requires_golden_self_test(*provider) {
                    let provider_label = B::provider_label(*provider).unwrap_or("Accelerated");
                    return super::accelerated_provider_allowed(
                        model_path,
                        provider_label,
                        validation,
                    );
                }
                true
            })
            .collect();
        Self::from_providers(providers)
    }

    pub(in crate::inference) fn from_providers(providers: Vec<P>) -> Self {
        Self { providers, next: 0 }
    }

    fn next_provider(&mut self) -> Option<P> {
        let provider = self.providers.get(self.next).copied()?;
        self.next += 1;
        Some(provider)
    }

    pub(crate) fn has_fallback(&self) -> bool {
        self.next < self.providers.len()
    }

    fn retain_last_provider_for_retry(&mut self) {
        self.next = self.providers.len().saturating_sub(1);
    }
}

pub(crate) fn run_provider_plan<P: Copy, T, E>(
    plan: &mut ProviderPlan<P>,
    stop_on_error: impl Fn(&E) -> bool,
    mut attempt: impl FnMut(P) -> Result<T, E>,
) -> Result<(T, P), Vec<E>> {
    let mut errors = Vec::new();
    while let Some(provider) = plan.next_provider() {
        match attempt(provider) {
            Ok(value) => return Ok((value, provider)),
            Err(error) if stop_on_error(&error) => {
                plan.next -= 1;
                return Err(vec![error]);
            }
            Err(error) => errors.push(error),
        }
    }

    plan.retain_last_provider_for_retry();
    Err(errors)
}

#[cfg(test)]
mod tests {
    use super::{ProviderPlan, run_provider_plan};

    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    enum TestProvider {
        Primary,
        Secondary,
        Fallback,
    }

    #[test]
    fn construction_falls_through_and_selects_the_successful_provider() {
        let mut plan = accelerated_provider_plan();
        let mut attempted = Vec::new();

        let result = run_provider_plan(
            &mut plan,
            |_| false,
            |provider| {
                attempted.push(provider);
                match provider {
                    TestProvider::Secondary => Ok("session"),
                    _ => Err(provider),
                }
            },
        );

        assert_eq!(result, Ok(("session", TestProvider::Secondary)));
        assert_eq!(attempted, [TestProvider::Primary, TestProvider::Secondary]);
        assert!(plan.has_fallback());
    }

    #[test]
    fn retry_resumes_strictly_after_the_provider_that_was_selected() {
        let mut plan = accelerated_provider_plan();
        run_provider_plan(
            &mut plan,
            |_| false,
            |provider| match provider {
                TestProvider::Secondary => Ok(()),
                _ => Err(()),
            },
        )
        .unwrap();

        let mut attempted = Vec::new();
        let result = run_provider_plan(
            &mut plan,
            |_| false,
            |provider| {
                attempted.push(provider);
                Ok::<_, ()>("fallback session")
            },
        );

        assert_eq!(result, Ok(("fallback session", TestProvider::Fallback)));
        assert_eq!(attempted, [TestProvider::Fallback]);
        assert!(!plan.has_fallback());
    }

    #[test]
    fn provider_attempts_are_bounded_and_preserve_each_failure() {
        let mut plan = accelerated_provider_plan();
        let mut attempted = Vec::new();

        let errors = run_provider_plan::<_, (), _>(
            &mut plan,
            |_| false,
            |provider| {
                attempted.push(provider);
                Err(provider)
            },
        )
        .unwrap_err();

        assert_eq!(
            attempted,
            [
                TestProvider::Primary,
                TestProvider::Secondary,
                TestProvider::Fallback,
            ]
        );
        assert_eq!(errors, attempted);
    }

    #[test]
    fn exhausted_single_provider_is_retained_as_the_only_construction_retry() {
        let mut plan = ProviderPlan::from_providers(vec![TestProvider::Fallback]);
        let mut attempts = 0;

        let first = run_provider_plan::<_, (), _>(
            &mut plan,
            |_| false,
            |provider| {
                attempts += 1;
                Err(provider)
            },
        );

        assert_eq!(first, Err(vec![TestProvider::Fallback]));
        assert_eq!(attempts, 1);
        assert!(plan.has_fallback());

        let retry = run_provider_plan(
            &mut plan,
            |_| false,
            |provider| {
                attempts += 1;
                Ok::<_, TestProvider>(provider)
            },
        );

        assert_eq!(retry, Ok((TestProvider::Fallback, TestProvider::Fallback)));
        assert_eq!(attempts, 2);
        assert!(!plan.has_fallback());
    }

    fn accelerated_provider_plan() -> ProviderPlan<TestProvider> {
        ProviderPlan::from_providers(vec![
            TestProvider::Primary,
            TestProvider::Secondary,
            TestProvider::Fallback,
        ])
    }
}
