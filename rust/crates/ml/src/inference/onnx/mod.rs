use std::path::PathBuf;

use half::prelude::{HalfFloatSliceExt, HalfFloatVecExt};
use ort::{
    session::{Session, SessionInputValue, SessionInputs, SessionOutputs},
    value::{Tensor, TensorElementType, TensorRef, ValueType},
};

use crate::{
    error::{MlError, MlResult},
    inference::{
        AccelerationValidation, BackendSession, BorrowedFloatTensor, ExecutionMode,
        InferenceBackend, NamedInput, NamedInputData, PreflightCheck, PreparedF32Input,
        ProviderUsage, SessionBuildRequest, SessionRunError, SessionRunResult,
        golden_test::PreparedGoldenInput,
    },
};

#[cfg(any(target_os = "ios", target_os = "macos", test))]
mod coreml_cache;
mod providers;
mod webgpu;

pub(in crate::inference) use providers::ExecutionProvider;
pub(crate) use providers::set_kleidiai_enabled;
pub(crate) use webgpu::set_enabled as set_webgpu_enabled;

#[cfg(any(target_os = "ios", target_os = "macos"))]
const ENABLE_PERSISTENT_COREML_CACHE: bool = true;

impl<R> From<ort::Error<R>> for MlError {
    fn from(value: ort::Error<R>) -> Self {
        MlError::Ort(value.to_string())
    }
}

impl<R> From<ort::Error<R>> for SessionRunError {
    fn from(error: ort::Error<R>) -> Self {
        Self::Terminal(error.into())
    }
}

fn session_run_error_from_ort(error: ort::Error) -> SessionRunError {
    match error.code() {
        ort::ErrorCode::GenericFailure
        | ort::ErrorCode::RuntimeException
        | ort::ErrorCode::ExecutionProviderFailure => SessionRunError::retryable(error.into()),
        _ => SessionRunError::Terminal(error.into()),
    }
}

fn session_load_error<R>(model_path: &str, error: ort::Error<R>) -> MlError {
    match error.code() {
        ort::ErrorCode::InvalidProtobuf => MlError::CorruptModel(model_path.to_string()),
        _ => error.into(),
    }
}

#[derive(Debug)]
pub(crate) struct OrtBackend;

impl InferenceBackend for OrtBackend {
    type Provider = ExecutionProvider;
    type Session = OrtSession;
    type CacheHandle = PathBuf;

    const SESSION_KIND: &'static str = "ONNX";
    const CRASH_CANARY_LABEL: &'static str = "WebGPU";

    fn plan_providers(
        mode: ExecutionMode,
        model_path: &str,
        validation: AccelerationValidation,
    ) -> Vec<Self::Provider> {
        providers::plan_providers(mode, model_path, validation)
    }

    fn provider_label(provider: Self::Provider) -> Option<&'static str> {
        provider.label()
    }

    fn provider_usage(provider: Self::Provider) -> ProviderUsage {
        ProviderUsage {
            coreml: provider == ExecutionProvider::CoreMl,
            webgpu: provider == ExecutionProvider::WebGpu,
        }
    }

    fn backend_error(message: String) -> MlError {
        MlError::Ort(message)
    }

    fn uses_crash_canary(provider: Self::Provider) -> bool {
        provider == ExecutionProvider::WebGpu
    }

    fn requires_golden_self_test(provider: Self::Provider) -> bool {
        matches!(
            provider,
            ExecutionProvider::CoreMl | ExecutionProvider::WebGpu
        )
    }

    fn preflight_check(_provider: Self::Provider) -> PreflightCheck {
        #[cfg(target_os = "android")]
        if _provider == ExecutionProvider::WebGpu {
            return match webgpu::check_adapter() {
                webgpu::AdapterCheck::Allowed => PreflightCheck::Allowed,
                webgpu::AdapterCheck::Denied => {
                    PreflightCheck::Denied("WebGPU skipped: GPU adapter is not on the allowlist")
                }
                webgpu::AdapterCheck::Failed => PreflightCheck::Failed(
                    "WebGPU skipped: Vulkan adapter probe failed".to_string(),
                ),
            };
        }
        PreflightCheck::Allowed
    }

    fn prepare_cache(
        _provider: Self::Provider,
        _model_path: &str,
        _model_namespace: &str,
    ) -> Option<Self::CacheHandle> {
        #[cfg(any(target_os = "ios", target_os = "macos"))]
        if _provider == ExecutionProvider::CoreMl {
            if ENABLE_PERSISTENT_COREML_CACHE {
                match coreml_cache::prepare_directory(_model_path, _model_namespace) {
                    Ok(cache_dir) => return Some(cache_dir),
                    Err(error) => {
                        log::warn!(
                            "failed to prepare persistent CoreML cache for '{}'; continuing without it: {error}",
                            crate::inference::model_file_label(_model_path)
                        );
                    }
                }
            } else {
                coreml_cache::remove(_model_path);
            }
        }
        None
    }

    fn finalize_cache(_cache: Self::CacheHandle, _model_path: &str) {
        #[cfg(any(target_os = "ios", target_os = "macos"))]
        coreml_cache::finalize(&_cache, _model_path);
    }

    fn invalidate_cache(_cache: Self::CacheHandle, _model_path: &str) {
        #[cfg(any(target_os = "ios", target_os = "macos"))]
        if let Err(cleanup_error) = coreml_cache::invalidate(&_cache) {
            log::warn!(
                "failed to invalidate CoreML cache for '{}' after session construction failed: {cleanup_error}",
                crate::inference::model_file_label(_model_path)
            );
        }
    }

    fn build_session(
        request: &SessionBuildRequest<'_, Self::Provider>,
        cache: Option<&Self::CacheHandle>,
    ) -> MlResult<Self::Session> {
        providers::build_session(request, cache.map(PathBuf::as_path)).map(OrtSession)
    }
}

#[derive(Debug)]
pub(crate) struct OrtSession(Session);

impl OrtSession {
    fn expects_f16(&self) -> bool {
        self.0
            .inputs()
            .first()
            .and_then(|input| match input.dtype() {
                ValueType::Tensor { ty, .. } => Some(*ty == TensorElementType::Float16),
                _ => None,
            })
            .unwrap_or(false)
    }

    fn run_inputs<'s, 'i, 'v: 'i, const N: usize>(
        &'s mut self,
        inputs: impl Into<SessionInputs<'i, 'v, N>>,
    ) -> SessionRunResult<SessionOutputs<'s>> {
        self.0.run(inputs).map_err(session_run_error_from_ort)
    }
}

impl BackendSession for OrtSession {
    fn run_f32(
        &mut self,
        input: &PreparedF32Input,
        input_shape: &[i64],
    ) -> SessionRunResult<(Vec<i64>, Vec<f32>)> {
        let outputs = if self.expects_f16() {
            let input_tensor =
                TensorRef::<half::f16>::from_array_view((input_shape, input.f16_data()))?;
            self.run_inputs(ort::inputs![input_tensor])?
        } else {
            let input_tensor = TensorRef::<f32>::from_array_view((input_shape, input.f32_data()))?;
            self.run_inputs(ort::inputs![input_tensor])?
        };

        if outputs.len() == 0 {
            return Err(MlError::Ort("missing first output tensor".to_string()).into());
        }
        let output = &outputs[0];

        if let Ok((tensor_shape, tensor_data)) = output.try_extract_tensor::<f32>() {
            let shape = tensor_shape.iter().copied().collect::<Vec<_>>();
            let data = tensor_data.to_vec();
            ensure_finite_f32(&data)?;
            Ok((shape, data))
        } else {
            let (tensor_shape, tensor_data) = output.try_extract_tensor::<half::f16>()?;
            let shape = tensor_shape.iter().copied().collect::<Vec<_>>();
            let mut data = vec![0.0; tensor_data.len()];
            tensor_data.convert_to_f32_slice(&mut data);
            ensure_finite_f32(&data)?;
            Ok((shape, data))
        }
    }

    fn with_prepared_float_output<T>(
        &mut self,
        input: &PreparedF32Input,
        input_shape: &[i64],
        consume: impl FnOnce(&[i64], BorrowedFloatTensor<'_>) -> MlResult<T>,
    ) -> SessionRunResult<T> {
        let outputs = if self.expects_f16() {
            let input_tensor =
                TensorRef::<half::f16>::from_array_view((input_shape, input.f16_data()))?;
            self.run_inputs(ort::inputs![input_tensor])?
        } else {
            let input_tensor = TensorRef::<f32>::from_array_view((input_shape, input.f32_data()))?;
            self.run_inputs(ort::inputs![input_tensor])?
        };

        if outputs.len() == 0 {
            return Err(MlError::Ort("missing first output tensor".to_string()).into());
        }
        let output = &outputs[0];
        if let Ok((tensor_shape, tensor_data)) = output.try_extract_tensor::<f32>() {
            ensure_finite_f32(tensor_data)?;
            consume(tensor_shape, BorrowedFloatTensor::F32(tensor_data)).map_err(Into::into)
        } else {
            let (tensor_shape, tensor_data) = output.try_extract_tensor::<half::f16>()?;
            ensure_finite_f16(tensor_data)?;
            consume(tensor_shape, BorrowedFloatTensor::F16(tensor_data)).map_err(Into::into)
        }
    }

    fn run_i32_f32(
        &mut self,
        input: &[i32],
        input_shape: &[i64],
    ) -> SessionRunResult<(Vec<i64>, Vec<f32>)> {
        let input_tensor = TensorRef::<i32>::from_array_view((input_shape, input))?;
        let outputs = self.run_inputs(ort::inputs![input_tensor])?;
        if outputs.len() == 0 {
            return Err(MlError::Ort("missing first output tensor".to_string()).into());
        }
        let output = &outputs[0];
        let (tensor_shape, tensor_data) = output.try_extract_tensor::<f32>()?;
        let shape = tensor_shape.iter().copied().collect::<Vec<_>>();
        let data = tensor_data.to_vec();
        ensure_finite_f32(&data)?;
        Ok((shape, data))
    }

    fn run_named_f32(
        &mut self,
        inputs: &[NamedInput<'_>],
    ) -> SessionRunResult<(Vec<i64>, Vec<f32>)> {
        let tensors: Result<Vec<_>, _> = inputs
            .iter()
            .map(|input| match input.data {
                NamedInputData::BoolScalar(value) => {
                    Tensor::from_array((input.shape.to_vec(), vec![value]))
                        .map(|tensor| (input.name, SessionInputValue::from(tensor)))
                }
                NamedInputData::F32(values) => TensorRef::from_array_view((input.shape, values))
                    .map(|tensor| (input.name, SessionInputValue::from(tensor))),
            })
            .collect();
        let tensors = tensors?;
        let outputs = self.0.run(tensors).map_err(session_run_error_from_ort)?;
        let (shape, values) = outputs[0].try_extract_tensor::<f32>()?;
        Ok((shape.to_vec(), values.to_vec()))
    }

    fn run_golden(
        &mut self,
        input_shape: &[i64],
        input: &PreparedGoldenInput,
    ) -> SessionRunResult<Vec<f32>> {
        let outputs = match input {
            PreparedGoldenInput::F32(data) => {
                if self.expects_f16() {
                    let input_tensor = Tensor::<half::f16>::from_array((
                        input_shape,
                        Vec::<half::f16>::from_f32_slice(data),
                    ))?;
                    self.run_inputs(ort::inputs![input_tensor])?
                } else {
                    let input_tensor =
                        TensorRef::<f32>::from_array_view((input_shape, data.as_slice()))?;
                    self.run_inputs(ort::inputs![input_tensor])?
                }
            }
            PreparedGoldenInput::I32(data) => {
                let input_tensor =
                    TensorRef::<i32>::from_array_view((input_shape, data.as_slice()))?;
                self.run_inputs(ort::inputs![input_tensor])?
            }
        };

        if outputs.len() == 0 {
            return Err(MlError::Ort("missing first output tensor".to_string()).into());
        }
        let output = &outputs[0];
        if let Ok((_, tensor_data)) = output.try_extract_tensor::<f32>() {
            Ok(tensor_data.to_vec())
        } else {
            let (_, tensor_data) = output.try_extract_tensor::<half::f16>()?;
            let mut data = vec![0.0; tensor_data.len()];
            tensor_data.convert_to_f32_slice(&mut data);
            Ok(data)
        }
    }

    fn static_input_shape(&self, file_name: &str) -> Result<Vec<i64>, String> {
        let input = self
            .0
            .inputs()
            .first()
            .ok_or_else(|| format!("{file_name}: model has no inputs"))?;
        let ValueType::Tensor { shape, .. } = input.dtype() else {
            return Err(format!("{file_name}: first input is not a tensor"));
        };
        if shape.iter().any(|&dim| dim <= 0) {
            return Err(format!(
                "{file_name}: input shape {shape:?} has dynamic dimensions; golden self-tests \
                 require static input shapes"
            ));
        }
        Ok(shape.to_vec())
    }
}

fn ensure_finite_f32(data: &[f32]) -> SessionRunResult<()> {
    if data.iter().copied().all(f32::is_finite) {
        return Ok(());
    }
    Err(SessionRunError::retryable(MlError::Ort(
        "model produced non-finite output values".to_string(),
    )))
}

fn ensure_finite_f16(data: &[half::f16]) -> SessionRunResult<()> {
    if data.iter().all(|value| value.is_finite()) {
        return Ok(());
    }
    Err(SessionRunError::retryable(MlError::Ort(
        "model produced non-finite output values".to_string(),
    )))
}

#[cfg(test)]
mod tests {
    use crate::{
        error::MlError,
        inference::{AccelerationValidation, ExecutionMode, InferenceBackend, ProviderUsage},
    };

    use super::{ExecutionProvider, OrtBackend, ensure_finite_f16, ensure_finite_f32};

    #[test]
    fn provider_capability_and_usage_rules_match_ort_contract() {
        assert!(!OrtBackend::uses_crash_canary(ExecutionProvider::CoreMl));
        assert!(OrtBackend::uses_crash_canary(ExecutionProvider::WebGpu));
        assert!(!OrtBackend::uses_crash_canary(ExecutionProvider::Xnnpack));
        assert!(!OrtBackend::uses_crash_canary(ExecutionProvider::Cpu));

        assert!(OrtBackend::requires_golden_self_test(
            ExecutionProvider::CoreMl
        ));
        assert!(OrtBackend::requires_golden_self_test(
            ExecutionProvider::WebGpu
        ));
        assert!(!OrtBackend::requires_golden_self_test(
            ExecutionProvider::Xnnpack
        ));
        assert!(!OrtBackend::requires_golden_self_test(
            ExecutionProvider::Cpu
        ));

        assert_eq!(
            OrtBackend::provider_usage(ExecutionProvider::CoreMl),
            ProviderUsage {
                coreml: true,
                webgpu: false,
            }
        );
        assert_eq!(
            OrtBackend::provider_usage(ExecutionProvider::WebGpu),
            ProviderUsage {
                coreml: false,
                webgpu: true,
            }
        );
        assert_eq!(
            OrtBackend::provider_usage(ExecutionProvider::Xnnpack),
            ProviderUsage::default()
        );
        assert_eq!(
            OrtBackend::provider_usage(ExecutionProvider::Cpu),
            ProviderUsage::default()
        );
    }

    #[test]
    fn cpu_only_mode_always_plans_only_cpu_provider() {
        for validation in [
            AccelerationValidation::GoldenRequired,
            AccelerationValidation::Unvalidated,
        ] {
            assert_eq!(
                OrtBackend::plan_providers(ExecutionMode::CpuOnly, "model.onnx", validation),
                vec![ExecutionProvider::Cpu]
            );
        }
    }

    #[test]
    fn backend_error_preserves_ort_variant() {
        assert_eq!(OrtBackend::CRASH_CANARY_LABEL, "WebGPU");
        let error = OrtBackend::backend_error("ort failure".to_string());
        assert!(matches!(error, MlError::Ort(ref message) if message == "ort failure"));
    }

    #[test]
    fn accepts_finite_model_outputs() {
        assert!(ensure_finite_f32(&[0.0, -1.5, f32::MAX]).is_ok());
        assert!(ensure_finite_f16(&[half::f16::from_f32(0.25)]).is_ok());
    }

    #[test]
    fn rejects_non_finite_model_outputs() {
        for bad in [f32::NAN, f32::INFINITY, f32::NEG_INFINITY] {
            let error = ensure_finite_f32(&[1.0, bad]).unwrap_err();
            assert!(error.to_string().contains("non-finite"));
            assert!(error.is_retryable());
        }
        let error = ensure_finite_f16(&[half::f16::NAN]).unwrap_err();
        assert!(error.to_string().contains("non-finite"));
        assert!(error.is_retryable());
    }
}
