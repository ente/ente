use std::{
    borrow::Cow,
    cell::Cell,
    ffi::{CStr, CString, c_char, c_int, c_void},
    fmt,
    marker::PhantomData,
    mem::{ManuallyDrop, offset_of, size_of},
    path::{Path, PathBuf},
    ptr,
    sync::{Arc, OnceLock},
};

use libloading::Library;

const LITERT_TENSOR_MAX_RANK: usize = 8;

const ANY_TYPE_INT: i32 = 2;
const ANY_TYPE_STRING: i32 = 8;

const TENSOR_TYPE_RANKED: i32 = 0;
const LOCK_MODE_READ: i32 = 0;
const LOCK_MODE_WRITE: i32 = 1;

const STATUS_OK: i32 = 0;
const STATUS_INVALID_ARGUMENT: i32 = 1;
const STATUS_MEMORY_ALLOCATION_FAILURE: i32 = 2;
const STATUS_RUNTIME_FAILURE: i32 = 3;
const STATUS_MISSING_INPUT_TENSOR: i32 = 4;
const STATUS_UNSUPPORTED: i32 = 5;
const STATUS_NOT_FOUND: i32 = 6;
const STATUS_TIMEOUT_EXPIRED: i32 = 7;
const STATUS_WRONG_VERSION: i32 = 8;
const STATUS_UNKNOWN: i32 = 9;
const STATUS_ALREADY_EXISTS: i32 = 10;
const STATUS_FAILED_PRECONDITION: i32 = 11;
const STATUS_CANCELLED: i32 = 100;
const STATUS_FILE_IO: i32 = 500;
const STATUS_INVALID_FLATBUFFER: i32 = 501;
const STATUS_DYNAMIC_LOADING: i32 = 502;
const STATUS_SERIALIZATION: i32 = 503;
const STATUS_COMPILATION: i32 = 504;
const STATUS_INDEX_OOB: i32 = 1000;
const STATUS_INVALID_IR_TYPE: i32 = 1001;
const STATUS_INVALID_GRAPH_INVARIANT: i32 = 1002;
const STATUS_GRAPH_MODIFICATION: i32 = 1003;
const STATUS_INVALID_TOOL_CONFIG: i32 = 1500;
const STATUS_LEGALIZE_NO_MATCH: i32 = 2000;
const STATUS_INVALID_LEGALIZATION: i32 = 2001;
const STATUS_PATTERN_NO_MATCH: i32 = 3000;
const STATUS_INVALID_TRANSFORMATION: i32 = 3001;
const STATUS_UNSUPPORTED_RUNTIME_VERSION: i32 = 4000;
const STATUS_UNSUPPORTED_COMPILER_VERSION: i32 = 4001;
const STATUS_INCOMPATIBLE_BYTECODE_VERSION: i32 = 4002;
const STATUS_UNSUPPORTED_OP_SHAPE_INFERER: i32 = 5000;
const STATUS_SHAPE_INFERENCE_FAILED: i32 = 5001;

#[repr(C)]
struct OpaqueHandle {
    _private: [u8; 0],
}

type RawEnvironment = *mut OpaqueHandle;
type RawModel = *mut OpaqueHandle;
type RawSignature = *mut OpaqueHandle;
type RawSubgraph = *mut OpaqueHandle;
type RawTensor = *mut OpaqueHandle;
type RawOptions = *mut OpaqueHandle;
type RawOpaqueOptions = *mut OpaqueHandle;
type RawCompiledModel = *mut OpaqueHandle;
type RawTensorBuffer = *mut OpaqueHandle;
type RawTensorBufferRequirements = *mut OpaqueHandle;
#[cfg(any(target_os = "android", all(test, unix)))]
type RawEvent = *mut OpaqueHandle;

#[repr(C)]
#[derive(Clone, Copy)]
union LiteRtAnyValue {
    bool_value: bool,
    int_value: i64,
    real_value: f64,
    str_value: *const c_char,
    ptr_value: *const c_void,
}

#[repr(C)]
#[derive(Clone, Copy)]
struct LiteRtAny {
    any_type: i32,
    value: LiteRtAnyValue,
}

#[repr(C)]
#[derive(Clone, Copy)]
struct LiteRtEnvOption {
    tag: i32,
    value: LiteRtAny,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) struct LiteRtLayout {
    rank_and_flags: u32,
    dimensions: [i32; LITERT_TENSOR_MAX_RANK],
    strides: [u32; LITERT_TENSOR_MAX_RANK],
}

impl LiteRtLayout {
    pub(super) fn zeroed() -> Self {
        Self {
            rank_and_flags: 0,
            dimensions: [0; LITERT_TENSOR_MAX_RANK],
            strides: [0; LITERT_TENSOR_MAX_RANK],
        }
    }

    pub(super) fn rank(&self) -> usize {
        if cfg!(target_endian = "little") {
            (self.rank_and_flags & 0x7F) as usize
        } else {
            ((self.rank_and_flags >> 25) & 0x7F) as usize
        }
    }

    #[cfg(any(target_os = "android", test))]
    pub(super) fn has_strides(&self) -> bool {
        if cfg!(target_endian = "little") {
            (self.rank_and_flags & 0x80) != 0
        } else {
            ((self.rank_and_flags >> 24) & 1) != 0
        }
    }

    #[cfg(any(target_os = "android", all(test, unix)))]
    fn active_strides(&self) -> Option<&[u32]> {
        self.has_strides()
            .then(|| &self.strides[..self.rank().min(LITERT_TENSOR_MAX_RANK)])
    }

    pub(super) fn dims(&self) -> Vec<i64> {
        let count = self.rank().min(LITERT_TENSOR_MAX_RANK);
        self.dimensions[..count]
            .iter()
            .copied()
            .map(i64::from)
            .collect()
    }

    pub(super) fn from_dims(dims: &[i32]) -> Result<Self, LiteRtError> {
        if dims.len() > LITERT_TENSOR_MAX_RANK {
            return Err(LiteRtError::InvalidInput(format!(
                "tensor rank {} exceeds maximum {LITERT_TENSOR_MAX_RANK}",
                dims.len()
            )));
        }
        let mut layout = Self::zeroed();
        let rank = dims.len() as u32;
        layout.rank_and_flags = if cfg!(target_endian = "little") {
            rank
        } else {
            rank << 25
        };
        layout.dimensions[..dims.len()].copy_from_slice(dims);
        Ok(layout)
    }
}

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) struct LiteRtRankedTensorType {
    pub(super) element_type: i32,
    pub(super) layout: LiteRtLayout,
}

const _: () = {
    assert!(size_of::<LiteRtLayout>() == 68);
    assert!(offset_of!(LiteRtLayout, dimensions) == 4);
    assert!(offset_of!(LiteRtLayout, strides) == 36);
    assert!(size_of::<LiteRtRankedTensorType>() == 72);
    assert!(offset_of!(LiteRtRankedTensorType, layout) == 4);
};

#[cfg(target_pointer_width = "64")]
const _: () = {
    assert!(size_of::<LiteRtAny>() == 16);
    assert!(size_of::<LiteRtEnvOption>() == 24);
    assert!(offset_of!(LiteRtEnvOption, value) == 8);
};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) struct HardwareAccelerators(pub(super) c_int);

impl HardwareAccelerators {
    #[cfg(test)]
    pub(super) const NONE: Self = Self(0);
    pub(super) const CPU: Self = Self(1 << 0);
    pub(super) const GPU: Self = Self(1 << 1);
    #[cfg(test)]
    pub(super) const NPU: Self = Self(1 << 2);

    #[cfg(test)]
    pub(super) const fn union(self, other: Self) -> Self {
        Self(self.0 | other.0)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum ElementType {
    None,
    Float32,
    Int32,
    UInt8,
    Int64,
    Bool,
    Int16,
    Int8,
    Float16,
    Float64,
    UInt64,
    UInt32,
    UInt16,
    BFloat16,
    Other(i32),
}

impl ElementType {
    pub(super) fn from_raw(raw: i32) -> Self {
        match raw {
            0 => Self::None,
            1 => Self::Float32,
            2 => Self::Int32,
            3 => Self::UInt8,
            4 => Self::Int64,
            6 => Self::Bool,
            7 => Self::Int16,
            9 => Self::Int8,
            10 => Self::Float16,
            11 => Self::Float64,
            13 => Self::UInt64,
            16 => Self::UInt32,
            17 => Self::UInt16,
            19 => Self::BFloat16,
            other => Self::Other(other),
        }
    }

    pub(super) fn to_raw(self) -> i32 {
        match self {
            Self::None => 0,
            Self::Float32 => 1,
            Self::Int32 => 2,
            Self::UInt8 => 3,
            Self::Int64 => 4,
            Self::Bool => 6,
            Self::Int16 => 7,
            Self::Int8 => 9,
            Self::Float16 => 10,
            Self::Float64 => 11,
            Self::UInt64 => 13,
            Self::UInt32 => 16,
            Self::UInt16 => 17,
            Self::BFloat16 => 19,
            Self::Other(other) => other,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(super) enum EnvOption {
    Int { tag: i32, value: i64 },
    String { tag: i32, value: String },
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(super) struct TensorSpec {
    pub(super) name: String,
    pub(super) element_type: ElementType,
    pub(super) dims: Vec<i64>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(super) enum LiteRtError {
    LibraryLoad(String),
    Status { operation: &'static str, code: i32 },
    InvalidInput(String),
    Unsupported(String),
}

impl LiteRtError {
    pub(super) fn is_invalid_flatbuffer(&self) -> bool {
        matches!(
            self,
            Self::Status {
                code: STATUS_INVALID_FLATBUFFER,
                ..
            }
        )
    }

    pub(super) fn is_retryable_status(&self) -> bool {
        matches!(
            self,
            Self::Status {
                code: STATUS_RUNTIME_FAILURE
                    | STATUS_COMPILATION
                    | STATUS_TIMEOUT_EXPIRED
                    | STATUS_MEMORY_ALLOCATION_FAILURE
                    | STATUS_UNKNOWN,
                ..
            }
        )
    }
}

pub(super) fn status_description(code: i32) -> &'static str {
    match code {
        STATUS_OK => "ok",
        STATUS_INVALID_ARGUMENT => "invalid argument",
        STATUS_MEMORY_ALLOCATION_FAILURE => "memory allocation failure",
        STATUS_RUNTIME_FAILURE => "runtime failure",
        STATUS_MISSING_INPUT_TENSOR => "missing input tensor",
        STATUS_UNSUPPORTED => "unsupported",
        STATUS_NOT_FOUND => "not found",
        STATUS_TIMEOUT_EXPIRED => "timeout expired",
        STATUS_WRONG_VERSION => "wrong version",
        STATUS_UNKNOWN => "unknown error",
        STATUS_ALREADY_EXISTS => "already exists",
        STATUS_FAILED_PRECONDITION => "failed precondition",
        STATUS_CANCELLED => "cancelled",
        STATUS_FILE_IO => "file I/O error",
        STATUS_INVALID_FLATBUFFER => "invalid flatbuffer",
        STATUS_DYNAMIC_LOADING => "dynamic loading error",
        STATUS_SERIALIZATION => "serialization error",
        STATUS_COMPILATION => "compilation error",
        STATUS_INDEX_OOB => "index out of bounds",
        STATUS_INVALID_IR_TYPE => "invalid IR type",
        STATUS_INVALID_GRAPH_INVARIANT => "invalid graph invariant",
        STATUS_GRAPH_MODIFICATION => "graph modification error",
        STATUS_INVALID_TOOL_CONFIG => "invalid tool config",
        STATUS_LEGALIZE_NO_MATCH => "legalize no match",
        STATUS_INVALID_LEGALIZATION => "invalid legalization",
        STATUS_PATTERN_NO_MATCH => "pattern no match",
        STATUS_INVALID_TRANSFORMATION => "invalid transformation",
        STATUS_UNSUPPORTED_RUNTIME_VERSION => "unsupported runtime version",
        STATUS_UNSUPPORTED_COMPILER_VERSION => "unsupported compiler version",
        STATUS_INCOMPATIBLE_BYTECODE_VERSION => "incompatible bytecode version",
        STATUS_UNSUPPORTED_OP_SHAPE_INFERER => "unsupported op shape inferer",
        STATUS_SHAPE_INFERENCE_FAILED => "shape inference failed",
        _ => "unrecognized status code",
    }
}

impl fmt::Display for LiteRtError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::LibraryLoad(message)
            | Self::InvalidInput(message)
            | Self::Unsupported(message) => f.write_str(message),
            Self::Status { operation, code } => write!(
                f,
                "{operation} failed: {} (status {code})",
                status_description(*code)
            ),
        }
    }
}

impl std::error::Error for LiteRtError {}

struct Symbols {
    create_environment:
        unsafe extern "C" fn(c_int, *const LiteRtEnvOption, *mut RawEnvironment) -> i32,
    destroy_environment: unsafe extern "C" fn(RawEnvironment),
    environment_supports_fp16: unsafe extern "C" fn(RawEnvironment, *mut bool) -> i32,
    get_runtime_abi_version: unsafe extern "C" fn(*mut *const c_char) -> i32,

    create_model_from_file:
        unsafe extern "C" fn(RawEnvironment, *const c_char, *mut RawModel) -> i32,
    destroy_model: unsafe extern "C" fn(RawModel),

    get_num_model_signatures: unsafe extern "C" fn(RawModel, *mut usize) -> i32,
    get_model_signature: unsafe extern "C" fn(RawModel, usize, *mut RawSignature) -> i32,
    get_num_signature_inputs: unsafe extern "C" fn(RawSignature, *mut usize) -> i32,
    get_signature_input_name: unsafe extern "C" fn(RawSignature, usize, *mut *const c_char) -> i32,
    get_signature_input_tensor_by_index:
        unsafe extern "C" fn(RawSignature, usize, *mut RawTensor) -> i32,
    get_num_signature_outputs: unsafe extern "C" fn(RawSignature, *mut usize) -> i32,
    get_signature_output_name: unsafe extern "C" fn(RawSignature, usize, *mut *const c_char) -> i32,
    get_signature_output_tensor_by_index:
        unsafe extern "C" fn(RawSignature, usize, *mut RawTensor) -> i32,

    get_main_model_subgraph_index: unsafe extern "C" fn(RawModel, *mut usize) -> i32,
    get_model_subgraph: unsafe extern "C" fn(RawModel, usize, *mut RawSubgraph) -> i32,
    get_num_subgraph_inputs: unsafe extern "C" fn(RawSubgraph, *mut usize) -> i32,
    get_subgraph_input: unsafe extern "C" fn(RawSubgraph, usize, *mut RawTensor) -> i32,
    get_num_subgraph_outputs: unsafe extern "C" fn(RawSubgraph, *mut usize) -> i32,
    get_subgraph_output: unsafe extern "C" fn(RawSubgraph, usize, *mut RawTensor) -> i32,

    get_tensor_name: unsafe extern "C" fn(RawTensor, *mut *const c_char) -> i32,
    get_tensor_type_id: unsafe extern "C" fn(RawTensor, *mut i32) -> i32,
    get_ranked_tensor_type: unsafe extern "C" fn(RawTensor, *mut LiteRtRankedTensorType) -> i32,

    create_options: unsafe extern "C" fn(*mut RawOptions) -> i32,
    destroy_options: unsafe extern "C" fn(RawOptions),
    set_options_hardware_accelerators: unsafe extern "C" fn(RawOptions, c_int) -> i32,
    create_opaque_options: unsafe extern "C" fn(
        *const c_char,
        *mut c_void,
        Option<unsafe extern "C" fn(*mut c_void)>,
        *mut RawOpaqueOptions,
    ) -> i32,
    destroy_opaque_options: unsafe extern "C" fn(RawOpaqueOptions),
    add_opaque_options: unsafe extern "C" fn(RawOptions, RawOpaqueOptions) -> i32,

    create_compiled_model:
        unsafe extern "C" fn(RawEnvironment, RawModel, RawOptions, *mut RawCompiledModel) -> i32,
    destroy_compiled_model: unsafe extern "C" fn(RawCompiledModel),
    get_compiled_model_input_buffer_requirements: unsafe extern "C" fn(
        RawCompiledModel,
        usize,
        usize,
        *mut RawTensorBufferRequirements,
    ) -> i32,
    get_compiled_model_output_buffer_requirements: unsafe extern "C" fn(
        RawCompiledModel,
        usize,
        usize,
        *mut RawTensorBufferRequirements,
    ) -> i32,
    get_compiled_model_input_tensor_layout:
        unsafe extern "C" fn(RawCompiledModel, usize, usize, *mut LiteRtLayout) -> i32,
    get_compiled_model_output_tensor_layouts:
        unsafe extern "C" fn(RawCompiledModel, usize, usize, *mut LiteRtLayout, bool) -> i32,
    compiled_model_resize_input_tensor:
        unsafe extern "C" fn(RawCompiledModel, usize, usize, *const c_int, usize) -> i32,
    compiled_model_resize_input_tensor_non_strict:
        unsafe extern "C" fn(RawCompiledModel, usize, usize, *const c_int, usize) -> i32,
    run_compiled_model: unsafe extern "C" fn(
        RawCompiledModel,
        usize,
        usize,
        *mut RawTensorBuffer,
        usize,
        *mut RawTensorBuffer,
    ) -> i32,
    compiled_model_is_fully_accelerated: unsafe extern "C" fn(RawCompiledModel, *mut bool) -> i32,
    compiled_model_is_non_cpu_fully_accelerated:
        unsafe extern "C" fn(RawCompiledModel, *mut bool) -> i32,

    create_managed_tensor_buffer_from_requirements: unsafe extern "C" fn(
        RawEnvironment,
        *const LiteRtRankedTensorType,
        RawTensorBufferRequirements,
        *mut RawTensorBuffer,
    ) -> i32,
    destroy_tensor_buffer: unsafe extern "C" fn(RawTensorBuffer),
    get_tensor_buffer_tensor_type:
        unsafe extern "C" fn(RawTensorBuffer, *mut LiteRtRankedTensorType) -> i32,
    get_tensor_buffer_packed_size: unsafe extern "C" fn(RawTensorBuffer, *mut usize) -> i32,
    lock_tensor_buffer: unsafe extern "C" fn(RawTensorBuffer, *mut *mut c_void, i32) -> i32,
    unlock_tensor_buffer: unsafe extern "C" fn(RawTensorBuffer) -> i32,
}

#[cfg(any(target_os = "android", all(test, unix)))]
struct AsyncSymbols {
    run_compiled_model_async: unsafe extern "C" fn(
        RawCompiledModel,
        usize,
        usize,
        *mut RawTensorBuffer,
        usize,
        *mut RawTensorBuffer,
        *mut bool,
    ) -> i32,
    has_tensor_buffer_event: unsafe extern "C" fn(RawTensorBuffer, *mut bool) -> i32,
    get_tensor_buffer_event: unsafe extern "C" fn(RawTensorBuffer, *mut RawEvent) -> i32,
    wait_event: unsafe extern "C" fn(RawEvent, i64) -> i32,
    clear_tensor_buffer_event: unsafe extern "C" fn(RawTensorBuffer) -> i32,
}

#[cfg(any(target_os = "android", all(test, unix)))]
struct SharedBufferSymbols {
    get_tensor_buffer_type: unsafe extern "C" fn(RawTensorBuffer, *mut c_int) -> i32,
    get_tensor_buffer_size: unsafe extern "C" fn(RawTensorBuffer, *mut usize) -> i32,
    get_num_supported_types: unsafe extern "C" fn(RawTensorBufferRequirements, *mut c_int) -> i32,
    get_supported_type: unsafe extern "C" fn(RawTensorBufferRequirements, c_int, *mut c_int) -> i32,
    get_required_size: unsafe extern "C" fn(RawTensorBufferRequirements, *mut usize) -> i32,
    get_required_strides:
        unsafe extern "C" fn(RawTensorBufferRequirements, *mut c_int, *mut *const u32) -> i32,
}

#[expect(
    unsafe_code,
    reason = "Resolving LiteRT C symbols from a dynamically loaded library requires raw symbol lookups"
)]
unsafe fn load_symbol<T: Copy>(library: &Library, name: &[u8]) -> Result<T, LiteRtError> {
    let label = String::from_utf8_lossy(name.strip_suffix(&[0]).unwrap_or(name));
    let symbol = unsafe { library.get::<T>(name) }.map_err(|error| {
        LiteRtError::LibraryLoad(format!("missing LiteRT symbol '{label}': {error}"))
    })?;
    Ok(*symbol)
}

#[expect(
    unsafe_code,
    reason = "Populating the LiteRT C symbol dispatch table from a loaded dynamic library"
)]
impl Symbols {
    fn load(library: &Library) -> Result<Self, LiteRtError> {
        unsafe {
            Ok(Self {
                create_environment: load_symbol(library, b"LiteRtCreateEnvironment\0")?,
                destroy_environment: load_symbol(library, b"LiteRtDestroyEnvironment\0")?,
                environment_supports_fp16: load_symbol(
                    library,
                    b"LiteRtEnvironmentSupportsFP16\0",
                )?,
                get_runtime_abi_version: load_symbol(library, b"LiteRtGetRuntimeAbiVersion\0")?,
                create_model_from_file: load_symbol(library, b"LiteRtCreateModelFromFile\0")?,
                destroy_model: load_symbol(library, b"LiteRtDestroyModel\0")?,
                get_num_model_signatures: load_symbol(library, b"LiteRtGetNumModelSignatures\0")?,
                get_model_signature: load_symbol(library, b"LiteRtGetModelSignature\0")?,
                get_num_signature_inputs: load_symbol(library, b"LiteRtGetNumSignatureInputs\0")?,
                get_signature_input_name: load_symbol(library, b"LiteRtGetSignatureInputName\0")?,
                get_signature_input_tensor_by_index: load_symbol(
                    library,
                    b"LiteRtGetSignatureInputTensorByIndex\0",
                )?,
                get_num_signature_outputs: load_symbol(library, b"LiteRtGetNumSignatureOutputs\0")?,
                get_signature_output_name: load_symbol(library, b"LiteRtGetSignatureOutputName\0")?,
                get_signature_output_tensor_by_index: load_symbol(
                    library,
                    b"LiteRtGetSignatureOutputTensorByIndex\0",
                )?,
                get_main_model_subgraph_index: load_symbol(
                    library,
                    b"LiteRtGetMainModelSubgraphIndex\0",
                )?,
                get_model_subgraph: load_symbol(library, b"LiteRtGetModelSubgraph\0")?,
                get_num_subgraph_inputs: load_symbol(library, b"LiteRtGetNumSubgraphInputs\0")?,
                get_subgraph_input: load_symbol(library, b"LiteRtGetSubgraphInput\0")?,
                get_num_subgraph_outputs: load_symbol(library, b"LiteRtGetNumSubgraphOutputs\0")?,
                get_subgraph_output: load_symbol(library, b"LiteRtGetSubgraphOutput\0")?,
                get_tensor_name: load_symbol(library, b"LiteRtGetTensorName\0")?,
                get_tensor_type_id: load_symbol(library, b"LiteRtGetTensorTypeId\0")?,
                get_ranked_tensor_type: load_symbol(library, b"LiteRtGetRankedTensorType\0")?,
                create_options: load_symbol(library, b"LiteRtCreateOptions\0")?,
                destroy_options: load_symbol(library, b"LiteRtDestroyOptions\0")?,
                set_options_hardware_accelerators: load_symbol(
                    library,
                    b"LiteRtSetOptionsHardwareAccelerators\0",
                )?,
                create_opaque_options: load_symbol(library, b"LiteRtCreateOpaqueOptions\0")?,
                destroy_opaque_options: load_symbol(library, b"LiteRtDestroyOpaqueOptions\0")?,
                add_opaque_options: load_symbol(library, b"LiteRtAddOpaqueOptions\0")?,
                create_compiled_model: load_symbol(library, b"LiteRtCreateCompiledModel\0")?,
                destroy_compiled_model: load_symbol(library, b"LiteRtDestroyCompiledModel\0")?,
                get_compiled_model_input_buffer_requirements: load_symbol(
                    library,
                    b"LiteRtGetCompiledModelInputBufferRequirements\0",
                )?,
                get_compiled_model_output_buffer_requirements: load_symbol(
                    library,
                    b"LiteRtGetCompiledModelOutputBufferRequirements\0",
                )?,
                get_compiled_model_input_tensor_layout: load_symbol(
                    library,
                    b"LiteRtGetCompiledModelInputTensorLayout\0",
                )?,
                get_compiled_model_output_tensor_layouts: load_symbol(
                    library,
                    b"LiteRtGetCompiledModelOutputTensorLayouts\0",
                )?,
                compiled_model_resize_input_tensor: load_symbol(
                    library,
                    b"LiteRtCompiledModelResizeInputTensor\0",
                )?,
                compiled_model_resize_input_tensor_non_strict: load_symbol(
                    library,
                    b"LiteRtCompiledModelResizeInputTensorNonStrict\0",
                )?,
                run_compiled_model: load_symbol(library, b"LiteRtRunCompiledModel\0")?,
                compiled_model_is_fully_accelerated: load_symbol(
                    library,
                    b"LiteRtCompiledModelIsFullyAccelerated\0",
                )?,
                compiled_model_is_non_cpu_fully_accelerated: load_symbol(
                    library,
                    b"LiteRtCompiledModelIsNonCpuFullyAccelerated\0",
                )?,
                create_managed_tensor_buffer_from_requirements: load_symbol(
                    library,
                    b"LiteRtCreateManagedTensorBufferFromRequirements\0",
                )?,
                destroy_tensor_buffer: load_symbol(library, b"LiteRtDestroyTensorBuffer\0")?,
                get_tensor_buffer_tensor_type: load_symbol(
                    library,
                    b"LiteRtGetTensorBufferTensorType\0",
                )?,
                get_tensor_buffer_packed_size: load_symbol(
                    library,
                    b"LiteRtGetTensorBufferPackedSize\0",
                )?,
                lock_tensor_buffer: load_symbol(library, b"LiteRtLockTensorBuffer\0")?,
                unlock_tensor_buffer: load_symbol(library, b"LiteRtUnlockTensorBuffer\0")?,
            })
        }
    }
}

#[cfg(any(target_os = "android", all(test, unix)))]
impl AsyncSymbols {
    #[expect(
        unsafe_code,
        reason = "Resolves the optional LiteRT asynchronous execution APIs"
    )]
    fn load(library: &Library) -> Result<Self, LiteRtError> {
        unsafe {
            Ok(Self {
                run_compiled_model_async: load_symbol(library, b"LiteRtRunCompiledModelAsync\0")?,
                has_tensor_buffer_event: load_symbol(library, b"LiteRtHasTensorBufferEvent\0")?,
                get_tensor_buffer_event: load_symbol(library, b"LiteRtGetTensorBufferEvent\0")?,
                wait_event: load_symbol(library, b"LiteRtWaitEvent\0")?,
                clear_tensor_buffer_event: load_symbol(library, b"LiteRtClearTensorBufferEvent\0")?,
            })
        }
    }
}

#[cfg(any(target_os = "android", all(test, unix)))]
impl SharedBufferSymbols {
    #[expect(
        unsafe_code,
        reason = "Resolves the optional LiteRT buffer compatibility APIs"
    )]
    fn load(library: &Library) -> Result<Self, LiteRtError> {
        unsafe {
            Ok(Self {
                get_tensor_buffer_type: load_symbol(library, b"LiteRtGetTensorBufferType\0")?,
                get_tensor_buffer_size: load_symbol(library, b"LiteRtGetTensorBufferSize\0")?,
                get_num_supported_types: load_symbol(
                    library,
                    b"LiteRtGetNumTensorBufferRequirementsSupportedBufferTypes\0",
                )?,
                get_supported_type: load_symbol(
                    library,
                    b"LiteRtGetTensorBufferRequirementsSupportedTensorBufferType\0",
                )?,
                get_required_size: load_symbol(
                    library,
                    b"LiteRtGetTensorBufferRequirementsBufferSize\0",
                )?,
                get_required_strides: load_symbol(
                    library,
                    b"LiteRtGetTensorBufferRequirementsStrides\0",
                )?,
            })
        }
    }

    #[expect(
        unsafe_code,
        reason = "Queries the supported native storage types for a LiteRT input"
    )]
    fn supports_buffer_type(
        &self,
        requirements: RawTensorBufferRequirements,
        buffer_type: c_int,
    ) -> Result<bool, LiteRtError> {
        let mut count = 0;
        let status = unsafe { (self.get_num_supported_types)(requirements, &mut count) };
        check_status(
            "LiteRtGetNumTensorBufferRequirementsSupportedBufferTypes",
            status,
        )?;
        for index in 0..count {
            let mut supported_type = 0;
            let status =
                unsafe { (self.get_supported_type)(requirements, index, &mut supported_type) };
            check_status(
                "LiteRtGetTensorBufferRequirementsSupportedTensorBufferType",
                status,
            )?;
            if supported_type == buffer_type {
                return Ok(true);
            }
        }
        Ok(false)
    }
}

pub(super) struct LiteRtLibrary {
    symbols: Symbols,
    #[cfg(any(target_os = "android", all(test, unix)))]
    async_symbols: OnceLock<Result<AsyncSymbols, LiteRtError>>,
    #[cfg(any(target_os = "android", all(test, unix)))]
    shared_buffer_symbols: OnceLock<Result<SharedBufferSymbols, LiteRtError>>,
    #[cfg(any(target_os = "android", all(test, unix)))]
    library: ManuallyDrop<Library>,
}

impl fmt::Debug for LiteRtLibrary {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("LiteRtLibrary").finish_non_exhaustive()
    }
}

#[expect(
    unsafe_code,
    reason = "The resolved LiteRT C symbol pointers live as long as the owned libloading::Library and are safe to call across threads"
)]
unsafe impl Send for LiteRtLibrary {}
#[expect(
    unsafe_code,
    reason = "The resolved LiteRT C symbol pointers are immutable and safe to share across threads"
)]
unsafe impl Sync for LiteRtLibrary {}

static DEFAULT_LIBRARY: OnceLock<Arc<LiteRtLibrary>> = OnceLock::new();
static CONFIGURED_LIBRARY_PATH: OnceLock<PathBuf> = OnceLock::new();

pub(super) fn set_library_path(path: PathBuf) {
    let _ = CONFIGURED_LIBRARY_PATH.set(path);
}

pub(super) fn default_library_name() -> &'static str {
    if cfg!(target_os = "macos") {
        "libLiteRt.dylib"
    } else if cfg!(target_os = "windows") {
        "LiteRt.dll"
    } else {
        "libLiteRt.so"
    }
}

fn resolve_default_library_path() -> PathBuf {
    if let Some(path) = CONFIGURED_LIBRARY_PATH.get() {
        return path.clone();
    }
    if let Some(path) = std::env::var_os("LITERT_DYLIB_PATH")
        && !path.is_empty()
    {
        return PathBuf::from(path);
    }
    PathBuf::from(default_library_name())
}

impl LiteRtLibrary {
    pub(super) fn load_default() -> Result<Arc<Self>, LiteRtError> {
        if let Some(library) = DEFAULT_LIBRARY.get() {
            return Ok(Arc::clone(library));
        }
        let path = resolve_default_library_path();
        let loaded = Arc::new(Self::load_from_path(&path)?);
        Ok(Arc::clone(DEFAULT_LIBRARY.get_or_init(|| loaded)))
    }

    #[expect(
        unsafe_code,
        reason = "Loading a dynamic library via libloading executes shared library initializers"
    )]
    pub(super) fn load_from_path(path: &Path) -> Result<Self, LiteRtError> {
        let raw_library = unsafe { Library::new(path) }.map_err(|error| {
            LiteRtError::LibraryLoad(format!(
                "failed to load LiteRT library from '{}': {error}",
                path.display()
            ))
        })?;
        let library = ManuallyDrop::new(raw_library);
        let symbols = Symbols::load(&library)?;
        Ok(Self {
            symbols,
            #[cfg(any(target_os = "android", all(test, unix)))]
            async_symbols: OnceLock::new(),
            #[cfg(any(target_os = "android", all(test, unix)))]
            shared_buffer_symbols: OnceLock::new(),
            #[cfg(any(target_os = "android", all(test, unix)))]
            library,
        })
    }
}

fn check_status(operation: &'static str, status: i32) -> Result<(), LiteRtError> {
    if status == STATUS_OK {
        Ok(())
    } else {
        Err(LiteRtError::Status {
            operation,
            code: status,
        })
    }
}

fn to_cstring(value: &str, label: &str) -> Result<CString, LiteRtError> {
    CString::new(value)
        .map_err(|_| LiteRtError::InvalidInput(format!("{label} contains interior NUL byte")))
}

#[expect(
    unsafe_code,
    reason = "Reads a borrowed NUL-terminated C string pointer returned by LiteRT"
)]
unsafe fn cstr_to_string(ptr: *const c_char) -> String {
    if ptr.is_null() {
        return String::new();
    }
    unsafe { CStr::from_ptr(ptr) }
        .to_string_lossy()
        .into_owned()
}

pub(super) struct Environment {
    library: Arc<LiteRtLibrary>,
    raw: RawEnvironment,
}

impl fmt::Debug for Environment {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Environment").finish_non_exhaustive()
    }
}

#[expect(
    unsafe_code,
    reason = "LiteRtEnvironment handle can be transferred and shared across threads when access is synchronized"
)]
unsafe impl Send for Environment {}
#[expect(
    unsafe_code,
    reason = "LiteRtEnvironment creation and inspection APIs do not mutate caller-owned state"
)]
unsafe impl Sync for Environment {}

impl Drop for Environment {
    #[expect(
        unsafe_code,
        reason = "Releases the owned LiteRtEnvironment handle via LiteRtDestroyEnvironment"
    )]
    fn drop(&mut self) {
        if !self.raw.is_null() {
            unsafe {
                (self.library.symbols.destroy_environment)(self.raw);
            }
        }
    }
}

impl Environment {
    #[expect(
        unsafe_code,
        reason = "Calls LiteRtCreateEnvironment with validated option structs and nul-terminated strings"
    )]
    pub(super) fn create(
        library: Arc<LiteRtLibrary>,
        options: &[EnvOption],
    ) -> Result<Self, LiteRtError> {
        let mut owned_strings: Vec<CString> = Vec::new();
        let mut raw_options: Vec<LiteRtEnvOption> = Vec::with_capacity(options.len());
        for option in options {
            let raw_option = match option {
                EnvOption::Int { tag, value } => LiteRtEnvOption {
                    tag: *tag,
                    value: LiteRtAny {
                        any_type: ANY_TYPE_INT,
                        value: LiteRtAnyValue { int_value: *value },
                    },
                },
                EnvOption::String { tag, value } => {
                    let cstr = to_cstring(value, "environment option string")?;
                    let ptr = cstr.as_ptr();
                    owned_strings.push(cstr);
                    LiteRtEnvOption {
                        tag: *tag,
                        value: LiteRtAny {
                            any_type: ANY_TYPE_STRING,
                            value: LiteRtAnyValue { str_value: ptr },
                        },
                    }
                }
            };
            raw_options.push(raw_option);
        }

        let mut raw = ptr::null_mut();
        let num_options = c_int::try_from(raw_options.len()).map_err(|_| {
            LiteRtError::InvalidInput("too many LiteRT environment options".to_string())
        })?;
        let options_ptr = if raw_options.is_empty() {
            ptr::null()
        } else {
            raw_options.as_ptr()
        };
        let status =
            unsafe { (library.symbols.create_environment)(num_options, options_ptr, &mut raw) };
        drop(owned_strings);
        check_status("LiteRtCreateEnvironment", status)?;
        if raw.is_null() {
            return Err(LiteRtError::Status {
                operation: "LiteRtCreateEnvironment",
                code: STATUS_UNKNOWN,
            });
        }
        Ok(Self { library, raw })
    }

    #[expect(
        unsafe_code,
        reason = "Queries LiteRtGetRuntimeAbiVersion for diagnostic version reporting"
    )]
    pub(super) fn runtime_abi_version(&self) -> Result<String, LiteRtError> {
        let mut ptr = ptr::null();
        let status = unsafe { (self.library.symbols.get_runtime_abi_version)(&mut ptr) };
        check_status("LiteRtGetRuntimeAbiVersion", status)?;
        Ok(unsafe { cstr_to_string(ptr) })
    }

    #[expect(
        unsafe_code,
        reason = "Queries LiteRtEnvironmentSupportsFP16 on a live LiteRtEnvironment"
    )]
    pub(super) fn supports_fp16(&self) -> Result<bool, LiteRtError> {
        let mut supported = false;
        let status =
            unsafe { (self.library.symbols.environment_supports_fp16)(self.raw, &mut supported) };
        check_status("LiteRtEnvironmentSupportsFP16", status)?;
        Ok(supported)
    }
}

pub(super) struct Model {
    env: Arc<Environment>,
    raw: RawModel,
    #[cfg(any(target_os = "android", all(test, unix)))]
    _backing: Option<Arc<super::chunks::MappedModel>>,
}

impl fmt::Debug for Model {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Model").finish_non_exhaustive()
    }
}

#[expect(
    unsafe_code,
    reason = "LiteRtModel handle ownership can be transferred across threads"
)]
unsafe impl Send for Model {}

impl Drop for Model {
    #[expect(
        unsafe_code,
        reason = "Destroys the owned LiteRtModel handle before releasing its Environment"
    )]
    fn drop(&mut self) {
        if !self.raw.is_null() {
            unsafe {
                (self.env.library.symbols.destroy_model)(self.raw);
            }
        }
    }
}

impl Model {
    #[expect(
        unsafe_code,
        reason = "Loads a model file via LiteRtCreateModelFromFile"
    )]
    pub(super) fn from_file(env: Arc<Environment>, model_path: &str) -> Result<Self, LiteRtError> {
        let c_path = to_cstring(model_path, "model path")?;
        let mut raw = ptr::null_mut();
        let status = unsafe {
            (env.library.symbols.create_model_from_file)(env.raw, c_path.as_ptr(), &mut raw)
        };
        check_status("LiteRtCreateModelFromFile", status)?;
        if raw.is_null() {
            return Err(LiteRtError::Status {
                operation: "LiteRtCreateModelFromFile",
                code: STATUS_UNKNOWN,
            });
        }
        Ok(Self {
            env,
            raw,
            #[cfg(any(target_os = "android", all(test, unix)))]
            _backing: None,
        })
    }

    #[cfg(any(target_os = "android", all(test, unix)))]
    #[expect(
        unsafe_code,
        reason = "The shared mapping outlives the LiteRT model that borrows its bytes"
    )]
    pub(super) fn from_buffer(
        env: Arc<Environment>,
        backing: Arc<super::chunks::MappedModel>,
        offset: usize,
    ) -> Result<Self, LiteRtError> {
        let create_model: unsafe extern "C" fn(
            RawEnvironment,
            *const c_void,
            usize,
            *mut RawModel,
        ) -> i32 = unsafe { load_symbol(&env.library.library, b"LiteRtCreateModelFromBuffer\0")? };
        let (ptr, len) = backing.stage_buffer(offset);
        let mut raw = ptr::null_mut();
        let status = unsafe { create_model(env.raw, ptr, len, &mut raw) };
        check_status("LiteRtCreateModelFromBuffer", status)?;
        if raw.is_null() {
            return Err(LiteRtError::Status {
                operation: "LiteRtCreateModelFromBuffer",
                code: STATUS_UNKNOWN,
            });
        }
        Ok(Self {
            env,
            raw,
            _backing: Some(backing),
        })
    }

    #[expect(
        unsafe_code,
        reason = "Inspects LiteRtTensor name and ranked tensor type on a live LiteRtModel"
    )]
    unsafe fn inspect_tensor(
        &self,
        tensor: RawTensor,
        fallback_name: Option<String>,
    ) -> Result<TensorSpec, LiteRtError> {
        let symbols = &self.env.library.symbols;
        let name = match fallback_name {
            Some(name) if !name.is_empty() => name,
            _ => {
                let mut name_ptr = ptr::null();
                let status = unsafe { (symbols.get_tensor_name)(tensor, &mut name_ptr) };
                check_status("LiteRtGetTensorName", status)?;
                unsafe { cstr_to_string(name_ptr) }
            }
        };

        let mut type_id = -1;
        let status = unsafe { (symbols.get_tensor_type_id)(tensor, &mut type_id) };
        check_status("LiteRtGetTensorTypeId", status)?;
        if type_id != TENSOR_TYPE_RANKED {
            return Err(LiteRtError::Unsupported(format!(
                "LiteRT tensor '{name}' is not a ranked tensor (type id {type_id})"
            )));
        }

        let mut ranked = LiteRtRankedTensorType {
            element_type: 0,
            layout: LiteRtLayout::zeroed(),
        };
        let status = unsafe { (symbols.get_ranked_tensor_type)(tensor, &mut ranked) };
        check_status("LiteRtGetRankedTensorType", status)?;

        Ok(TensorSpec {
            name,
            element_type: ElementType::from_raw(ranked.element_type),
            dims: ranked.layout.dims(),
        })
    }

    #[expect(
        unsafe_code,
        reason = "Queries model signature and subgraph tensor metadata through LiteRT C inspection APIs"
    )]
    pub(super) fn io_specs(&self) -> Result<(Vec<TensorSpec>, Vec<TensorSpec>), LiteRtError> {
        let symbols = &self.env.library.symbols;
        let mut num_signatures = 0usize;
        let status = unsafe { (symbols.get_num_model_signatures)(self.raw, &mut num_signatures) };
        check_status("LiteRtGetNumModelSignatures", status)?;

        if num_signatures > 0 {
            let mut signature = ptr::null_mut();
            let status = unsafe { (symbols.get_model_signature)(self.raw, 0, &mut signature) };
            check_status("LiteRtGetModelSignature", status)?;

            let mut num_inputs = 0usize;
            let status = unsafe { (symbols.get_num_signature_inputs)(signature, &mut num_inputs) };
            check_status("LiteRtGetNumSignatureInputs", status)?;
            let mut inputs = Vec::with_capacity(num_inputs);
            for index in 0..num_inputs {
                let mut name_ptr = ptr::null();
                let status =
                    unsafe { (symbols.get_signature_input_name)(signature, index, &mut name_ptr) };
                check_status("LiteRtGetSignatureInputName", status)?;
                let mut tensor = ptr::null_mut();
                let status = unsafe {
                    (symbols.get_signature_input_tensor_by_index)(signature, index, &mut tensor)
                };
                check_status("LiteRtGetSignatureInputTensorByIndex", status)?;
                let spec = unsafe { self.inspect_tensor(tensor, Some(cstr_to_string(name_ptr))) }?;
                inputs.push(spec);
            }

            let mut num_outputs = 0usize;
            let status =
                unsafe { (symbols.get_num_signature_outputs)(signature, &mut num_outputs) };
            check_status("LiteRtGetNumSignatureOutputs", status)?;
            let mut outputs = Vec::with_capacity(num_outputs);
            for index in 0..num_outputs {
                let mut name_ptr = ptr::null();
                let status =
                    unsafe { (symbols.get_signature_output_name)(signature, index, &mut name_ptr) };
                check_status("LiteRtGetSignatureOutputName", status)?;
                let mut tensor = ptr::null_mut();
                let status = unsafe {
                    (symbols.get_signature_output_tensor_by_index)(signature, index, &mut tensor)
                };
                check_status("LiteRtGetSignatureOutputTensorByIndex", status)?;
                let spec = unsafe { self.inspect_tensor(tensor, Some(cstr_to_string(name_ptr))) }?;
                outputs.push(spec);
            }

            return Ok((inputs, outputs));
        }

        let mut main_index = 0usize;
        let status = unsafe { (symbols.get_main_model_subgraph_index)(self.raw, &mut main_index) };
        check_status("LiteRtGetMainModelSubgraphIndex", status)?;

        let mut subgraph = ptr::null_mut();
        let status = unsafe { (symbols.get_model_subgraph)(self.raw, main_index, &mut subgraph) };
        check_status("LiteRtGetModelSubgraph", status)?;

        let mut num_inputs = 0usize;
        let status = unsafe { (symbols.get_num_subgraph_inputs)(subgraph, &mut num_inputs) };
        check_status("LiteRtGetNumSubgraphInputs", status)?;
        let mut inputs = Vec::with_capacity(num_inputs);
        for index in 0..num_inputs {
            let mut tensor = ptr::null_mut();
            let status = unsafe { (symbols.get_subgraph_input)(subgraph, index, &mut tensor) };
            check_status("LiteRtGetSubgraphInput", status)?;
            inputs.push(unsafe { self.inspect_tensor(tensor, None) }?);
        }

        let mut num_outputs = 0usize;
        let status = unsafe { (symbols.get_num_subgraph_outputs)(subgraph, &mut num_outputs) };
        check_status("LiteRtGetNumSubgraphOutputs", status)?;
        let mut outputs = Vec::with_capacity(num_outputs);
        for index in 0..num_outputs {
            let mut tensor = ptr::null_mut();
            let status = unsafe { (symbols.get_subgraph_output)(subgraph, index, &mut tensor) };
            check_status("LiteRtGetSubgraphOutput", status)?;
            outputs.push(unsafe { self.inspect_tensor(tensor, None) }?);
        }

        Ok((inputs, outputs))
    }
}

#[expect(
    unsafe_code,
    reason = "Destructor callback invoked by LiteRT opaque options to free a CString payload"
)]
unsafe extern "C" fn drop_cstring_payload(ptr: *mut c_void) {
    if !ptr.is_null() {
        drop(unsafe { CString::from_raw(ptr.cast::<c_char>()) });
    }
}

pub(super) struct CompilationOptions {
    library: Arc<LiteRtLibrary>,
    raw: RawOptions,
}

impl fmt::Debug for CompilationOptions {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("CompilationOptions").finish_non_exhaustive()
    }
}

impl Drop for CompilationOptions {
    #[expect(
        unsafe_code,
        reason = "Frees the owned LiteRtOptions handle via LiteRtDestroyOptions"
    )]
    fn drop(&mut self) {
        if !self.raw.is_null() {
            unsafe {
                (self.library.symbols.destroy_options)(self.raw);
            }
        }
    }
}

impl CompilationOptions {
    #[expect(
        unsafe_code,
        reason = "Creates a LiteRtOptions handle via LiteRtCreateOptions"
    )]
    pub(super) fn create(library: Arc<LiteRtLibrary>) -> Result<Self, LiteRtError> {
        let mut raw = ptr::null_mut();
        let status = unsafe { (library.symbols.create_options)(&mut raw) };
        check_status("LiteRtCreateOptions", status)?;
        if raw.is_null() {
            return Err(LiteRtError::Status {
                operation: "LiteRtCreateOptions",
                code: STATUS_UNKNOWN,
            });
        }
        Ok(Self { library, raw })
    }

    #[expect(unsafe_code, reason = "Sets hardware accelerators on LiteRtOptions")]
    pub(super) fn set_hardware_accelerators(
        &mut self,
        accelerators: HardwareAccelerators,
    ) -> Result<(), LiteRtError> {
        let status = unsafe {
            (self.library.symbols.set_options_hardware_accelerators)(self.raw, accelerators.0)
        };
        check_status("LiteRtSetOptionsHardwareAccelerators", status)
    }

    #[expect(
        unsafe_code,
        reason = "Transfers ownership of an opaque TOML payload CString into LiteRtOptions with a destructor"
    )]
    pub(super) fn add_opaque_toml(
        &mut self,
        identifier: &str,
        toml_payload: &str,
    ) -> Result<(), LiteRtError> {
        let c_identifier = to_cstring(identifier, "opaque option identifier")?;
        let c_payload = to_cstring(toml_payload, "opaque option payload")?;
        let raw_payload = c_payload.into_raw().cast::<c_void>();

        let mut opaque = ptr::null_mut();
        let create_status = unsafe {
            (self.library.symbols.create_opaque_options)(
                c_identifier.as_ptr(),
                raw_payload,
                Some(drop_cstring_payload),
                &mut opaque,
            )
        };
        if create_status != STATUS_OK {
            unsafe {
                drop_cstring_payload(raw_payload);
            }
            return Err(LiteRtError::Status {
                operation: "LiteRtCreateOpaqueOptions",
                code: create_status,
            });
        }

        let add_status = unsafe { (self.library.symbols.add_opaque_options)(self.raw, opaque) };
        if add_status != STATUS_OK {
            unsafe {
                (self.library.symbols.destroy_opaque_options)(opaque);
            }
            return Err(LiteRtError::Status {
                operation: "LiteRtAddOpaqueOptions",
                code: add_status,
            });
        }

        Ok(())
    }
}

pub(super) struct CompiledModel {
    model: Model,
    raw: RawCompiledModel,
}

impl fmt::Debug for CompiledModel {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("CompiledModel").finish_non_exhaustive()
    }
}

#[expect(
    unsafe_code,
    reason = "LiteRtCompiledModel ownership can move across threads with synchronized mutable inference access"
)]
unsafe impl Send for CompiledModel {}

impl Drop for CompiledModel {
    #[expect(
        unsafe_code,
        reason = "Destroys the owned LiteRtCompiledModel before dropping its Model and Environment"
    )]
    fn drop(&mut self) {
        if !self.raw.is_null() {
            unsafe {
                (self.model.env.library.symbols.destroy_compiled_model)(self.raw);
            }
        }
    }
}

impl CompiledModel {
    #[expect(
        unsafe_code,
        reason = "Creates a LiteRtCompiledModel from live Environment, Model, and optional CompilationOptions handles"
    )]
    pub(super) fn create(
        model: Model,
        options: Option<&CompilationOptions>,
    ) -> Result<Self, LiteRtError> {
        let mut raw = ptr::null_mut();
        let raw_options = options.map_or(ptr::null_mut(), |options| options.raw);
        let status = unsafe {
            (model.env.library.symbols.create_compiled_model)(
                model.env.raw,
                model.raw,
                raw_options,
                &mut raw,
            )
        };
        check_status("LiteRtCreateCompiledModel", status)?;
        if raw.is_null() {
            return Err(LiteRtError::Status {
                operation: "LiteRtCreateCompiledModel",
                code: STATUS_UNKNOWN,
            });
        }
        Ok(Self { model, raw })
    }

    #[expect(unsafe_code, reason = "Queries LiteRtCompiledModelIsFullyAccelerated")]
    pub(super) fn is_fully_accelerated(&self) -> Result<bool, LiteRtError> {
        let mut accelerated = false;
        let status = unsafe {
            (self
                .model
                .env
                .library
                .symbols
                .compiled_model_is_fully_accelerated)(self.raw, &mut accelerated)
        };
        check_status("LiteRtCompiledModelIsFullyAccelerated", status)?;
        Ok(accelerated)
    }

    #[expect(
        unsafe_code,
        reason = "Queries LiteRtCompiledModelIsNonCpuFullyAccelerated"
    )]
    pub(super) fn is_non_cpu_fully_accelerated(&self) -> Result<bool, LiteRtError> {
        let mut non_cpu = false;
        let status = unsafe {
            (self
                .model
                .env
                .library
                .symbols
                .compiled_model_is_non_cpu_fully_accelerated)(self.raw, &mut non_cpu)
        };
        check_status("LiteRtCompiledModelIsNonCpuFullyAccelerated", status)?;
        Ok(non_cpu)
    }

    #[expect(
        unsafe_code,
        reason = "Queries LiteRtGetCompiledModelInputTensorLayout"
    )]
    pub(super) fn input_tensor_layout(
        &self,
        signature_index: usize,
        input_index: usize,
    ) -> Result<LiteRtLayout, LiteRtError> {
        let mut layout = LiteRtLayout::zeroed();
        let status = unsafe {
            (self
                .model
                .env
                .library
                .symbols
                .get_compiled_model_input_tensor_layout)(
                self.raw,
                signature_index,
                input_index,
                &mut layout,
            )
        };
        check_status("LiteRtGetCompiledModelInputTensorLayout", status)?;
        Ok(layout)
    }

    #[expect(
        unsafe_code,
        reason = "Queries LiteRtGetCompiledModelOutputTensorLayouts into a caller-allocated slice"
    )]
    pub(super) fn output_tensor_layouts(
        &self,
        signature_index: usize,
        num_outputs: usize,
        update_allocation: bool,
    ) -> Result<Vec<LiteRtLayout>, LiteRtError> {
        if num_outputs == 0 {
            return Ok(Vec::new());
        }
        let mut layouts = vec![LiteRtLayout::zeroed(); num_outputs];
        let status = unsafe {
            (self
                .model
                .env
                .library
                .symbols
                .get_compiled_model_output_tensor_layouts)(
                self.raw,
                signature_index,
                num_outputs,
                layouts.as_mut_ptr(),
                update_allocation,
            )
        };
        check_status("LiteRtGetCompiledModelOutputTensorLayouts", status)?;
        Ok(layouts)
    }

    #[expect(
        unsafe_code,
        reason = "Resizes an input tensor via LiteRtCompiledModelResizeInputTensor or its non-strict variant"
    )]
    pub(super) fn resize_input_tensor(
        &mut self,
        signature_index: usize,
        input_index: usize,
        dims: &[i32],
    ) -> Result<(), LiteRtError> {
        let symbols = &self.model.env.library.symbols;
        let strict_status = unsafe {
            (symbols.compiled_model_resize_input_tensor)(
                self.raw,
                signature_index,
                input_index,
                dims.as_ptr(),
                dims.len(),
            )
        };
        if strict_status == STATUS_OK {
            return Ok(());
        }
        let non_strict_status = unsafe {
            (symbols.compiled_model_resize_input_tensor_non_strict)(
                self.raw,
                signature_index,
                input_index,
                dims.as_ptr(),
                dims.len(),
            )
        };
        check_status(
            "LiteRtCompiledModelResizeInputTensorNonStrict",
            non_strict_status,
        )
    }

    #[expect(
        unsafe_code,
        reason = "Queries runtime-owned compiled input buffer requirements"
    )]
    fn input_buffer_requirements(
        &self,
        signature_index: usize,
        input_index: usize,
    ) -> Result<RawTensorBufferRequirements, LiteRtError> {
        let symbols = &self.model.env.library.symbols;
        let mut requirements = ptr::null_mut();
        let status = unsafe {
            (symbols.get_compiled_model_input_buffer_requirements)(
                self.raw,
                signature_index,
                input_index,
                &mut requirements,
            )
        };
        check_status("LiteRtGetCompiledModelInputBufferRequirements", status)?;
        if requirements.is_null() {
            return Err(LiteRtError::Status {
                operation: "LiteRtGetCompiledModelInputBufferRequirements",
                code: STATUS_UNKNOWN,
            });
        }
        Ok(requirements)
    }

    #[expect(
        unsafe_code,
        reason = "Creates a managed LiteRtTensorBuffer for a compiled input"
    )]
    pub(super) fn create_input_buffer(
        &self,
        signature_index: usize,
        input_index: usize,
        tensor_type: &LiteRtRankedTensorType,
    ) -> Result<TensorBuffer, LiteRtError> {
        let requirements = self.input_buffer_requirements(signature_index, input_index)?;
        let mut buffer = ptr::null_mut();
        let status = unsafe {
            (self
                .model
                .env
                .library
                .symbols
                .create_managed_tensor_buffer_from_requirements)(
                self.model.env.raw,
                tensor_type,
                requirements,
                &mut buffer,
            )
        };
        check_status("LiteRtCreateManagedTensorBufferFromRequirements", status)?;
        if buffer.is_null() {
            return Err(LiteRtError::Status {
                operation: "LiteRtCreateManagedTensorBufferFromRequirements",
                code: STATUS_UNKNOWN,
            });
        }
        Ok(TensorBuffer {
            env: Arc::clone(&self.model.env),
            raw: buffer,
        })
    }

    #[cfg(any(target_os = "android", all(test, unix)))]
    #[expect(
        unsafe_code,
        reason = "Checks the LiteRT type, capacity, and strides of a shared input"
    )]
    pub(super) fn validate_input_buffer(
        &self,
        signature_index: usize,
        input_index: usize,
        expected_type: &LiteRtRankedTensorType,
        buffer: &TensorBuffer,
    ) -> Result<(), LiteRtError> {
        if !Arc::ptr_eq(&self.model.env, &buffer.env) {
            return Err(LiteRtError::InvalidInput(format!(
                "LiteRT input {input_index} buffer belongs to a different environment"
            )));
        }

        let actual_type = buffer.tensor_type()?;
        if actual_type.element_type != expected_type.element_type
            || actual_type.layout.rank() != expected_type.layout.rank()
            || actual_type.layout.rank() > LITERT_TENSOR_MAX_RANK
            || actual_type.layout.dims() != expected_type.layout.dims()
        {
            return Err(LiteRtError::InvalidInput(format!(
                "LiteRT input {input_index} expects {expected_type:?}, got {actual_type:?}"
            )));
        }

        let library = &self.model.env.library;
        let symbols = library
            .shared_buffer_symbols
            .get_or_init(|| SharedBufferSymbols::load(&library.library))
            .as_ref()
            .map_err(Clone::clone)?;
        let requirements = self.input_buffer_requirements(signature_index, input_index)?;
        let mut buffer_type = 0;
        let status = unsafe { (symbols.get_tensor_buffer_type)(buffer.raw, &mut buffer_type) };
        check_status("LiteRtGetTensorBufferType", status)?;
        if !symbols.supports_buffer_type(requirements, buffer_type)? {
            return Err(LiteRtError::Unsupported(format!(
                "LiteRT input {input_index} does not support tensor buffer type {buffer_type}"
            )));
        }

        let mut buffer_size = 0;
        let mut required_size = 0;
        let status = unsafe { (symbols.get_tensor_buffer_size)(buffer.raw, &mut buffer_size) };
        check_status("LiteRtGetTensorBufferSize", status)?;
        let status = unsafe { (symbols.get_required_size)(requirements, &mut required_size) };
        check_status("LiteRtGetTensorBufferRequirementsBufferSize", status)?;
        if buffer_size < required_size {
            return Err(LiteRtError::Unsupported(format!(
                "LiteRT input {input_index} needs {required_size} bytes, got {buffer_size}"
            )));
        }

        let mut count = 0;
        let mut strides = ptr::null();
        let status =
            unsafe { (symbols.get_required_strides)(requirements, &mut count, &mut strides) };
        check_status("LiteRtGetTensorBufferRequirementsStrides", status)?;
        let required_strides = match usize::try_from(count) {
            Ok(0) => expected_type.layout.active_strides().unwrap_or_default(),
            Ok(count) if count <= LITERT_TENSOR_MAX_RANK && !strides.is_null() => unsafe {
                std::slice::from_raw_parts(strides, count)
            },
            _ => {
                return Err(LiteRtError::Status {
                    operation: "LiteRtGetTensorBufferRequirementsStrides",
                    code: STATUS_UNKNOWN,
                });
            }
        };
        let actual_strides = actual_type.layout.active_strides().unwrap_or_default();
        if !compatible_strides(actual_strides, required_strides) {
            return Err(LiteRtError::Unsupported(format!(
                "LiteRT input {input_index} requires strides {required_strides:?}, got {actual_strides:?}"
            )));
        }
        Ok(())
    }

    #[expect(
        unsafe_code,
        reason = "Queries compiled output requirements and creates a managed LiteRtTensorBuffer"
    )]
    pub(super) fn create_output_buffer(
        &self,
        signature_index: usize,
        output_index: usize,
        tensor_type: &LiteRtRankedTensorType,
    ) -> Result<TensorBuffer, LiteRtError> {
        let symbols = &self.model.env.library.symbols;
        let mut requirements = ptr::null_mut();
        let status = unsafe {
            (symbols.get_compiled_model_output_buffer_requirements)(
                self.raw,
                signature_index,
                output_index,
                &mut requirements,
            )
        };
        check_status("LiteRtGetCompiledModelOutputBufferRequirements", status)?;

        let mut buffer = ptr::null_mut();
        let status = unsafe {
            (symbols.create_managed_tensor_buffer_from_requirements)(
                self.model.env.raw,
                tensor_type,
                requirements,
                &mut buffer,
            )
        };
        check_status("LiteRtCreateManagedTensorBufferFromRequirements", status)?;
        if buffer.is_null() {
            return Err(LiteRtError::Status {
                operation: "LiteRtCreateManagedTensorBufferFromRequirements",
                code: STATUS_UNKNOWN,
            });
        }
        Ok(TensorBuffer {
            env: Arc::clone(&self.model.env),
            raw: buffer,
        })
    }

    pub(super) fn run(
        &mut self,
        signature_index: usize,
        input_buffers: &[TensorBuffer],
        output_buffers: &mut [TensorBuffer],
    ) -> Result<(), LiteRtError> {
        self.run_sync(signature_index, input_buffers, output_buffers)
    }

    #[cfg(any(target_os = "android", all(test, unix)))]
    pub(super) fn run_shared(
        &mut self,
        signature_index: usize,
        input_buffers: &[&TensorBuffer],
        output_buffers: &mut [&mut TensorBuffer],
    ) -> Result<(), LiteRtError> {
        self.run_sync(
            signature_index,
            input_buffers.iter().copied(),
            output_buffers.iter_mut().map(|buffer| &mut **buffer),
        )
    }

    #[expect(
        unsafe_code,
        reason = "Executes synchronous inference via LiteRtRunCompiledModel with raw TensorBuffer handle arrays"
    )]
    fn run_sync<'input, 'output>(
        &mut self,
        signature_index: usize,
        input_buffers: impl IntoIterator<Item = &'input TensorBuffer>,
        output_buffers: impl IntoIterator<Item = &'output mut TensorBuffer>,
    ) -> Result<(), LiteRtError> {
        let mut raw_inputs: Vec<_> = input_buffers.into_iter().map(|buffer| buffer.raw).collect();
        let mut raw_outputs: Vec<_> = output_buffers
            .into_iter()
            .map(|buffer| buffer.raw)
            .collect();
        let status = unsafe {
            (self.model.env.library.symbols.run_compiled_model)(
                self.raw,
                signature_index,
                raw_inputs.len(),
                raw_inputs.as_mut_ptr(),
                raw_outputs.len(),
                raw_outputs.as_mut_ptr(),
            )
        };
        check_status("LiteRtRunCompiledModel", status)
    }

    #[cfg(any(target_os = "android", all(test, unix)))]
    #[expect(
        unsafe_code,
        reason = "Submits asynchronous LiteRT inference with borrowed buffers"
    )]
    pub(super) fn run_and_wait(
        &mut self,
        signature_index: usize,
        input_buffers: &[&TensorBuffer],
        output_buffers: &mut [&mut TensorBuffer],
    ) -> Result<(), LiteRtError> {
        if output_buffers.is_empty() {
            return Err(LiteRtError::InvalidInput(
                "LiteRT async execution requires an output buffer".into(),
            ));
        }

        let library = &self.model.env.library;
        let symbols = library
            .async_symbols
            .get_or_init(|| AsyncSymbols::load(&library.library))
            .as_ref()
            .map_err(Clone::clone)?;
        let mut raw_inputs: Vec<_> = input_buffers.iter().map(|buffer| buffer.raw).collect();
        let mut raw_outputs: Vec<_> = output_buffers.iter().map(|buffer| buffer.raw).collect();
        let mut events = OutputEvents {
            symbols,
            buffers: output_buffers,
        };
        let mut ran_async = false;
        let status = unsafe {
            (symbols.run_compiled_model_async)(
                self.raw,
                signature_index,
                raw_inputs.len(),
                raw_inputs.as_mut_ptr(),
                raw_outputs.len(),
                raw_outputs.as_mut_ptr(),
                &mut ran_async,
            )
        };
        let completion = events.finish();
        check_status("LiteRtRunCompiledModelAsync", status)?;
        let had_event = completion?;
        if ran_async && !had_event {
            return Err(LiteRtError::Unsupported(
                "LiteRT did not provide asynchronous output completion events".into(),
            ));
        }
        Ok(())
    }
}

#[cfg(any(target_os = "android", all(test, unix)))]
struct OutputEvents<'borrow, 'buffer> {
    symbols: &'borrow AsyncSymbols,
    buffers: &'borrow mut [&'buffer mut TensorBuffer],
}

#[cfg(any(target_os = "android", all(test, unix)))]
impl OutputEvents<'_, '_> {
    fn finish(&mut self) -> Result<bool, LiteRtError> {
        let mut completed = false;
        let mut failure = None;
        for buffer in std::mem::take(&mut self.buffers) {
            match self.symbols.wait_and_clear_event(buffer) {
                Ok(had_event) => completed |= had_event,
                Err(error) => {
                    failure.get_or_insert(error);
                }
            }
        }
        failure.map_or(Ok(completed), Err)
    }
}

#[cfg(any(target_os = "android", all(test, unix)))]
impl Drop for OutputEvents<'_, '_> {
    fn drop(&mut self) {
        let _ = self.finish();
    }
}

#[cfg(any(target_os = "android", all(test, unix)))]
impl AsyncSymbols {
    #[expect(
        unsafe_code,
        reason = "Waits for and clears the output event owned by a LiteRT buffer"
    )]
    fn wait_and_clear_event(&self, buffer: &mut TensorBuffer) -> Result<bool, LiteRtError> {
        let mut has_event = false;
        let status = unsafe { (self.has_tensor_buffer_event)(buffer.raw, &mut has_event) };
        check_status("LiteRtHasTensorBufferEvent", status)?;
        if !has_event {
            return Ok(false);
        }

        let mut event = ptr::null_mut();
        let status = unsafe { (self.get_tensor_buffer_event)(buffer.raw, &mut event) };
        check_status("LiteRtGetTensorBufferEvent", status)?;
        if event.is_null() {
            return Err(LiteRtError::Status {
                operation: "LiteRtGetTensorBufferEvent",
                code: STATUS_UNKNOWN,
            });
        }
        wait_for_completion(|timeout| unsafe { (self.wait_event)(event, timeout) })?;
        let status = unsafe { (self.clear_tensor_buffer_event)(buffer.raw) };
        check_status("LiteRtClearTensorBufferEvent", status)?;
        Ok(true)
    }
}

#[cfg(any(target_os = "android", test))]
fn wait_for_completion(mut wait: impl FnMut(i64) -> i32) -> Result<(), LiteRtError> {
    loop {
        let status = wait(-1);
        if status != STATUS_TIMEOUT_EXPIRED {
            return check_status("LiteRtWaitEvent", status);
        }
    }
}

#[cfg(any(target_os = "android", test))]
fn compatible_strides(actual: &[u32], required: &[u32]) -> bool {
    actual == required || actual.iter().chain(required).all(|&stride| stride == 0)
}

pub(super) struct TensorBuffer {
    env: Arc<Environment>,
    raw: RawTensorBuffer,
}

impl fmt::Debug for TensorBuffer {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("TensorBuffer").finish_non_exhaustive()
    }
}

#[expect(
    unsafe_code,
    reason = "LiteRtTensorBuffer handles are exclusively locked on access and safe to move across threads"
)]
unsafe impl Send for TensorBuffer {}

impl Drop for TensorBuffer {
    #[expect(
        unsafe_code,
        reason = "Destroys the owned LiteRtTensorBuffer handle via LiteRtDestroyTensorBuffer"
    )]
    fn drop(&mut self) {
        if !self.raw.is_null() {
            unsafe {
                (self.env.library.symbols.destroy_tensor_buffer)(self.raw);
            }
        }
    }
}

struct LockGuard<'a> {
    buffer: &'a TensorBuffer,
    unlocked: bool,
    _not_send: PhantomData<Cell<()>>,
}

impl LockGuard<'_> {
    #[expect(
        unsafe_code,
        reason = "Unlocks a host-mapped LiteRtTensorBuffer and returns its status to the caller"
    )]
    fn unlock(mut self) -> Result<(), LiteRtError> {
        self.unlocked = true;
        let status =
            unsafe { (self.buffer.env.library.symbols.unlock_tensor_buffer)(self.buffer.raw) };
        check_status("LiteRtUnlockTensorBuffer", status)
    }
}

impl Drop for LockGuard<'_> {
    #[expect(
        unsafe_code,
        reason = "Ensures LiteRtUnlockTensorBuffer runs on scope exit or panic"
    )]
    fn drop(&mut self) {
        if !self.unlocked {
            unsafe {
                let _ = (self.buffer.env.library.symbols.unlock_tensor_buffer)(self.buffer.raw);
            }
        }
    }
}

impl TensorBuffer {
    #[expect(unsafe_code, reason = "Queries LiteRtGetTensorBufferTensorType")]
    pub(super) fn tensor_type(&self) -> Result<LiteRtRankedTensorType, LiteRtError> {
        let mut tensor_type = LiteRtRankedTensorType {
            element_type: 0,
            layout: LiteRtLayout::zeroed(),
        };
        let status = unsafe {
            (self.env.library.symbols.get_tensor_buffer_tensor_type)(self.raw, &mut tensor_type)
        };
        check_status("LiteRtGetTensorBufferTensorType", status)?;
        Ok(tensor_type)
    }

    #[expect(unsafe_code, reason = "Queries LiteRtGetTensorBufferPackedSize")]
    pub(super) fn packed_size(&self) -> Result<usize, LiteRtError> {
        let mut size = 0usize;
        let status = unsafe {
            (self.env.library.symbols.get_tensor_buffer_packed_size)(self.raw, &mut size)
        };
        check_status("LiteRtGetTensorBufferPackedSize", status)?;
        Ok(size)
    }

    pub(super) fn write_bytes(&mut self, bytes: &[u8]) -> Result<(), LiteRtError> {
        self.write_with(bytes.len(), |dst| dst.copy_from_slice(bytes))
    }

    pub(super) fn write_f32(&mut self, values: &[f32]) -> Result<(), LiteRtError> {
        self.write_with(size_of_val(values), |dst| {
            for (chunk, value) in dst.as_chunks_mut::<4>().0.iter_mut().zip(values) {
                *chunk = value.to_le_bytes();
            }
        })
    }

    #[expect(
        unsafe_code,
        reason = "Maps a LiteRtTensorBuffer for host writing and fills input bytes before unlocking"
    )]
    fn write_with(&mut self, len: usize, fill: impl FnOnce(&mut [u8])) -> Result<(), LiteRtError> {
        let packed_size = self.packed_size()?;
        if len != packed_size {
            return Err(LiteRtError::InvalidInput(format!(
                "input byte count {len} does not match tensor buffer packed size {packed_size}"
            )));
        }
        if packed_size == 0 {
            return Ok(());
        }

        let mut host_addr = ptr::null_mut();
        let status = unsafe {
            (self.env.library.symbols.lock_tensor_buffer)(self.raw, &mut host_addr, LOCK_MODE_WRITE)
        };
        check_status("LiteRtLockTensorBuffer", status)?;
        if host_addr.is_null() {
            unsafe {
                let _ = (self.env.library.symbols.unlock_tensor_buffer)(self.raw);
            }
            return Err(LiteRtError::Status {
                operation: "LiteRtLockTensorBuffer",
                code: STATUS_UNKNOWN,
            });
        }
        let guard = LockGuard {
            buffer: self,
            unlocked: false,
            _not_send: PhantomData,
        };
        let dst = unsafe { std::slice::from_raw_parts_mut(host_addr.cast::<u8>(), packed_size) };
        fill(dst);
        guard.unlock()
    }

    #[expect(
        unsafe_code,
        reason = "Maps a LiteRtTensorBuffer for host reading with RAII unlock before returning"
    )]
    pub(super) fn with_locked_bytes<R>(
        &self,
        consume: impl FnOnce(&[u8]) -> R,
    ) -> Result<R, LiteRtError> {
        let packed_size = self.packed_size()?;
        if packed_size == 0 {
            return Ok(consume(&[]));
        }

        let mut host_addr = ptr::null_mut();
        let status = unsafe {
            (self.env.library.symbols.lock_tensor_buffer)(self.raw, &mut host_addr, LOCK_MODE_READ)
        };
        check_status("LiteRtLockTensorBuffer", status)?;
        if host_addr.is_null() {
            unsafe {
                let _ = (self.env.library.symbols.unlock_tensor_buffer)(self.raw);
            }
            return Err(LiteRtError::Status {
                operation: "LiteRtLockTensorBuffer",
                code: STATUS_UNKNOWN,
            });
        }
        let guard = LockGuard {
            buffer: self,
            unlocked: false,
            _not_send: PhantomData,
        };
        let src = unsafe { std::slice::from_raw_parts(host_addr.cast::<u8>(), packed_size) };
        let result = consume(src);
        guard.unlock()?;
        Ok(result)
    }

    pub(super) fn read_bytes(&self) -> Result<Vec<u8>, LiteRtError> {
        self.with_locked_bytes(<[u8]>::to_vec)
    }

    #[expect(
        unsafe_code,
        reason = "Zero-copy aligns a host-locked byte slice to f32 (every 4-byte bit pattern is valid for f32) with an unaligned fallback copy"
    )]
    pub(super) fn with_locked_f32<R>(
        &self,
        consume: impl FnOnce(Cow<'_, [f32]>) -> R,
    ) -> Result<R, LiteRtError> {
        self.with_locked_bytes(|bytes| {
            if !bytes.len().is_multiple_of(size_of::<f32>()) {
                return Err(LiteRtError::InvalidInput(format!(
                    "LiteRT f32 output byte length {} is not a multiple of 4",
                    bytes.len()
                )));
            }
            let (prefix, aligned, suffix) = unsafe { bytes.align_to::<f32>() };
            if prefix.is_empty() && suffix.is_empty() {
                Ok(consume(Cow::Borrowed(aligned)))
            } else {
                let (chunks, _) = bytes.as_chunks::<4>();
                let mut owned = Vec::with_capacity(chunks.len());
                for chunk in chunks {
                    owned.push(f32::from_le_bytes(*chunk));
                }
                Ok(consume(Cow::Owned(owned)))
            }
        })?
    }

    #[expect(
        unsafe_code,
        reason = "Zero-copy aligns a host-locked byte slice to half::f16 (every 2-byte bit pattern is valid) with an unaligned fallback copy"
    )]
    pub(super) fn with_locked_f16<R>(
        &self,
        consume: impl FnOnce(Cow<'_, [half::f16]>) -> R,
    ) -> Result<R, LiteRtError> {
        self.with_locked_bytes(|bytes| {
            if !bytes.len().is_multiple_of(size_of::<half::f16>()) {
                return Err(LiteRtError::InvalidInput(format!(
                    "LiteRT f16 output byte length {} is not a multiple of 2",
                    bytes.len()
                )));
            }
            let (prefix, aligned, suffix) = unsafe { bytes.align_to::<half::f16>() };
            if prefix.is_empty() && suffix.is_empty() {
                Ok(consume(Cow::Borrowed(aligned)))
            } else {
                let (chunks, _) = bytes.as_chunks::<2>();
                let mut owned = Vec::with_capacity(chunks.len());
                for chunk in chunks {
                    owned.push(half::f16::from_bits(u16::from_le_bytes(*chunk)));
                }
                Ok(consume(Cow::Owned(owned)))
            }
        })?
    }
}

#[cfg(test)]
mod tests {
    use super::{
        ElementType, Environment, HardwareAccelerators, LiteRtError, LiteRtLayout, LiteRtLibrary,
        LiteRtRankedTensorType, STATUS_COMPILATION, STATUS_INVALID_FLATBUFFER,
        STATUS_RUNTIME_FAILURE, STATUS_UNSUPPORTED, status_description,
    };

    #[test]
    fn event_timeout_keeps_waiting_for_completion() {
        let mut results = [super::STATUS_TIMEOUT_EXPIRED, super::STATUS_OK].into_iter();
        super::wait_for_completion(|timeout| {
            assert_eq!(timeout, -1);
            results.next().unwrap()
        })
        .unwrap();
        assert_eq!(results.len(), 0);
        assert!(super::wait_for_completion(|_| STATUS_RUNTIME_FAILURE).is_err());
    }

    #[test]
    fn implicit_zero_strides_are_compatible_across_different_ranks() {
        assert!(super::compatible_strides(&[0; 4], &[0; 2]));
        assert!(super::compatible_strides(&[], &[0; 2]));
        assert!(super::compatible_strides(&[12, 3], &[12, 3]));
        assert!(!super::compatible_strides(&[12, 3], &[12, 0]));
        assert!(!super::compatible_strides(&[12, 3], &[0; 2]));
    }

    #[test]
    fn layout_bitfield_packs_rank_and_stride_flag() {
        let mut layout = LiteRtLayout::from_dims(&[1, 224, 224, 3]).unwrap();
        assert_eq!(layout.rank(), 4);
        assert!(!layout.has_strides());
        assert_eq!(layout.dims(), [1, 224, 224, 3]);

        layout.rank_and_flags |= if cfg!(target_endian = "little") {
            0x80
        } else {
            1 << 24
        };
        assert_eq!(layout.rank(), 4);
        assert!(layout.has_strides());
        assert_eq!(layout.dims(), [1, 224, 224, 3]);
    }

    #[test]
    fn layout_rejects_ranks_above_max() {
        let dims = [1i32; 9];
        assert!(matches!(
            LiteRtLayout::from_dims(&dims),
            Err(LiteRtError::InvalidInput(_))
        ));
    }

    #[test]
    fn ranked_tensor_type_and_accelerators_match_abi_values() {
        let ranked = LiteRtRankedTensorType {
            element_type: ElementType::Float16.to_raw(),
            layout: LiteRtLayout::from_dims(&[1, 3]).unwrap(),
        };
        assert_eq!(
            ElementType::from_raw(ranked.element_type),
            ElementType::Float16
        );
        assert_eq!(HardwareAccelerators::NONE.0, 0);
        assert_eq!(HardwareAccelerators::CPU.0, 1);
        assert_eq!(HardwareAccelerators::GPU.0, 2);
        assert_eq!(HardwareAccelerators::NPU.0, 4);
        assert_eq!(
            HardwareAccelerators::GPU.union(HardwareAccelerators::CPU).0,
            3
        );
    }

    #[test]
    fn status_codes_map_to_expected_classification_and_descriptions() {
        assert!(
            LiteRtError::Status {
                operation: "LiteRtCreateModelFromFile",
                code: STATUS_INVALID_FLATBUFFER,
            }
            .is_invalid_flatbuffer()
        );
        assert!(
            LiteRtError::Status {
                operation: "LiteRtRunCompiledModel",
                code: STATUS_RUNTIME_FAILURE,
            }
            .is_retryable_status()
        );
        assert!(
            LiteRtError::Status {
                operation: "LiteRtCreateCompiledModel",
                code: STATUS_COMPILATION,
            }
            .is_retryable_status()
        );
        assert!(
            !LiteRtError::Status {
                operation: "LiteRtCreateCompiledModel",
                code: STATUS_UNSUPPORTED,
            }
            .is_retryable_status()
        );
        assert_eq!(
            status_description(STATUS_INVALID_FLATBUFFER),
            "invalid flatbuffer"
        );
    }

    #[test]
    fn missing_library_returns_library_load_error() {
        let error = LiteRtLibrary::load_from_path(std::path::Path::new(
            "/nonexistent/litert/libLiteRt_missing.so",
        ))
        .unwrap_err();
        assert!(matches!(error, LiteRtError::LibraryLoad(_)));
    }

    #[test]
    #[ignore = "requires LITERT_DYLIB_PATH and ENTE_LITERT_MODEL"]
    fn smoke_test_real_litert_runtime() {
        static ENV: std::sync::OnceLock<std::sync::Arc<Environment>> = std::sync::OnceLock::new();

        let dylib = std::env::var("LITERT_DYLIB_PATH").unwrap();
        let model_path = std::env::var("ENTE_LITERT_MODEL").unwrap();
        let env = ENV.get_or_init(|| {
            let lib = std::sync::Arc::new(
                LiteRtLibrary::load_from_path(std::path::Path::new(&dylib)).unwrap(),
            );
            std::sync::Arc::new(Environment::create(lib, &[]).unwrap())
        });
        let version = env.runtime_abi_version().unwrap();
        assert!(!version.is_empty());
        let _fp16 = env.supports_fp16().unwrap();
        let model = super::Model::from_file(std::sync::Arc::clone(env), &model_path).unwrap();
        let (inputs, outputs) = model.io_specs().unwrap();
        assert!(!inputs.is_empty());
        assert!(!outputs.is_empty());

        let mut options =
            super::CompilationOptions::create(std::sync::Arc::clone(&env.library)).unwrap();
        options
            .set_hardware_accelerators(HardwareAccelerators::CPU)
            .unwrap();
        let mut compiled = super::CompiledModel::create(model, Some(&options)).unwrap();

        let mut input_buffers = Vec::with_capacity(inputs.len());
        for (i, spec) in inputs.iter().enumerate() {
            let layout = compiled.input_tensor_layout(0, i).unwrap();
            let tensor_type = LiteRtRankedTensorType {
                element_type: spec.element_type.to_raw(),
                layout,
            };
            let mut buffer = compiled.create_input_buffer(0, i, &tensor_type).unwrap();
            let packed_size = buffer.packed_size().unwrap();
            buffer.write_bytes(&vec![0_u8; packed_size]).unwrap();
            input_buffers.push(buffer);
        }

        let output_layouts = compiled
            .output_tensor_layouts(0, outputs.len(), true)
            .unwrap();
        assert_eq!(output_layouts.len(), outputs.len());
        let mut output_buffers = Vec::with_capacity(outputs.len());
        for (i, (spec, layout)) in outputs.iter().zip(output_layouts).enumerate() {
            let tensor_type = LiteRtRankedTensorType {
                element_type: spec.element_type.to_raw(),
                layout,
            };
            output_buffers.push(compiled.create_output_buffer(0, i, &tensor_type).unwrap());
        }

        compiled
            .run(0, &input_buffers, &mut output_buffers)
            .unwrap();
        #[cfg(unix)]
        {
            let inputs = input_buffers.iter().collect::<Vec<_>>();
            let mut outputs = output_buffers.iter_mut().collect::<Vec<_>>();
            compiled.run_and_wait(0, &inputs, &mut outputs).unwrap();
        }
        for buffer in &output_buffers {
            let expected_size = buffer.packed_size().unwrap();
            let bytes = buffer.read_bytes().unwrap();
            assert!(!bytes.is_empty());
            assert_eq!(bytes.len(), expected_size);
        }
    }
}
