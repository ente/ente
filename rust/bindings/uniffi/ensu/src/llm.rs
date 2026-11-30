use ente_ensu::{
    conversation::{GroundingCache, LocalTimeZone},
    llm,
};

use std::sync::Arc;
use thiserror::Error;

#[derive(Debug, Error, uniffi::Error)]
pub enum LlmError {
    #[error("Generation cancelled")]
    Cancelled,
    #[error("Insufficient memory for inference")]
    InsufficientMemory,
    #[error("Prompt length {tokens} exceeds context size {context_size}")]
    PromptTooLong { tokens: u64, context_size: u32 },
    #[error("{detail}")]
    Other { detail: String },
}

impl From<llm::Error> for LlmError {
    fn from(value: llm::Error) -> Self {
        match value {
            llm::Error::Cancelled => Self::Cancelled,
            llm::Error::InsufficientMemory => Self::InsufficientMemory,
            llm::Error::PromptTooLong {
                tokens,
                context_size,
            } => Self::PromptTooLong {
                tokens: tokens as u64,
                context_size,
            },
            error => Self::Other {
                detail: ente_core::error::chain(&error),
            },
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct LlmModelLoadParams {
    pub model_path: String,
    pub n_gpu_layers: Option<i32>,
    pub use_mmap: Option<bool>,
    pub use_mlock: Option<bool>,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct LlmContextParams {
    pub context_size: Option<i32>,
    pub n_threads: Option<i32>,
    pub n_threads_generation: Option<i32>,
    pub n_batch: Option<i32>,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct LlmExecutionParams {
    pub allow_gpu: bool,
    pub n_threads: i32,
    pub n_threads_generation: i32,
    pub batch_size: u32,
}

#[uniffi::export(foreign)]
pub trait LlmExecutionMemory: Send + Sync {
    fn available_bytes(&self) -> u64;
}

#[derive(uniffi::Object)]
pub struct LlmExecutionControl {
    handle: Arc<llm::ExecutionControl>,
}

#[uniffi::export]
impl LlmExecutionControl {
    #[uniffi::constructor]
    pub fn new(memory: Arc<dyn LlmExecutionMemory>) -> Arc<Self> {
        Arc::new(Self {
            handle: Arc::new(llm::ExecutionControl::new(move || memory.available_bytes())),
        })
    }

    pub fn set_params(&self, params: LlmExecutionParams) -> Result<(), LlmError> {
        self.handle
            .set_params(llm::ExecutionParams {
                allow_gpu: params.allow_gpu,
                n_threads: params.n_threads,
                n_threads_generation: params.n_threads_generation,
                batch_size: params.batch_size,
            })
            .map_err(Into::into)
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct LlmChatMessage {
    pub role: String,
    pub content: String,
    #[uniffi(default = [])]
    pub tool_calls: Vec<LlmToolCall>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum LlmToolValue {
    Text { value: String },
    Integer { value: i64 },
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct LlmToolArgument {
    pub name: String,
    pub value: LlmToolValue,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct LlmToolCall {
    pub name: String,
    pub arguments: Vec<LlmToolArgument>,
}

#[derive(uniffi::Object)]
pub struct LlmToolRequest(pub(crate) Arc<ente_ensu::conversation::Turn>);

impl std::fmt::Debug for LlmToolRequest {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("LlmToolRequest").finish_non_exhaustive()
    }
}

impl From<llm::ToolValue> for LlmToolValue {
    fn from(value: llm::ToolValue) -> Self {
        match value {
            llm::ToolValue::Text(value) => Self::Text { value },
            llm::ToolValue::Integer(value) => Self::Integer { value },
        }
    }
}

impl From<LlmToolValue> for llm::ToolValue {
    fn from(value: LlmToolValue) -> Self {
        match value {
            LlmToolValue::Text { value } => Self::Text(value),
            LlmToolValue::Integer { value } => Self::Integer(value),
        }
    }
}

impl From<llm::ToolCall> for LlmToolCall {
    fn from(call: llm::ToolCall) -> Self {
        Self {
            name: call.name,
            arguments: call
                .arguments
                .into_iter()
                .map(|(name, value)| LlmToolArgument {
                    name,
                    value: value.into(),
                })
                .collect(),
        }
    }
}

impl From<LlmToolCall> for llm::ToolCall {
    fn from(call: LlmToolCall) -> Self {
        Self {
            name: call.name,
            arguments: call
                .arguments
                .into_iter()
                .map(|argument| (argument.name, argument.value.into()))
                .collect(),
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct LlmSampling {
    #[uniffi(default = None)]
    pub temperature: Option<f32>,
    #[uniffi(default = None)]
    pub top_p: Option<f32>,
    #[uniffi(default = None)]
    pub top_k: Option<i32>,
    #[uniffi(default = None)]
    pub repeat_penalty: Option<f32>,
    #[uniffi(default = None)]
    pub frequency_penalty: Option<f32>,
    #[uniffi(default = None)]
    pub presence_penalty: Option<f32>,
    #[uniffi(default = None)]
    pub seed: Option<i64>,
}

impl From<LlmSampling> for llm::Sampling {
    fn from(value: LlmSampling) -> Self {
        Self {
            temperature: value.temperature,
            top_p: value.top_p,
            top_k: value.top_k,
            repeat_penalty: value.repeat_penalty,
            frequency_penalty: value.frequency_penalty,
            presence_penalty: value.presence_penalty,
            seed: value.seed,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct LlmChatRequest {
    pub messages: Vec<LlmChatMessage>,
    pub template_override: Option<String>,
    pub add_assistant: Option<bool>,
    pub image_paths: Option<Vec<String>>,
    pub mmproj_path: Option<String>,
    pub media_marker: Option<String>,
    pub max_tokens: Option<i32>,
    pub temperature: Option<f32>,
    pub top_p: Option<f32>,
    pub top_k: Option<i32>,
    pub repeat_penalty: Option<f32>,
    pub frequency_penalty: Option<f32>,
    pub presence_penalty: Option<f32>,
    pub seed: Option<i64>,
    pub stop_sequences: Option<Vec<String>>,
    pub grammar: Option<String>,
    #[uniffi(default = None)]
    pub tools: Option<Arc<LlmToolRequest>>,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct LlmGenerationSummary {
    pub job_id: i64,
    pub prompt_tokens: Option<i32>,
    pub generated_tokens: Option<i32>,
    pub total_time_ms: Option<i64>,
    pub called_tools: bool,
}

#[derive(Debug, Clone, uniffi::Enum)]
pub enum LlmGenerationEvent {
    PromptProgress {
        job_id: i64,
        processed_tokens: i32,
        total_tokens: i32,
    },
    Text {
        job_id: i64,
        text: String,
        token_id: Option<i32>,
    },
    Done {
        summary: LlmGenerationSummary,
    },
}

#[derive(uniffi::Object)]
pub struct LlmModel {
    handle: llm::ModelRef,
}

#[uniffi::export]
impl LlmModel {
    #[uniffi::constructor]
    pub fn load(params: LlmModelLoadParams) -> Result<Arc<Self>, LlmError> {
        let handle = llm::Model::load(params.into()).map_err(LlmError::from)?;
        Ok(Arc::new(Self { handle }))
    }

    pub fn new_context(&self, params: LlmContextParams) -> Result<Arc<LlmContext>, LlmError> {
        let handle = llm::Context::new(&self.handle, params.into()).map_err(LlmError::from)?;
        Ok(Arc::new(LlmContext {
            handle,
            grounding: Arc::default(),
        }))
    }

    pub fn new_title_context(
        &self,
        chat_context_size: u32,
        n_threads: Option<i32>,
        n_threads_generation: Option<i32>,
    ) -> Result<Arc<LlmContext>, LlmError> {
        let handle = llm::Context::new_title(
            &self.handle,
            chat_context_size,
            n_threads,
            n_threads_generation,
        )
        .map_err(LlmError::from)?;
        Ok(Arc::new(LlmContext {
            handle,
            grounding: Arc::default(),
        }))
    }

    pub fn new_embedding_context(
        &self,
        n_threads: Option<i32>,
    ) -> Result<Arc<LlmContext>, LlmError> {
        let handle = llm::Context::new_knowledge_embedding(&self.handle, n_threads)
            .map_err(LlmError::from)?;
        Ok(Arc::new(LlmContext {
            handle,
            grounding: Arc::default(),
        }))
    }
}

#[derive(uniffi::Object)]
pub struct LlmContext {
    pub(crate) handle: llm::ContextRef,
    pub(crate) grounding: Arc<GroundingCache>,
}

#[uniffi::export]
impl LlmContext {
    pub fn set_execution_control(&self, control: Arc<LlmExecutionControl>) -> Result<(), LlmError> {
        self.handle
            .set_execution_control(control.handle.clone())
            .map_err(Into::into)
    }

    pub fn can_preserve_execution_state(&self) -> bool {
        self.handle.can_preserve_execution_state()
    }

    pub fn release_multimodal(&self) {
        self.handle.release_multimodal();
    }

    pub fn context_size(&self) -> u32 {
        self.handle.context_size()
    }

    pub fn embed(&self, text: String) -> Result<Vec<f32>, LlmError> {
        self.handle.embed(&text).map_err(LlmError::from)
    }

    pub fn truncate_text_chat_messages(
        &self,
        messages: Vec<LlmChatMessage>,
        max_tokens: u32,
    ) -> Result<Vec<LlmChatMessage>, LlmError> {
        self.handle
            .truncate_text_chat_messages(messages.into_iter().map(Into::into).collect(), max_tokens)
            .map(|messages| messages.into_iter().map(Into::into).collect())
            .map_err(LlmError::from)
    }

    pub fn generate_chat_stream(
        &self,
        request: LlmChatRequest,
        callback: Arc<dyn LlmGenerationEventCallback>,
    ) -> Result<LlmGenerationSummary, LlmError> {
        let mut sink = CallbackSink { callback };
        let tools = request.tools.clone();
        match tools {
            Some(tools) => {
                let mut runner =
                    ente_ensu::conversation::ContextRunner::begin(&self.handle, &mut sink);
                tools
                    .0
                    .generate_request(&mut runner, request.into(), &mut sink, &LocalTimeZone)
            }
            None => self.handle.generate_chat_stream(request.into(), &mut sink),
        }
        .map(Into::into)
        .map_err(LlmError::from)
    }

    pub fn prewarm_multimodal(
        &self,
        mmproj_path: String,
        media_marker: Option<String>,
    ) -> Result<(), LlmError> {
        self.handle
            .prewarm_multimodal(mmproj_path, media_marker)
            .map_err(LlmError::from)
    }
}

#[derive(Clone, Copy, uniffi::Enum)]
pub enum LlmMemoryOperation {
    Embedding,
    Voice,
    Title,
}

#[derive(uniffi::Record)]
pub struct LlmChatModelMemory {
    pub model_id: String,
    pub model_bytes: u64,
    pub context_size: u32,
}

#[derive(uniffi::Record)]
pub struct LlmMemoryBudget {
    pub required_bytes: u64,
    pub system_reserve_cap_bytes: Option<u64>,
}

#[uniffi::export]
pub fn llm_has_required_work_reserve(available_bytes: Option<u64>) -> bool {
    llm::memory::has_required_work_reserve(available_bytes)
}

#[uniffi::export]
pub fn llm_memory_budget(
    surface: crate::config::ModelRuntimeSurface,
    operation: LlmMemoryOperation,
    loaded_chat: Option<LlmChatModelMemory>,
    query_bytes: Option<u64>,
) -> LlmMemoryBudget {
    use llm::memory::MemoryOperation;
    let operation = match operation {
        LlmMemoryOperation::Embedding => MemoryOperation::Embedding,
        LlmMemoryOperation::Voice => MemoryOperation::Voice,
        LlmMemoryOperation::Title => MemoryOperation::Title,
    };
    let loaded_chat = loaded_chat.map(|chat| llm::memory::ChatModelMemory {
        model_id: chat.model_id,
        model_bytes: chat.model_bytes,
        context_size: chat.context_size,
    });
    let budget =
        llm::memory::memory_budget(surface.into(), operation, loaded_chat.as_ref(), query_bytes);
    LlmMemoryBudget {
        required_bytes: budget.required_bytes,
        system_reserve_cap_bytes: budget.system_reserve_cap_bytes,
    }
}

#[uniffi::export(foreign)]
pub trait LlmGenerationEventCallback: Send + Sync {
    fn on_event(&self, event: LlmGenerationEvent);
}

impl From<LlmModelLoadParams> for llm::ModelLoadParams {
    fn from(value: LlmModelLoadParams) -> Self {
        Self {
            model_path: value.model_path,
            n_gpu_layers: value.n_gpu_layers,
            use_mmap: value.use_mmap,
            use_mlock: value.use_mlock,
        }
    }
}

impl From<LlmContextParams> for llm::ContextParams {
    fn from(value: LlmContextParams) -> Self {
        Self {
            context_size: value.context_size,
            n_threads: value.n_threads,
            n_threads_generation: value.n_threads_generation,
            n_batch: value.n_batch,
        }
    }
}

impl From<LlmChatMessage> for llm::ChatMessage {
    fn from(value: LlmChatMessage) -> Self {
        Self {
            role: value.role,
            content: value.content,
            tool_calls: value.tool_calls.into_iter().map(Into::into).collect(),
        }
    }
}

impl From<llm::ChatMessage> for LlmChatMessage {
    fn from(value: llm::ChatMessage) -> Self {
        Self {
            role: value.role,
            content: value.content,
            tool_calls: value.tool_calls.into_iter().map(Into::into).collect(),
        }
    }
}

impl From<LlmChatRequest> for llm::ChatRequest {
    fn from(value: LlmChatRequest) -> Self {
        Self {
            messages: value.messages.into_iter().map(Into::into).collect(),
            template_override: value.template_override,
            add_assistant: value.add_assistant,
            image_paths: value.image_paths,
            mmproj_path: value.mmproj_path,
            media_marker: value.media_marker,
            max_tokens: value.max_tokens,
            temperature: value.temperature,
            top_p: value.top_p,
            top_k: value.top_k,
            repeat_penalty: value.repeat_penalty,
            frequency_penalty: value.frequency_penalty,
            presence_penalty: value.presence_penalty,
            seed: value.seed,
            stop_sequences: value.stop_sequences,
            grammar: value.grammar,
            tools: None,
        }
    }
}

impl From<llm::GenerationSummary> for LlmGenerationSummary {
    fn from(value: llm::GenerationSummary) -> Self {
        Self {
            job_id: value.job_id,
            prompt_tokens: value.prompt_tokens,
            generated_tokens: value.generated_tokens,
            total_time_ms: value.total_time_ms,
            called_tools: value.tools.is_some_and(|tools| !tools.calls.is_empty()),
        }
    }
}

impl From<llm::GenerationEvent> for LlmGenerationEvent {
    fn from(value: llm::GenerationEvent) -> Self {
        match value {
            llm::GenerationEvent::PromptProgress {
                job_id,
                processed_tokens,
                total_tokens,
            } => Self::PromptProgress {
                job_id,
                processed_tokens,
                total_tokens,
            },
            llm::GenerationEvent::Text {
                job_id,
                text,
                token_id,
            } => Self::Text {
                job_id,
                text,
                token_id,
            },
            llm::GenerationEvent::Done { summary } => Self::Done {
                summary: summary.into(),
            },
        }
    }
}

pub(crate) struct CallbackSink {
    pub(crate) callback: Arc<dyn LlmGenerationEventCallback>,
}

impl llm::EventSink for CallbackSink {
    fn add(&mut self, event: llm::GenerationEvent) {
        self.callback.on_event(event.into());
    }
}

#[uniffi::export]
pub fn strip_hidden_parts_text(text: String) -> String {
    llm::strip_hidden_parts_text(&text)
}

#[uniffi::export]
pub fn llm_init_backend() -> Result<(), LlmError> {
    llm::init_backend().map_err(LlmError::from)
}

#[uniffi::export]
pub fn llm_init_backend_from_directory(directory: String) -> Result<(), LlmError> {
    llm::init_backend_from_directory(&directory).map_err(LlmError::from)
}

#[uniffi::export]
pub fn llm_cancel(job_id: i64) {
    llm::cancel(job_id);
}
