use llama_cpp_2::context::LlamaContext;
use llama_cpp_2::context::params::{LlamaContextParams, LlamaPoolingType};
use llama_cpp_2::model::LlamaModel;
use llama_cpp_2::mtmd::{MtmdContext, MtmdContextParams, mtmd_default_marker};
use self_cell::self_cell;
use serde::{Deserialize, Serialize};
use std::ffi::CString;
use std::num::NonZeroU32;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc;
use std::sync::{Arc, Mutex, OnceLock};
use std::time::Instant;

use super::ExecutionControl;
use super::cache::{Mark, PromptCache};
use super::execution::ExecutionContext;
use super::generate::{JobGuard, Tail, generate_pass, register_job};
use super::model::ModelRef;
use super::worker::Worker;
use super::{
    ChatMessage, ChatRequest, Error, EventSink, GenerationEvent, GenerationSummary, backend,
    cancel, format_error, lock,
};

pub struct Context {
    worker: Worker<LocalContext>,
    context_size: u32,
    rewindable: bool,
    supports_tools: bool,
}

pub type ContextRef = Arc<Context>;

#[derive(Debug, Clone, Copy, serde::Serialize)]
pub struct PromptCacheStats {
    pub tokens: usize,
    pub rewindable: bool,
    pub checkpoints: usize,
    pub checkpoint_bytes: usize,
    pub turn_start: Option<usize>,
    pub divergence: Option<usize>,
}

impl Context {
    fn spawn(
        initialize: impl FnOnce() -> Result<LocalContext, Error> + Send + 'static,
    ) -> Result<ContextRef, Error> {
        let worker = Worker::spawn(initialize)?;
        let (context_size, rewindable, supports_tools) = worker.call(|context| {
            let rewindable =
                context.with_model(|model| Ok(!model.is_recurrent() && !model.is_hybrid()))?;
            let supports_tools =
                context.with_model(|model| Ok(super::template::supports_tools(model)))?;
            Ok((context.context_size(), rewindable, supports_tools))
        })?;
        Ok(Arc::new(Self {
            worker,
            context_size,
            rewindable,
            supports_tools,
        }))
    }

    pub fn new(model: &ModelRef, params: ContextParams) -> Result<ContextRef, Error> {
        let model = model.clone();
        Self::spawn(move || LocalContext::new(&model, params))
    }

    pub fn new_title(
        model: &ModelRef,
        chat_context_size: u32,
        n_threads: Option<i32>,
        n_threads_generation: Option<i32>,
    ) -> Result<ContextRef, Error> {
        Self::new(
            model,
            super::memory::title_context_params(chat_context_size, n_threads, n_threads_generation),
        )
    }

    pub fn new_embedding(
        model: &ModelRef,
        params: EmbeddingContextParams,
    ) -> Result<ContextRef, Error> {
        let model = model.clone();
        Self::spawn(move || LocalContext::new_embedding(&model, params))
    }

    pub fn new_knowledge_embedding(
        model: &ModelRef,
        n_threads: Option<i32>,
    ) -> Result<ContextRef, Error> {
        let model = model.clone();
        Self::spawn(move || LocalContext::new_knowledge_embedding(&model, n_threads))
    }

    pub fn set_execution_control(&self, control: Arc<ExecutionControl>) -> Result<(), Error> {
        self.worker.call(move |context| {
            let mut state = lock(&context.state);
            if !state.cell.borrow_owner().cpu_resident {
                return Err(Error::Unsupported(
                    "Execution switching requires CPU-resident model weights",
                ));
            }
            state
                .cell
                .with_dependent_mut(|_, context| context.control = Some(control));
            Ok(())
        })
    }

    pub fn context_size(&self) -> u32 {
        self.context_size
    }

    pub fn supports_partial_prompt_reuse(&self) -> bool {
        // The supported native templates mark turn boundaries for hybrid checkpoints.
        self.rewindable || self.supports_tools
    }

    pub fn supports_tools(&self) -> bool {
        self.supports_tools
    }

    pub fn prompt_cache_stats(&self) -> Result<PromptCacheStats, Error> {
        let rewindable = self.rewindable;
        self.worker.call(move |context| {
            let state = lock(&context.state);
            Ok(PromptCacheStats {
                tokens: state.prompt_cache.tokens().len(),
                rewindable,
                checkpoints: state.prompt_cache.checkpoint_count(),
                checkpoint_bytes: state.prompt_cache.checkpoint_bytes(),
                turn_start: state.prompt_cache.checkpoint_position(Mark::TurnStart),
                divergence: state.prompt_cache.checkpoint_position(Mark::Divergence),
            })
        })
    }

    pub fn can_preserve_execution_state(&self) -> bool {
        self.worker
            .call(|context| {
                let state = lock(&context.state);
                Ok(!state.prompt_cache.tokens().is_empty()
                    && state.cell.borrow_dependent().can_preserve_state())
            })
            .unwrap_or(false)
    }

    pub fn release_multimodal(&self) {
        let _ = self.worker.call(|context| {
            context.release_multimodal();
            Ok(())
        });
    }

    pub fn embed(&self, query: &str) -> Result<Vec<f32>, Error> {
        let query = query.to_owned();
        self.worker.call(move |context| context.embed(&query))
    }

    pub fn embed_document(&self, title: &str, text: &str) -> Result<Vec<f32>, Error> {
        let title = title.to_owned();
        let text = text.to_owned();
        self.worker
            .call(move |context| context.embed_document(&title, &text))
    }

    pub fn measure_text_chat_prompt(&self, request: &ChatRequest) -> Result<usize, Error> {
        let request = request.clone();
        self.worker
            .call(move |context| context.measure_text_chat_prompt(&request))
    }

    pub fn truncate_text_chat_messages(
        &self,
        messages: Vec<ChatMessage>,
        max_tokens: u32,
    ) -> Result<Vec<ChatMessage>, Error> {
        self.worker
            .call(move |context| context.truncate_text_chat_messages(messages, max_tokens))
    }

    pub fn prewarm_multimodal(
        &self,
        mmproj_path: String,
        media_marker: Option<String>,
    ) -> Result<(), Error> {
        self.worker
            .call(move |context| context.prewarm_multimodal(mmproj_path, media_marker))
    }

    pub fn generate_chat_stream(
        &self,
        request: ChatRequest,
        sink: &mut dyn EventSink,
    ) -> Result<GenerationSummary, Error> {
        let mut generation = self.begin(sink);
        let summary = generation.pass(request, sink)?;
        Ok(generation.done(summary, sink))
    }

    pub fn begin(&self, sink: &mut dyn EventSink) -> Generation<'_> {
        let (job_id, cancel_flag) = register_job();
        let generation = Generation {
            context: self,
            job_id,
            cancel_flag,
            start: Instant::now(),
            tail: None,
            _guard: JobGuard(job_id),
        };
        sink.add(GenerationEvent::Text {
            job_id,
            text: String::new(),
            token_id: None,
        });
        generation
    }
}

pub struct Generation<'a> {
    context: &'a Context,
    job_id: super::JobId,
    cancel_flag: Arc<AtomicBool>,
    start: Instant,
    tail: Option<Arc<Tail>>,
    _guard: JobGuard,
}

impl Generation<'_> {
    pub fn job_id(&self) -> super::JobId {
        self.job_id
    }

    pub fn cancelled(&self) -> bool {
        self.cancel_flag.load(Ordering::Acquire)
    }

    pub fn measure(&self, request: &ChatRequest) -> Result<usize, Error> {
        let request = request.clone();
        let tail = self.tail.clone();
        self.context
            .worker
            .call(move |context| context.measure_with_tail(&request, tail.as_deref()))
    }

    pub fn pass(
        &mut self,
        request: ChatRequest,
        sink: &mut dyn EventSink,
    ) -> Result<GenerationSummary, Error> {
        if self.cancelled() {
            return Err(Error::Cancelled);
        }
        let job_id = self.job_id;
        let cancel_flag = self.cancel_flag.clone();
        let start = self.start;
        let tail = self.tail.take();
        let (events, received_events) = mpsc::sync_channel(0);
        let (acknowledge, acknowledgements) = mpsc::sync_channel(0);
        let completed = self.context.worker.submit(move |context| {
            let mut callback_failed = false;
            let mut emit = |event| {
                if events.send(event).is_err() || acknowledgements.recv() != Ok(true) {
                    callback_failed = true;
                    cancel(job_id);
                }
            };
            let result = generate_pass(
                context,
                request,
                tail.as_deref(),
                &mut emit,
                job_id,
                cancel_flag.clone(),
                start,
            );
            if callback_failed {
                context.invalidate_cache();
            }
            settle(result, callback_failed, cancel_flag.load(Ordering::Acquire))
        })?;

        let mut callback_failed = false;
        while let Ok(event) = received_events.recv() {
            if !callback_failed {
                callback_failed = catch_unwind(AssertUnwindSafe(|| sink.add(event))).is_err();
            }
            let _ = acknowledge.send(!callback_failed);
        }
        let (summary, tail) = completed.recv().map_err(|_| Error::Panicked)??;
        self.tail = tail.map(Arc::new);
        Ok(summary)
    }

    pub fn done(self, summary: GenerationSummary, sink: &mut dyn EventSink) -> GenerationSummary {
        sink.add(GenerationEvent::Done {
            summary: summary.clone(),
        });
        summary
    }
}

fn settle<T>(result: Result<T, Error>, callback_failed: bool, cancelled: bool) -> Result<T, Error> {
    if callback_failed {
        return Err(Error::Panicked);
    }
    match result {
        Ok(_) if cancelled => Err(Error::Cancelled),
        result => result,
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ContextParams {
    pub context_size: Option<i32>,
    pub n_threads: Option<i32>,
    #[serde(default)]
    pub n_threads_generation: Option<i32>,
    pub n_batch: Option<i32>,
}

#[derive(Debug)]
pub struct EmbeddingContextParams {
    pub context_size: u32,
    pub n_threads: Option<i32>,
    pub batch_size: u32,
    pub micro_batch_size: u32,
    pub source_dim: u32,
    pub dim: u32,
    pub query_prompt: String,
}

self_cell!(
    struct ContextCell {
        owner: ModelRef,

        #[covariant]
        dependent: ExecutionContext,
    }
);

#[derive(Debug, Clone, PartialEq, Eq)]
struct MtmdCacheKey {
    mmproj_path: String,
    media_marker: String,
    use_gpu: bool,
    print_timings: bool,
    n_threads: i32,
}

struct CachedMtmdContext {
    key: MtmdCacheKey,
    context: Arc<MtmdContext>,
}

struct ContextState {
    cell: ContextCell,
    prompt_cache: PromptCache,
}

pub(super) struct LocalContext {
    pub(super) specials: OnceLock<super::tools::Specials>,
    mtmd_context: Mutex<Option<CachedMtmdContext>>,
    state: Mutex<ContextState>,
    embedding_params: Option<EmbeddingContextParams>,
}

impl LocalContext {
    pub fn context_size(&self) -> u32 {
        lock(&self.state).cell.borrow_dependent().n_ctx()
    }

    fn release_multimodal(&self) {
        let _state = lock(&self.state);
        *lock(&self.mtmd_context) = None;
    }

    fn try_new(
        owner: ModelRef,
        embedding_params: Option<EmbeddingContextParams>,
        context_params: LlamaContextParams,
        builder: impl for<'a> FnOnce(&'a ModelRef) -> Result<LlamaContext<'a>, Error>,
    ) -> Result<Self, Error> {
        ContextCell::try_new(owner, |model| {
            builder(model).map(|context| {
                ExecutionContext::new(context, context_params, embedding_params.is_some())
            })
        })
        .map(|cell| LocalContext {
            specials: OnceLock::new(),
            state: Mutex::new(ContextState {
                cell,
                prompt_cache: PromptCache::default(),
            }),
            mtmd_context: Mutex::new(None),
            embedding_params,
        })
    }

    pub(super) fn with_model<R>(
        &self,
        func: impl FnOnce(&LlamaModel) -> Result<R, Error>,
    ) -> Result<R, Error> {
        func(lock(&self.state).cell.borrow_owner().model())
    }

    pub(super) fn with_context_and_cache_mut<R>(
        &self,
        func: impl for<'a, 'b> FnOnce(
            &'b mut ExecutionContext<'a>,
            &'b mut PromptCache,
        ) -> Result<R, Error>,
    ) -> Result<R, Error> {
        let mut state = lock(&self.state);
        let ContextState { cell, prompt_cache } = &mut *state;
        cell.with_dependent_mut(|_owner, context| {
            if context.get().is_err() {
                prompt_cache.clear();
            }
            context.ensure_context()?;
            prompt_cache.sync(context.epoch());
            func(context, prompt_cache)
        })
    }

    pub(super) fn embedding_params(&self) -> Option<&EmbeddingContextParams> {
        self.embedding_params.as_ref()
    }

    pub(super) fn cached_mtmd_context(
        &self,
        model: &LlamaModel,
        mmproj_path: &str,
        marker: &str,
    ) -> Result<Arc<MtmdContext>, Error> {
        if !Path::new(mmproj_path).exists() {
            return Err(Error::NotFound {
                what: "mmproj file",
                path: mmproj_path.to_string(),
            });
        }

        let (key, params) = mtmd_cache_key_and_params(mmproj_path, marker)?;
        let mut guard = lock(&self.mtmd_context);

        if let Some(cached) = guard.as_ref()
            && cached.key == key
        {
            return Ok(cached.context.clone());
        }

        let mtmd_ctx = Arc::new(
            MtmdContext::init_from_file(mmproj_path, model, &params).map_err(|err| {
                Error::Llama {
                    op: "Failed to initialize mmproj",
                    message: err.to_string(),
                }
            })?,
        );

        if !mtmd_ctx.support_vision() {
            return Err(Error::Unsupported("Model does not support vision input"));
        }

        *guard = Some(CachedMtmdContext {
            key,
            context: mtmd_ctx.clone(),
        });
        Ok(mtmd_ctx)
    }

    pub(super) fn invalidate_cache(&self) {
        lock(&self.state).prompt_cache.clear();
    }
}

fn mtmd_cache_key_and_params(
    mmproj_path: &str,
    marker: &str,
) -> Result<(MtmdCacheKey, MtmdContextParams), Error> {
    let media_marker = CString::new(marker.to_string())
        .map_err(|err| Error::InvalidInput(format_error("Invalid media marker", err)))?;
    let params = MtmdContextParams {
        use_gpu: false,
        print_timings: false,
        media_marker,
        ..Default::default()
    };
    let marker = params
        .media_marker
        .to_str()
        .map_err(|err| Error::InvalidInput(format_error("Invalid media marker", err)))?
        .to_string();
    let key = MtmdCacheKey {
        mmproj_path: mmproj_path.to_string(),
        media_marker: marker,
        use_gpu: params.use_gpu,
        print_timings: params.print_timings,
        n_threads: params.n_threads,
    };
    Ok((key, params))
}

fn with_thread_counts(
    mut params: LlamaContextParams,
    threads: Option<i32>,
    generation: Option<i32>,
) -> Result<LlamaContextParams, Error> {
    if let Some(threads) = threads {
        if threads <= 0 {
            return Err(Error::InvalidInput("n_threads must be > 0".to_owned()));
        }
        params = params.with_n_threads(threads).with_n_threads_batch(threads);
    }
    if let Some(threads) = generation {
        if threads <= 0 {
            return Err(Error::InvalidInput(
                "n_threads_generation must be > 0".to_owned(),
            ));
        }
        params = params.with_n_threads(threads);
    }
    Ok(params)
}

impl LocalContext {
    pub fn new(model: &ModelRef, params: ContextParams) -> Result<Self, Error> {
        let mut context_params = LlamaContextParams::default();
        if cfg!(target_os = "android") && model.cpu_resident {
            context_params = context_params
                .with_op_offload(false)
                .with_offload_kqv(false);
        }

        if let Some(context_size) = params.context_size {
            let context_size = u32::try_from(context_size)
                .map_err(|_| Error::InvalidInput("context_size must be > 0".to_string()))?;
            let context_size = NonZeroU32::new(context_size)
                .ok_or_else(|| Error::InvalidInput("context_size must be > 0".to_string()))?;
            context_params = context_params.with_n_ctx(Some(context_size));
        }

        context_params = with_thread_counts(
            context_params,
            params.n_threads,
            params.n_threads_generation,
        )?;

        if let Some(n_batch) = params.n_batch {
            let n_batch = u32::try_from(n_batch)
                .map_err(|_| Error::InvalidInput("n_batch must be > 0".to_string()))?;
            context_params = context_params.with_n_batch(n_batch);
        }

        let context = Self::try_new(Arc::clone(model), None, context_params.clone(), |model| {
            let backend = backend()?;
            model
                .model()
                .new_context(backend, context_params)
                .map_err(|err| Error::Llama {
                    op: "Failed to create context",
                    message: err.to_string(),
                })
        })?;

        Ok(context)
    }

    pub fn new_embedding(model: &ModelRef, params: EmbeddingContextParams) -> Result<Self, Error> {
        let context_size = NonZeroU32::new(params.context_size)
            .ok_or_else(|| Error::InvalidInput("context_size must be > 0".to_string()))?;
        if params.batch_size == 0 {
            return Err(Error::InvalidInput("batch_size must be > 0".to_string()));
        }
        if params.micro_batch_size == 0 {
            return Err(Error::InvalidInput(
                "micro_batch_size must be > 0".to_string(),
            ));
        }
        if params.source_dim == 0 || params.dim == 0 || params.dim > params.source_dim {
            return Err(Error::InvalidInput(
                "embedding dimensions must satisfy 0 < dim <= source_dim".to_string(),
            ));
        }
        if params.query_prompt.match_indices("{query}").count() != 1 {
            return Err(Error::InvalidInput(
                "query_prompt must contain exactly one {query} placeholder".to_string(),
            ));
        }

        let mut context_params = LlamaContextParams::default()
            .with_embeddings(true)
            .with_pooling_type(LlamaPoolingType::Mean)
            .with_n_ctx(Some(context_size))
            .with_n_batch(params.batch_size)
            .with_n_ubatch(params.micro_batch_size);
        if let Some(n_threads) = params.n_threads {
            if n_threads <= 0 {
                return Err(Error::InvalidInput("n_threads must be > 0".to_string()));
            }
            context_params = context_params
                .with_n_threads(n_threads)
                .with_n_threads_batch(n_threads);
        }

        let context = Self::try_new(
            Arc::clone(model),
            Some(params),
            context_params.clone(),
            |model| {
                let backend = backend()?;
                model
                    .model()
                    .new_context(backend, context_params)
                    .map_err(|err| Error::Llama {
                        op: "Failed to create embedding context",
                        message: err.to_string(),
                    })
            },
        )?;

        Ok(context)
    }

    pub fn new_knowledge_embedding(
        model: &ModelRef,
        n_threads: Option<i32>,
    ) -> Result<Self, Error> {
        let config = crate::config::knowledge_embedding_config();
        Self::new_embedding(
            model,
            EmbeddingContextParams {
                context_size: config.context_size,
                n_threads,
                batch_size: config.batch_size,
                micro_batch_size: config.micro_batch_size,
                source_dim: config.source_dim,
                dim: config.dim,
                query_prompt: config.query_prompt,
            },
        )
    }

    pub fn prewarm_multimodal(
        &self,
        mmproj_path: String,
        media_marker: Option<String>,
    ) -> Result<(), Error> {
        let marker = media_marker.unwrap_or_else(|| mtmd_default_marker().to_string());
        self.with_context_and_cache_mut(|ctx, _| {
            self.cached_mtmd_context(ctx.model, &mmproj_path, &marker)
                .map(|_| ())
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_pass_error_survives_cancellation() {
        const TOO_LONG: Error = Error::PromptTooLong {
            tokens: 257,
            context_size: 256,
        };
        for (result, callback_failed, cancelled, expected) in [
            (Err(TOO_LONG), false, true, Err(TOO_LONG)),
            (Ok(7), false, true, Err(Error::Cancelled)),
            (Err(TOO_LONG), true, true, Err(Error::Panicked)),
            (Ok(7), false, false, Ok(7)),
        ] {
            let settled = settle(result, callback_failed, cancelled);
            assert!(
                matches!(
                    (&settled, &expected),
                    (
                        Err(Error::PromptTooLong {
                            tokens: 257,
                            context_size: 256
                        }),
                        Err(Error::PromptTooLong { .. })
                    ) | (Err(Error::Cancelled), Err(Error::Cancelled))
                        | (Err(Error::Panicked), Err(Error::Panicked))
                        | (Ok(7), Ok(7))
                ),
                "expected {expected:?}, got {settled:?}"
            );
        }
    }

    #[test]
    fn generation_override_preserves_prompt_threads_and_existing_callers() {
        let defaults = LlamaContextParams::default();
        for (threads, generation, expected_generation, expected_prompt) in [
            (Some(7), Some(3), 3, 7),
            (Some(4), None, 4, 4),
            (None, Some(3), 3, defaults.n_threads_batch()),
            (None, None, defaults.n_threads(), defaults.n_threads_batch()),
        ] {
            let params =
                with_thread_counts(LlamaContextParams::default(), threads, generation).unwrap();
            assert_eq!(params.n_threads(), expected_generation);
            assert_eq!(params.n_threads_batch(), expected_prompt);
        }
        for (threads, generation) in [
            (Some(0), None),
            (Some(-1), Some(7)),
            (Some(3), Some(0)),
            (None, Some(-1)),
        ] {
            assert!(
                with_thread_counts(LlamaContextParams::default(), threads, generation).is_err()
            );
        }
        let old_request: ContextParams =
            serde_json::from_str(r#"{"context_size":512,"n_threads":4,"n_batch":128}"#).unwrap();
        assert_eq!(old_request.n_threads_generation, None);
    }
}
