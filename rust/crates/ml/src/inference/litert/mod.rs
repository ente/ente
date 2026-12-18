#[cfg(any(target_os = "android", all(test, unix)))]
mod chunks;
mod ffi;

use std::{
    fmt::Write as _,
    path::{Path, PathBuf},
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, Ordering},
    },
};

use half::prelude::HalfFloatVecExt;

use crate::{
    error::{MlError, MlResult},
    inference::{
        BackendSession, BorrowedFloatTensor, ExecutionMode, GpuPrecision, InferenceBackend,
        NamedInput, NamedInputData, PreflightCheck, PreparedF32Input, ProviderUsage,
        SessionBuildRequest, SessionRunError, SessionRunResult, canary::CrashCanaryConfig,
        golden_test::PreparedGoldenInput, tensor::transpose_nchw_to_nhwc_f32,
    },
};

use ffi::{
    CompilationOptions, CompiledModel, ElementType, EnvOption, Environment, HardwareAccelerators,
    LiteRtError, LiteRtLayout, LiteRtLibrary, LiteRtRankedTensorType, Model, TensorBuffer,
    TensorSpec,
};

const ENV_OPTION_COMPILER_CACHE_DIR: i32 = 18;
const ENV_OPTION_MIN_LOGGER_SEVERITY: i32 = 25;
const PRECISION_FP16: i64 = 1;
const PRECISION_FP32: i64 = 2;
const GPU_PRIORITY_LOW: i64 = 1;
const GPU_WAIT_TYPE_PASSIVE: i64 = 1;
const LITERT_SIGNATURE_INDEX: usize = 0;

pub(super) const LITERT_GPU_CANARY: CrashCanaryConfig = CrashCanaryConfig {
    file_prefix: ".ente-litert-gpu-canary-v1.",
    label: "LiteRT GPU",
    check_legacy_subdirs: false,
};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum LiteRtProvider {
    Gpu,
    Cpu,
}

impl LiteRtProvider {
    fn label(self) -> Option<&'static str> {
        match self {
            Self::Gpu => Some("LiteRT GPU"),
            Self::Cpu => None,
        }
    }
}

static LITERT_GPU_ENABLED: AtomicBool = AtomicBool::new(cfg!(target_os = "android"));

#[cfg(test)]
pub(crate) fn set_gpu_enabled(enabled: bool) {
    LITERT_GPU_ENABLED.store(enabled, Ordering::Relaxed);
}

fn is_gpu_enabled() -> bool {
    LITERT_GPU_ENABLED.load(Ordering::Relaxed)
}

static GPU_PROGRAM_CACHE_DIR: Mutex<Option<PathBuf>> = Mutex::new(None);

pub(crate) fn set_library_path(path: PathBuf) {
    ffi::set_library_path(path);
}

pub(crate) fn set_gpu_program_cache_dir(dir: PathBuf) {
    let mut cache = GPU_PROGRAM_CACHE_DIR
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    if cache.as_ref() == Some(&dir) {
        return;
    }
    #[cfg(target_os = "android")]
    remove_legacy_gpu_cache(&dir);
    *cache = Some(dir);
}

#[cfg(any(target_os = "android", test))]
fn remove_legacy_gpu_cache(dir: &Path) {
    if let Err(error) = std::fs::remove_dir_all(dir.join("chunks"))
        && error.kind() != std::io::ErrorKind::NotFound
    {
        log::warn!("could not remove legacy LiteRT chunk cache: {error}");
    }
    for name in [
        "yolov5s_face_640_640_rawhead-fp32_mldrift_program_cache.bin",
        "mobileclip_s2_image_static_fp16w-fp16_mldrift_program_cache.bin",
    ] {
        if let Err(error) = std::fs::remove_file(dir.join(name))
            && error.kind() != std::io::ErrorKind::NotFound
        {
            log::warn!("could not remove legacy LiteRT program {name}: {error}");
        }
    }
}

#[derive(Debug, PartialEq, Eq)]
struct GpuProgramCache {
    dir: String,
    key: String,
}

fn gpu_program_cache(model_stem: &str, precision: GpuPrecision) -> Option<GpuProgramCache> {
    let dir = GPU_PROGRAM_CACHE_DIR
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner)
        .clone()?;
    if let Err(error) = std::fs::create_dir_all(&dir) {
        log::warn!(
            "LiteRT GPU program cache disabled ({}): {error}",
            dir.display()
        );
        return None;
    }
    let precision = match precision {
        GpuPrecision::Fp16 => "fp16",
        GpuPrecision::Fp32 => "fp32",
    };
    Some(GpuProgramCache {
        dir: dir.to_str()?.to_string(),
        key: format!("{model_stem}-{precision}"),
    })
}

fn shared_environment() -> Result<Arc<Environment>, LiteRtError> {
    static ENVIRONMENT: Mutex<Option<Arc<Environment>>> = Mutex::new(None);
    let mut guard = ENVIRONMENT
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    if let Some(env) = guard.as_ref() {
        return Ok(Arc::clone(env));
    }
    let library = LiteRtLibrary::load_default()?;
    let mut env_options = vec![EnvOption::Int {
        tag: ENV_OPTION_MIN_LOGGER_SEVERITY,
        value: 2,
    }];
    if let Ok(cache_dir) = std::env::var("LITERT_COMPILER_CACHE_DIR")
        && !cache_dir.is_empty()
    {
        env_options.push(EnvOption::String {
            tag: ENV_OPTION_COMPILER_CACHE_DIR,
            value: cache_dir,
        });
    }
    let env = Arc::new(Environment::create(library, &env_options)?);
    if let (Ok(abi), Ok(fp16)) = (env.runtime_abi_version(), env.supports_fp16()) {
        log::info!("initialized LiteRT environment (abi={abi}, fp16={fp16})");
    }
    *guard = Some(Arc::clone(&env));
    Ok(env)
}

#[derive(Debug)]
pub(crate) struct LiteRtBackend;

impl InferenceBackend for LiteRtBackend {
    type Provider = LiteRtProvider;
    type Session = LiteRtSession;
    type CacheHandle = ();

    const SESSION_KIND: &'static str = "LiteRT";

    fn plan_providers(mode: ExecutionMode) -> Vec<Self::Provider> {
        match mode {
            ExecutionMode::PlatformDefault | ExecutionMode::GpuPreferred => {
                let mut providers = Vec::new();
                if is_gpu_enabled() {
                    providers.push(LiteRtProvider::Gpu);
                }
                providers.push(LiteRtProvider::Cpu);
                providers
            }
            ExecutionMode::CpuOnly => vec![LiteRtProvider::Cpu],
        }
    }

    fn provider_label(provider: Self::Provider) -> Option<&'static str> {
        provider.label()
    }

    fn provider_usage(_provider: Self::Provider) -> ProviderUsage {
        ProviderUsage {
            litert: true,
            ..ProviderUsage::default()
        }
    }

    fn crash_canary(provider: Self::Provider) -> Option<CrashCanaryConfig> {
        (provider == LiteRtProvider::Gpu).then_some(LITERT_GPU_CANARY)
    }

    fn requires_golden_self_test(provider: Self::Provider) -> bool {
        provider == LiteRtProvider::Gpu
    }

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
        _cache: Option<&Self::CacheHandle>,
    ) -> MlResult<Self::Session> {
        build_session(request)
    }
}

fn map_build_error(model_path: &str, error: LiteRtError) -> MlError {
    if error.is_invalid_flatbuffer() {
        MlError::CorruptModel(model_path.to_string())
    } else {
        MlError::Runtime(error.to_string())
    }
}

fn map_run_error(error: LiteRtError) -> SessionRunError {
    if error.is_retryable_status() {
        SessionRunError::retryable(MlError::Runtime(error.to_string()))
    } else {
        SessionRunError::Terminal(MlError::Runtime(error.to_string()))
    }
}

fn encode_toml_key(out: &mut String, key: &str) -> Result<(), String> {
    if key.is_empty()
        || key
            .chars()
            .any(|ch| ch.is_whitespace() || ch == '=' || ch == '#' || ch == '\0')
    {
        return Err(format!("invalid LiteRT option key '{key}'"));
    }
    out.push_str(key);
    Ok(())
}

fn push_toml_bool(out: &mut String, key: &str, value: bool) -> Result<(), String> {
    encode_toml_key(out, key)?;
    let _ = writeln!(out, " = {value}");
    Ok(())
}

fn push_toml_int(out: &mut String, key: &str, value: i64) -> Result<(), String> {
    encode_toml_key(out, key)?;
    let _ = writeln!(out, " = {value}");
    Ok(())
}

fn push_toml_string(out: &mut String, key: &str, value: &str) -> Result<(), String> {
    if value
        .chars()
        .any(|ch| ch == '"' || ch == '\n' || ch == '\r' || ch == '\0')
    {
        return Err(format!("invalid LiteRT string option value for '{key}'"));
    }
    encode_toml_key(out, key)?;
    let _ = writeln!(out, " = \"{value}\"");
    Ok(())
}

fn build_cpu_options_toml(num_threads: i64) -> Result<String, String> {
    let mut toml = String::new();
    push_toml_string(&mut toml, "kernel_mode", "delegate")?;
    push_toml_int(&mut toml, "num_threads", num_threads)?;
    Ok(toml)
}

fn build_gpu_options_toml(
    precision: GpuPrecision,
    cache: Option<&GpuProgramCache>,
    chunked: bool,
) -> Result<String, String> {
    let mut toml = String::new();
    push_toml_int(&mut toml, "backend", 0)?;
    push_toml_int(
        &mut toml,
        "precision",
        match precision {
            GpuPrecision::Fp16 => PRECISION_FP16,
            GpuPrecision::Fp32 => PRECISION_FP32,
        },
    )?;
    if chunked {
        push_toml_int(&mut toml, "wait_type", GPU_WAIT_TYPE_PASSIVE)?;
    } else {
        push_toml_bool(&mut toml, "hint_waiting_for_completion", true)?;
    }
    push_toml_int(&mut toml, "priority", GPU_PRIORITY_LOW)?;
    if let Some(cache) = cache {
        push_toml_string(&mut toml, "serialization_dir", &cache.dir)?;
        push_toml_string(&mut toml, "model_cache_key", &cache.key)?;
        push_toml_bool(&mut toml, "serialize_program_cache", true)?;
    }
    Ok(toml)
}

fn build_session(request: &SessionBuildRequest<'_, LiteRtProvider>) -> MlResult<LiteRtSession> {
    #[cfg(any(target_os = "android", all(test, unix)))]
    if request.provider == LiteRtProvider::Gpu
        && let Some(plan) = chunks::plan(request.model_path)
    {
        return chunks::build(request, plan);
    }
    let env = shared_environment().map_err(|error| map_build_error(request.model_path, error))?;
    let model = Model::from_file(env, request.model_path)
        .map_err(|error| map_build_error(request.model_path, error))?;
    let (compiled, inputs, outputs) = compile(request, model, None)?;
    LiteRtSession::from_compiled(compiled, inputs, outputs)
}

fn compile(
    request: &SessionBuildRequest<'_, LiteRtProvider>,
    model: Model,
    stage_key: Option<&str>,
) -> MlResult<(CompiledModel, Vec<TensorSpec>, Vec<TensorSpec>)> {
    let library = LiteRtLibrary::load_default().map_err(|e| MlError::Runtime(e.to_string()))?;
    let (inputs, outputs) = model
        .io_specs()
        .map_err(|error| map_build_error(request.model_path, error))?;
    if inputs.is_empty() {
        return Err(MlError::Runtime(format!(
            "LiteRT model '{}' defines no input tensors",
            request.model_path
        )));
    }
    if outputs.is_empty() {
        return Err(MlError::Runtime(format!(
            "LiteRT model '{}' defines no output tensors",
            request.model_path
        )));
    }

    let mut options =
        CompilationOptions::create(library).map_err(|e| MlError::Runtime(e.to_string()))?;
    match request.provider {
        LiteRtProvider::Gpu => {
            options
                .set_hardware_accelerators(HardwareAccelerators::GPU)
                .map_err(|e| MlError::Runtime(e.to_string()))?;
            let precision = request
                .gpu_options
                .map(|options| options.precision)
                .unwrap_or_default();
            let cache_stem =
                stage_key.or_else(|| Path::new(request.model_path).file_stem()?.to_str());
            let cache = cache_stem.and_then(|stem| gpu_program_cache(stem, precision));
            let gpu_toml = build_gpu_options_toml(precision, cache.as_ref(), stage_key.is_some())
                .map_err(MlError::Runtime)?;
            options
                .add_opaque_toml("gpu_options", &gpu_toml)
                .map_err(|e| MlError::Runtime(e.to_string()))?;
        }
        LiteRtProvider::Cpu => {
            options
                .set_hardware_accelerators(HardwareAccelerators::CPU)
                .map_err(|e| MlError::Runtime(e.to_string()))?;
            let cpu_toml = build_cpu_options_toml(1).map_err(MlError::Runtime)?;
            options
                .add_opaque_toml("cpu_options", &cpu_toml)
                .map_err(|e| MlError::Runtime(e.to_string()))?;
        }
    }

    let compiled = CompiledModel::create(model, Some(&options))
        .map_err(|error| map_build_error(request.model_path, error))?;

    if request.provider == LiteRtProvider::Gpu {
        let fully_accelerated = compiled
            .is_fully_accelerated()
            .map_err(|e| MlError::Runtime(e.to_string()))?;
        let non_cpu_fully_accelerated = compiled
            .is_non_cpu_fully_accelerated()
            .map_err(|e| MlError::Runtime(e.to_string()))?;
        if !fully_accelerated || !non_cpu_fully_accelerated {
            return Err(MlError::Runtime(
                "LiteRT GPU compilation did not fully accelerate the model".to_string(),
            ));
        }
    }

    Ok((compiled, inputs, outputs))
}

#[derive(Debug)]
enum Execution {
    Single(CompiledModel),
    #[cfg(any(target_os = "android", all(test, unix)))]
    Chunks(chunks::Chain),
}

impl Execution {
    fn single(&mut self) -> Result<&mut CompiledModel, LiteRtError> {
        match self {
            Self::Single(compiled) => Ok(compiled),
            #[cfg(any(target_os = "android", all(test, unix)))]
            Self::Chunks(_) => Err(LiteRtError::InvalidInput(
                "Cannot resize a chunked LiteRT model".into(),
            )),
        }
    }
}

#[derive(Debug)]
pub(crate) struct LiteRtSession {
    execution: Execution,
    inputs: Vec<TensorSpec>,
    outputs: Vec<TensorSpec>,
    active_input_dims: Option<Vec<Vec<i32>>>,
    input_buffers: Vec<TensorBuffer>,
    output_buffers: Vec<TensorBuffer>,
    output_dims: Vec<Vec<i64>>,
}

impl LiteRtSession {
    fn from_compiled(
        compiled: CompiledModel,
        inputs: Vec<TensorSpec>,
        outputs: Vec<TensorSpec>,
    ) -> MlResult<Self> {
        let mut session = Self {
            execution: Execution::Single(compiled),
            inputs,
            outputs,
            active_input_dims: None,
            input_buffers: Vec::new(),
            output_buffers: Vec::new(),
            output_dims: Vec::new(),
        };
        let compiled = session
            .execution
            .single()
            .map_err(|error| MlError::Runtime(error.to_string()))?;
        let static_dims: Option<Vec<Vec<i32>>> = session
            .inputs
            .iter()
            .enumerate()
            .map(|(index, spec)| {
                let dims = compiled
                    .input_tensor_layout(LITERT_SIGNATURE_INDEX, index)
                    .map(|layout| layout.dims())
                    .unwrap_or_else(|_| spec.dims.clone());
                if dims.iter().all(|&dim| dim > 0) {
                    dims.into_iter()
                        .map(|dim| i32::try_from(dim).ok())
                        .collect::<Option<Vec<i32>>>()
                } else {
                    None
                }
            })
            .collect();
        if let Some(dims) = static_dims {
            session
                .allocate_buffers(&dims, false)
                .map_err(|error| MlError::Runtime(error.to_string()))?;
        }
        Ok(session)
    }

    fn allocate_buffers(
        &mut self,
        input_dims: &[Vec<i32>],
        update_allocation: bool,
    ) -> Result<(), LiteRtError> {
        let compiled = self.execution.single()?;
        let mut next_inputs = Vec::with_capacity(self.inputs.len());
        for (index, (spec, dims)) in self.inputs.iter().zip(input_dims.iter()).enumerate() {
            let layout = LiteRtLayout::from_dims(dims)?;
            let tensor_type = LiteRtRankedTensorType {
                element_type: spec.element_type.to_raw(),
                layout,
            };
            let buffer =
                compiled.create_input_buffer(LITERT_SIGNATURE_INDEX, index, &tensor_type)?;
            next_inputs.push(buffer);
        }

        let output_layouts = compiled.output_tensor_layouts(
            LITERT_SIGNATURE_INDEX,
            self.outputs.len(),
            update_allocation,
        )?;

        let mut next_outputs = Vec::with_capacity(self.outputs.len());
        let mut next_output_dims = Vec::with_capacity(self.outputs.len());
        for (index, (spec, layout)) in self.outputs.iter().zip(output_layouts.iter()).enumerate() {
            let tensor_type = LiteRtRankedTensorType {
                element_type: spec.element_type.to_raw(),
                layout: *layout,
            };
            let buffer =
                compiled.create_output_buffer(LITERT_SIGNATURE_INDEX, index, &tensor_type)?;
            next_output_dims.push(layout.dims());
            next_outputs.push(buffer);
        }

        self.input_buffers = next_inputs;
        self.output_buffers = next_outputs;
        self.output_dims = next_output_dims;
        self.active_input_dims = Some(input_dims.to_vec());
        Ok(())
    }

    fn ensure_input_dims(&mut self, desired_dims: &[Vec<i32>]) -> SessionRunResult<()> {
        if self.active_input_dims.as_deref() == Some(desired_dims) {
            return Ok(());
        }
        if desired_dims.len() != self.inputs.len() {
            return Err(SessionRunError::Terminal(MlError::Runtime(format!(
                "expected {} LiteRT input tensor(s), got {}",
                self.inputs.len(),
                desired_dims.len()
            ))));
        }

        let compiled = self.execution.single().map_err(map_run_error)?;

        // A resize or reallocation that fails partway leaves the compiled model
        // and the buffers out of step. Forget the cached dims until this call
        // succeeds, so a later run for the old dims resizes again instead of
        // running with stale buffers.
        let previously_allocated = self.active_input_dims.take().is_some();

        let current_dims = (0..self.inputs.len())
            .map(|index| {
                compiled
                    .input_tensor_layout(LITERT_SIGNATURE_INDEX, index)
                    .map(|layout| layout.dims())
                    .map_err(map_run_error)
            })
            .collect::<Result<Vec<_>, _>>()?;

        let mut resized = false;
        for (index, (desired, current)) in desired_dims.iter().zip(current_dims.iter()).enumerate()
        {
            let desired_i64: Vec<i64> = desired.iter().copied().map(i64::from).collect();
            if desired_i64 != *current {
                compiled
                    .resize_input_tensor(LITERT_SIGNATURE_INDEX, index, desired)
                    .map_err(map_run_error)?;
                resized = true;
            }
        }

        // After a failed attempt the compiled model may already have these dims
        // without an updated allocation, so update it even when nothing was
        // resized in this call.
        self.allocate_buffers(desired_dims, resized || !previously_allocated)
            .map_err(map_run_error)
    }

    fn adapt_input_shape(
        spec: &TensorSpec,
        caller_shape: &[i64],
    ) -> SessionRunResult<(Vec<i32>, Option<[usize; 4]>)> {
        let mut target_shape = caller_shape.to_vec();
        let mut nchw_dims = None;
        if let Some([n, c, h, w]) = detect_nchw_to_nhwc(caller_shape, &spec.dims) {
            target_shape = vec![n as i64, h as i64, w as i64, c as i64];
            nchw_dims = Some([n, c, h, w]);
        }
        let dims = to_i32_dims(&target_shape)?;
        Ok((dims, nchw_dims))
    }

    fn write_prepared_f32_input(
        &mut self,
        index: usize,
        input: &PreparedF32Input,
        nchw_dims: Option<[usize; 4]>,
    ) -> SessionRunResult<()> {
        let element_type = self.inputs[index].element_type;
        let bytes = match (element_type, nchw_dims) {
            (ElementType::Float32, None) => {
                return self.input_buffers[index]
                    .write_f32(input.f32_data())
                    .map_err(map_run_error);
            }
            (ElementType::Float32, Some([n, c, h, w])) => {
                let transposed = input.nchw_to_nhwc_f32(n, c, h, w).ok_or_else(|| {
                    SessionRunError::Terminal(MlError::Preprocess(
                        "input tensor length does not match shape for NCHW to NHWC adaptation"
                            .to_string(),
                    ))
                })?;
                encode_f32(transposed)
            }
            (ElementType::Float16, None) => encode_f16(input.f16_data()),
            (ElementType::Float16, Some([n, c, h, w])) => {
                let transposed = input.nchw_to_nhwc_f16(n, c, h, w).ok_or_else(|| {
                    SessionRunError::Terminal(MlError::Preprocess(
                        "input tensor length does not match shape for NCHW to NHWC adaptation"
                            .to_string(),
                    ))
                })?;
                encode_f16(transposed)
            }
            (other, _) => {
                return Err(SessionRunError::Terminal(MlError::Runtime(format!(
                    "unsupported LiteRT float input element type {other:?}"
                ))));
            }
        };
        self.input_buffers[index]
            .write_bytes(&bytes)
            .map_err(map_run_error)
    }

    fn extract_first_f32_output(&self) -> SessionRunResult<(Vec<i64>, Vec<f32>)> {
        let output_buffer = &self.output_buffers[0];
        let element_type = output_buffer
            .tensor_type()
            .map_err(map_run_error)
            .map(|tensor_type| ElementType::from_raw(tensor_type.element_type))?;
        let shape = self.output_dims[0].clone();
        let bytes = output_buffer.read_bytes().map_err(map_run_error)?;
        let data = decode_float_bytes_to_f32(element_type, &bytes)?;
        ensure_finite_f32(&data)?;
        Ok((shape, data))
    }

    fn invoke(&mut self) -> SessionRunResult<()> {
        match &mut self.execution {
            Execution::Single(compiled) => compiled
                .run(
                    LITERT_SIGNATURE_INDEX,
                    &self.input_buffers,
                    &mut self.output_buffers,
                )
                .map_err(map_run_error),
            #[cfg(any(target_os = "android", all(test, unix)))]
            Execution::Chunks(chain) => chain
                .run(&self.input_buffers[0], &mut self.output_buffers[0])
                .map_err(|error| SessionRunError::retryable(MlError::Runtime(error.to_string()))),
        }
    }

    fn run_prepared(
        &mut self,
        input: &PreparedF32Input,
        input_shape: &[i64],
    ) -> SessionRunResult<()> {
        if self.inputs.len() != 1 {
            return Err(SessionRunError::Terminal(MlError::Runtime(format!(
                "expected 1 LiteRT input tensor, model defines {}",
                self.inputs.len()
            ))));
        }
        let (dims, nchw_dims) = Self::adapt_input_shape(&self.inputs[0], input_shape)?;
        self.ensure_input_dims(&[dims])?;
        self.write_prepared_f32_input(0, input, nchw_dims)?;
        self.invoke()
    }
}

#[derive(Clone, Copy)]
struct MatchedNamedInput<'a> {
    named: &'a NamedInput<'a>,
    nchw_dims: Option<[usize; 4]>,
}

impl BackendSession for LiteRtSession {
    fn run_f32(
        &mut self,
        input: &PreparedF32Input,
        input_shape: &[i64],
    ) -> SessionRunResult<(Vec<i64>, Vec<f32>)> {
        self.run_prepared(input, input_shape)?;
        self.extract_first_f32_output()
    }

    fn with_prepared_float_output<T>(
        &mut self,
        input: &PreparedF32Input,
        input_shape: &[i64],
        consume: impl FnOnce(&[i64], BorrowedFloatTensor<'_>) -> MlResult<T>,
    ) -> SessionRunResult<T> {
        self.run_prepared(input, input_shape)?;
        let output_buffer = &self.output_buffers[0];
        let element_type = output_buffer
            .tensor_type()
            .map_err(map_run_error)
            .map(|tensor_type| ElementType::from_raw(tensor_type.element_type))?;
        let shape = self.output_dims[0].clone();

        match element_type {
            ElementType::Float32 => output_buffer
                .with_locked_f32(|values| {
                    ensure_finite_f32(&values)?;
                    consume(&shape, BorrowedFloatTensor::F32(&values)).map_err(Into::into)
                })
                .map_err(map_run_error)?,
            ElementType::Float16 => output_buffer
                .with_locked_f16(|values| {
                    ensure_finite_f16(&values)?;
                    consume(&shape, BorrowedFloatTensor::F16(&values)).map_err(Into::into)
                })
                .map_err(map_run_error)?,
            other => Err(SessionRunError::Terminal(MlError::Runtime(format!(
                "unsupported LiteRT float output element type {other:?}"
            )))),
        }
    }

    fn run_i32_f32(
        &mut self,
        input: &[i32],
        input_shape: &[i64],
    ) -> SessionRunResult<(Vec<i64>, Vec<f32>)> {
        if self.inputs.len() != 1 {
            return Err(SessionRunError::Terminal(MlError::Runtime(format!(
                "expected 1 LiteRT input tensor, model defines {}",
                self.inputs.len()
            ))));
        }
        let dims = to_i32_dims(input_shape)?;
        self.ensure_input_dims(&[dims])?;
        let bytes = encode_i32_for_element(self.inputs[0].element_type, input)?;
        self.input_buffers[0]
            .write_bytes(&bytes)
            .map_err(map_run_error)?;
        self.invoke()?;
        self.extract_first_f32_output()
    }

    fn run_named_f32(
        &mut self,
        inputs: &[NamedInput<'_>],
    ) -> SessionRunResult<(Vec<i64>, Vec<f32>)> {
        if inputs.len() != self.inputs.len() {
            return Err(SessionRunError::Terminal(MlError::Runtime(format!(
                "expected {} LiteRT named input(s), got {}",
                self.inputs.len(),
                inputs.len()
            ))));
        }

        let mut desired_dims = vec![Vec::new(); self.inputs.len()];
        let mut matched_inputs: Vec<Option<MatchedNamedInput<'_>>> = vec![None; self.inputs.len()];

        for named in inputs {
            let slot = self
                .inputs
                .iter()
                .position(|spec| spec.name == named.name)
                .ok_or_else(|| {
                    SessionRunError::Terminal(MlError::Runtime(format!(
                        "unexpected LiteRT input name '{}'",
                        named.name
                    )))
                })?;
            if matched_inputs[slot].is_some() {
                return Err(SessionRunError::Terminal(MlError::Runtime(format!(
                    "duplicate LiteRT input '{}'",
                    named.name
                ))));
            }
            let (dims, nchw_dims) = match named.data {
                NamedInputData::F32(_) => Self::adapt_input_shape(&self.inputs[slot], named.shape)?,
                NamedInputData::BoolScalar(_) => (to_i32_dims(named.shape)?, None),
            };
            desired_dims[slot] = dims;
            matched_inputs[slot] = Some(MatchedNamedInput { named, nchw_dims });
        }

        self.ensure_input_dims(&desired_dims)?;

        for (slot, matched) in matched_inputs.into_iter().enumerate() {
            let MatchedNamedInput { named, nchw_dims } = matched.ok_or_else(|| {
                SessionRunError::Terminal(MlError::Runtime(format!(
                    "missing LiteRT input '{}'",
                    self.inputs[slot].name
                )))
            })?;
            let bytes = match named.data {
                NamedInputData::BoolScalar(value) => {
                    encode_bool_for_element(self.inputs[slot].element_type, value)?
                }
                NamedInputData::F32(values) => {
                    encode_named_f32(self.inputs[slot].element_type, values, nchw_dims)?
                }
            };
            self.input_buffers[slot]
                .write_bytes(&bytes)
                .map_err(map_run_error)?;
        }

        self.invoke()?;
        self.extract_first_f32_output()
    }

    fn run_golden(
        &mut self,
        input_shape: &[i64],
        input: &PreparedGoldenInput,
    ) -> SessionRunResult<Vec<f32>> {
        if self.inputs.len() != 1 {
            return Err(SessionRunError::Terminal(MlError::Runtime(format!(
                "expected 1 LiteRT input tensor, model defines {}",
                self.inputs.len()
            ))));
        }
        let dims = to_i32_dims(input_shape)?;
        self.ensure_input_dims(&[dims])?;
        let element_type = self.inputs[0].element_type;
        let bytes = match input {
            PreparedGoldenInput::F32(values) => encode_named_f32(element_type, values, None)?,
            PreparedGoldenInput::I32(values) => encode_i32_for_element(element_type, values)?,
        };
        self.input_buffers[0]
            .write_bytes(&bytes)
            .map_err(map_run_error)?;
        self.invoke()?;

        let output_buffer = &self.output_buffers[0];
        let out_element = output_buffer
            .tensor_type()
            .map_err(map_run_error)
            .map(|tensor_type| ElementType::from_raw(tensor_type.element_type))?;
        let bytes = output_buffer.read_bytes().map_err(map_run_error)?;
        decode_float_bytes_to_f32(out_element, &bytes)
    }

    fn static_input_shape(&self, file_name: &str) -> Result<Vec<i64>, String> {
        let input = self
            .inputs
            .first()
            .ok_or_else(|| format!("{file_name}: model has no inputs"))?;
        if input.dims.iter().any(|&dim| dim <= 0) {
            return Err(format!(
                "{file_name}: input shape {:?} has dynamic dimensions; golden self-tests \
                 require static input shapes",
                input.dims
            ));
        }
        Ok(input.dims.clone())
    }
}

fn dims_compatible(model_dim: i64, actual_dim: i64) -> bool {
    model_dim < 0 || model_dim == actual_dim
}

fn detect_nchw_to_nhwc(caller_shape: &[i64], model_dims: &[i64]) -> Option<[usize; 4]> {
    let [n, c, h, w] = caller_shape else {
        return None;
    };
    let [mn, mh, mw, mc] = model_dims else {
        return None;
    };
    if *c <= 0 || *c > 4 || *h <= 0 || *w <= 0 || *n <= 0 {
        return None;
    }
    let matches_as_is = dims_compatible(*mn, *n)
        && dims_compatible(*mh, *c)
        && dims_compatible(*mw, *h)
        && dims_compatible(*mc, *w);
    let matches_transposed = dims_compatible(*mn, *n)
        && dims_compatible(*mh, *h)
        && dims_compatible(*mw, *w)
        && dims_compatible(*mc, *c);
    // Transpose only when the model's dims rule out the caller's own layout.
    // When both layouts fit, such as [1, 3, 3, 3], the shape cannot tell them
    // apart, so leave the input as it is.
    if !matches_transposed || matches_as_is {
        return None;
    }
    Some([
        usize::try_from(*n).ok()?,
        usize::try_from(*c).ok()?,
        usize::try_from(*h).ok()?,
        usize::try_from(*w).ok()?,
    ])
}

fn to_i32_dims(shape: &[i64]) -> SessionRunResult<Vec<i32>> {
    shape
        .iter()
        .copied()
        .map(|dim| {
            i32::try_from(dim).map_err(|_| {
                SessionRunError::Terminal(MlError::InvalidRequest(format!(
                    "tensor dimension {dim} overflows i32"
                )))
            })
        })
        .collect()
}

fn encode_f32(values: &[f32]) -> Vec<u8> {
    let mut bytes = Vec::with_capacity(std::mem::size_of_val(values));
    for &value in values {
        bytes.extend_from_slice(&value.to_le_bytes());
    }
    bytes
}

fn encode_f16(values: &[half::f16]) -> Vec<u8> {
    let mut bytes = Vec::with_capacity(std::mem::size_of_val(values));
    for &value in values {
        bytes.extend_from_slice(&value.to_bits().to_le_bytes());
    }
    bytes
}

fn encode_named_f32(
    element_type: ElementType,
    values: &[f32],
    nchw_dims: Option<[usize; 4]>,
) -> SessionRunResult<Vec<u8>> {
    let adapted;
    let source = if let Some([n, c, h, w]) = nchw_dims {
        adapted = transpose_nchw_to_nhwc_f32(values, n, c, h, w).ok_or_else(|| {
            SessionRunError::Terminal(MlError::Preprocess(
                "named input tensor length does not match NCHW shape".to_string(),
            ))
        })?;
        adapted.as_slice()
    } else {
        values
    };
    match element_type {
        ElementType::Float32 => Ok(encode_f32(source)),
        ElementType::Float16 => Ok(encode_f16(&Vec::<half::f16>::from_f32_slice(source))),
        other => Err(SessionRunError::Terminal(MlError::Runtime(format!(
            "unsupported LiteRT float input element type {other:?}"
        )))),
    }
}

fn encode_i32_for_element(element_type: ElementType, values: &[i32]) -> SessionRunResult<Vec<u8>> {
    match element_type {
        ElementType::Int32 => {
            let mut bytes = Vec::with_capacity(std::mem::size_of_val(values));
            for &value in values {
                bytes.extend_from_slice(&value.to_le_bytes());
            }
            Ok(bytes)
        }
        ElementType::Int64 => {
            let mut bytes = Vec::with_capacity(values.len() * size_of::<i64>());
            for &value in values {
                bytes.extend_from_slice(&i64::from(value).to_le_bytes());
            }
            Ok(bytes)
        }
        other => Err(SessionRunError::Terminal(MlError::Runtime(format!(
            "unsupported LiteRT integer input element type {other:?}"
        )))),
    }
}

fn encode_bool_for_element(element_type: ElementType, value: bool) -> SessionRunResult<Vec<u8>> {
    match element_type {
        ElementType::Bool => Ok(vec![u8::from(value)]),
        other => Err(SessionRunError::Terminal(MlError::Runtime(format!(
            "unsupported LiteRT boolean input element type {other:?}"
        )))),
    }
}

fn decode_f32(bytes: &[u8]) -> SessionRunResult<Vec<f32>> {
    if !bytes.len().is_multiple_of(size_of::<f32>()) {
        return Err(SessionRunError::Terminal(MlError::Runtime(format!(
            "LiteRT f32 output byte length {} is not a multiple of 4",
            bytes.len()
        ))));
    }
    let (chunks, _) = bytes.as_chunks::<4>();
    let mut out = Vec::with_capacity(chunks.len());
    for chunk in chunks {
        out.push(f32::from_le_bytes(*chunk));
    }
    Ok(out)
}

fn decode_f16(bytes: &[u8]) -> SessionRunResult<Vec<half::f16>> {
    if !bytes.len().is_multiple_of(size_of::<half::f16>()) {
        return Err(SessionRunError::Terminal(MlError::Runtime(format!(
            "LiteRT f16 output byte length {} is not a multiple of 2",
            bytes.len()
        ))));
    }
    let (chunks, _) = bytes.as_chunks::<2>();
    let mut out = Vec::with_capacity(chunks.len());
    for chunk in chunks {
        out.push(half::f16::from_bits(u16::from_le_bytes(*chunk)));
    }
    Ok(out)
}

fn decode_float_bytes_to_f32(
    element_type: ElementType,
    bytes: &[u8],
) -> SessionRunResult<Vec<f32>> {
    match element_type {
        ElementType::Float32 => decode_f32(bytes),
        ElementType::Float16 => Ok(decode_f16(bytes)?
            .into_iter()
            .map(half::f16::to_f32)
            .collect()),
        other => Err(SessionRunError::Terminal(MlError::Runtime(format!(
            "unsupported LiteRT float output element type {other:?}"
        )))),
    }
}

fn ensure_finite_f32(data: &[f32]) -> SessionRunResult<()> {
    if data.iter().copied().all(f32::is_finite) {
        return Ok(());
    }
    Err(SessionRunError::retryable(MlError::Runtime(
        "model produced non-finite output values".to_string(),
    )))
}

fn ensure_finite_f16(data: &[half::f16]) -> SessionRunResult<()> {
    if data.iter().all(|value| value.is_finite()) {
        return Ok(());
    }
    Err(SessionRunError::retryable(MlError::Runtime(
        "model produced non-finite output values".to_string(),
    )))
}

#[cfg(test)]
mod tests {
    use super::{
        GpuProgramCache, LITERT_GPU_CANARY, LiteRtBackend, LiteRtProvider, build_cpu_options_toml,
        build_gpu_options_toml, detect_nchw_to_nhwc, push_toml_string, set_gpu_enabled,
    };
    use crate::inference::{ExecutionMode, GpuPrecision, InferenceBackend};

    #[cfg(unix)]
    #[test]
    fn rejected_chunk_resize_preserves_the_original_shape() {
        let mut session = super::LiteRtSession {
            execution: super::Execution::Chunks(super::chunks::Chain::default()),
            inputs: vec![super::TensorSpec {
                name: "image".into(),
                element_type: super::ElementType::Float32,
                dims: vec![1, 224, 224, 3],
            }],
            active_input_dims: Some(vec![vec![1, 224, 224, 3]]),
            outputs: Vec::new(),
            input_buffers: Vec::new(),
            output_buffers: Vec::new(),
            output_dims: Vec::new(),
        };
        assert!(session.ensure_input_dims(&[vec![1, 225, 224, 3]]).is_err());
        session.ensure_input_dims(&[vec![1, 224, 224, 3]]).unwrap();
    }

    #[test]
    fn legacy_cache_cleanup_preserves_current_programs_and_downloads() {
        let root = tempfile::tempdir().unwrap();
        let dir = root.path();
        let obsolete = [
            "chunks/stage.tflite",
            "yolov5s_face_640_640_rawhead-fp32_mldrift_program_cache.bin",
            "mobileclip_s2_image_static_fp16w-fp16_mldrift_program_cache.bin",
        ];
        let current = [
            "mobilefacenet_prelu_fp16w-fp16_mldrift_program_cache.bin",
            "stage-hash-fp16_mldrift_program_cache.bin",
            "mobileclip_s2_image_static_fp16w.tflite",
        ];
        std::fs::create_dir(dir.join("chunks")).unwrap();
        for name in obsolete.into_iter().chain(current) {
            std::fs::write(dir.join(name), b"test").unwrap();
        }
        super::remove_legacy_gpu_cache(dir);
        super::remove_legacy_gpu_cache(dir);
        for name in obsolete {
            assert!(!dir.join(name).exists());
        }
        for name in current {
            assert_eq!(std::fs::read(dir.join(name)).unwrap(), b"test");
        }
    }

    #[test]
    fn gpu_and_cpu_options_serialize_to_valid_toml() {
        assert_eq!(
            build_cpu_options_toml(2).unwrap(),
            "kernel_mode = \"delegate\"\nnum_threads = 2\n"
        );
        assert_eq!(
            build_gpu_options_toml(GpuPrecision::Fp16, None, false).unwrap(),
            "backend = 0\nprecision = 1\nhint_waiting_for_completion = true\npriority = 1\n"
        );
        let cache = GpuProgramCache {
            dir: "/cache/litert".to_string(),
            key: "detector-fp32".to_string(),
        };
        assert_eq!(
            build_gpu_options_toml(GpuPrecision::Fp32, Some(&cache), false).unwrap(),
            "backend = 0\nprecision = 2\nhint_waiting_for_completion = true\npriority = 1\n\
             serialization_dir = \"/cache/litert\"\nmodel_cache_key = \"detector-fp32\"\n\
             serialize_program_cache = true\n"
        );
        assert_eq!(
            build_gpu_options_toml(GpuPrecision::Fp16, None, true).unwrap(),
            "backend = 0\nprecision = 1\nwait_type = 1\npriority = 1\n"
        );
        assert_eq!(
            build_gpu_options_toml(GpuPrecision::Fp32, Some(&cache), true).unwrap(),
            "backend = 0\nprecision = 2\nwait_type = 1\npriority = 1\n\
             serialization_dir = \"/cache/litert\"\nmodel_cache_key = \"detector-fp32\"\n\
             serialize_program_cache = true\n"
        );
        let mut bad = String::new();
        assert!(push_toml_string(&mut bad, "serialization_dir", "bad\"quote").is_err());
        assert!(push_toml_string(&mut bad, "bad key", "value").is_err());
    }

    #[test]
    fn provider_capabilities_and_planning_match_contract() {
        assert_eq!(
            LiteRtBackend::crash_canary(LiteRtProvider::Gpu),
            Some(LITERT_GPU_CANARY)
        );
        assert_eq!(LiteRtBackend::crash_canary(LiteRtProvider::Cpu), None);
        assert!(LiteRtBackend::requires_golden_self_test(
            LiteRtProvider::Gpu
        ));
        assert!(!LiteRtBackend::requires_golden_self_test(
            LiteRtProvider::Cpu
        ));
        assert_eq!(LiteRtProvider::Gpu.label(), Some("LiteRT GPU"));
        assert_eq!(LiteRtProvider::Cpu.label(), None);

        set_gpu_enabled(true);
        assert_eq!(
            LiteRtBackend::plan_providers(ExecutionMode::PlatformDefault),
            vec![LiteRtProvider::Gpu, LiteRtProvider::Cpu]
        );
        assert_eq!(
            LiteRtBackend::plan_providers(ExecutionMode::GpuPreferred),
            vec![LiteRtProvider::Gpu, LiteRtProvider::Cpu]
        );
        assert_eq!(
            LiteRtBackend::plan_providers(ExecutionMode::CpuOnly),
            vec![LiteRtProvider::Cpu]
        );

        set_gpu_enabled(false);
        assert_eq!(
            LiteRtBackend::plan_providers(ExecutionMode::PlatformDefault),
            vec![LiteRtProvider::Cpu]
        );
        set_gpu_enabled(cfg!(target_os = "android"));
    }

    #[test]
    fn detects_nchw_to_nhwc_only_when_model_expects_nhwc() {
        assert_eq!(
            detect_nchw_to_nhwc(&[1, 3, 224, 224], &[1, 224, 224, 3]),
            Some([1, 3, 224, 224])
        );
        assert_eq!(
            detect_nchw_to_nhwc(&[1, 3, 48, 320], &[-1, 48, -1, 3]),
            Some([1, 3, 48, 320])
        );
        assert_eq!(
            detect_nchw_to_nhwc(&[1, 3, 224, 224], &[1, 3, 224, 224]),
            None
        );
        assert_eq!(
            detect_nchw_to_nhwc(&[1, 112, 112, 3], &[1, 112, 112, 3]),
            None
        );
        assert_eq!(detect_nchw_to_nhwc(&[1, 77], &[1, 77]), None);
    }

    #[test]
    fn nchw_to_nhwc_uses_model_dims_when_channels_match_a_spatial_dim() {
        assert_eq!(
            detect_nchw_to_nhwc(&[1, 3, 3, 224], &[1, 3, 224, 3]),
            Some([1, 3, 3, 224])
        );
        assert_eq!(
            detect_nchw_to_nhwc(&[1, 3, 224, 3], &[1, 224, 3, 3]),
            Some([1, 3, 224, 3])
        );
        assert_eq!(detect_nchw_to_nhwc(&[1, 3, 3, 3], &[1, 3, 3, 3]), None);
        assert_eq!(detect_nchw_to_nhwc(&[1, 3, 3, 3], &[-1, -1, -1, 3]), None);
    }

    #[test]
    #[ignore = "requires LITERT_DYLIB_PATH and ENTE_LITERT_MODEL"]
    fn smoke_test_inference_session_end_to_end() {
        struct GpuFlagReset;
        impl Drop for GpuFlagReset {
            fn drop(&mut self) {
                set_gpu_enabled(cfg!(target_os = "android"));
            }
        }

        let _reset = GpuFlagReset;
        set_gpu_enabled(true);

        let model_path = std::env::var("ENTE_LITERT_MODEL").unwrap();
        let cpu_session = crate::inference::build_cpu_session(&model_path).unwrap();
        let raw_shape =
            crate::inference::BackendSession::static_input_shape(&cpu_session, "smoke_test")
                .unwrap();
        drop(cpu_session);

        let input_shape: Vec<i64> = raw_shape
            .into_iter()
            .map(|dim| if dim <= 0 { 1 } else { dim })
            .collect();
        let elem_count: usize = input_shape
            .iter()
            .map(|dim| usize::try_from(*dim).unwrap())
            .product();

        let mut session = crate::inference::InferenceSession::new(
            &model_path,
            "litert_smoke_test",
            ExecutionMode::GpuPreferred,
        )
        .with_unvalidated_acceleration();

        if let [n, h, w, c] = input_shape.as_slice()
            && *c == 3
            && *h > 3
            && *w > 3
        {
            let (n_u, h_u, w_u, c_u) = (
                usize::try_from(*n).unwrap(),
                usize::try_from(*h).unwrap(),
                usize::try_from(*w).unwrap(),
                usize::try_from(*c).unwrap(),
            );
            let mut nhwc = vec![0.0_f32; elem_count];
            let mut nchw = vec![0.0_f32; elem_count];
            for ni in 0..n_u {
                for yi in 0..h_u {
                    for xi in 0..w_u {
                        for ci in 0..c_u {
                            let val = ((ni * 7 + yi * 13 + xi * 17 + ci * 3) % 97) as f32 / 97.0;
                            nhwc[((ni * h_u + yi) * w_u + xi) * c_u + ci] = val;
                            nchw[((ni * c_u + ci) * h_u + yi) * w_u + xi] = val;
                        }
                    }
                }
            }
            let prepared_nhwc = crate::inference::PreparedF32Input::new(nhwc);
            let ((nhwc_out_shape, nhwc_out), _) = session
                .run(|active| {
                    crate::inference::BackendSession::run_f32(active, &prepared_nhwc, &input_shape)
                })
                .unwrap();
            assert!(!nhwc_out_shape.is_empty());
            assert!(!nhwc_out.is_empty());
            assert!(nhwc_out.iter().copied().all(f32::is_finite));

            let nchw_shape = [*n, *c, *h, *w];
            let prepared_nchw = crate::inference::PreparedF32Input::new(nchw);
            let ((nchw_out_shape, nchw_out), _) = session
                .run(|active| {
                    crate::inference::BackendSession::run_f32(active, &prepared_nchw, &nchw_shape)
                })
                .unwrap();
            assert_eq!(nchw_out_shape, nhwc_out_shape);
            assert_eq!(nchw_out.len(), nhwc_out.len());
            for (lhs, rhs) in nhwc_out.iter().zip(&nchw_out) {
                assert!((lhs - rhs).abs() < 1e-4);
            }
        } else {
            let prepared = crate::inference::PreparedF32Input::new(vec![0.25_f32; elem_count]);
            let ((out_shape, out), _) = session
                .run(|active| {
                    crate::inference::BackendSession::run_f32(active, &prepared, &input_shape)
                })
                .unwrap();
            assert!(!out_shape.is_empty());
            assert!(!out.is_empty());
            assert!(out.iter().copied().all(f32::is_finite));
        }
    }
}
