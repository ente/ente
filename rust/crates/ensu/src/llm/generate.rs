use super::cache::{Mark, PromptCache, next_prompt_stop};
use llama_cpp_2::context::LlamaContext;
use llama_cpp_2::llama_batch::LlamaBatch;
use llama_cpp_2::model::LlamaModel;
use llama_cpp_2::mtmd::{MtmdBitmap, MtmdInputText, mtmd_default_marker};
use llama_cpp_2::sampling::LlamaSampler;
use llama_cpp_2::token::LlamaToken;
use llama_cpp_2::token::data::LlamaTokenData;
use llama_cpp_2::token::data_array::LlamaTokenDataArray;
use llama_cpp_2::token::logit_bias::LlamaLogitBias;
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::path::Path;
use std::sync::atomic::{AtomicBool, AtomicI64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::Instant;

use super::context::LocalContext;
use super::event::{EventSink, FinishReason, GenerationEvent, GenerationSummary, JobId};
use super::execution::{ExecutionContext, ExecutionState, MIN_GPU_PROMPT_TOKENS, MultimodalPrompt};
use super::template::build_prompt;
use super::tools::{self, Format, ToolCall, ToolOutcome, ToolRequest};
use super::{Error, format_error, lock, vocab};

static JOB_COUNTER: AtomicI64 = AtomicI64::new(1);
static CANCEL_FLAGS: OnceLock<Mutex<HashMap<JobId, Arc<AtomicBool>>>> = OnceLock::new();

const DEFAULT_GENERATION_MAX_TOKENS: i32 = 8_192;

fn cancel_flags() -> &'static Mutex<HashMap<JobId, Arc<AtomicBool>>> {
    CANCEL_FLAGS.get_or_init(|| Mutex::new(HashMap::new()))
}

pub(super) fn register_job() -> (JobId, Arc<AtomicBool>) {
    let job_id = JOB_COUNTER.fetch_add(1, Ordering::Relaxed);
    let flag = Arc::new(AtomicBool::new(false));
    lock(cancel_flags()).insert(job_id, flag.clone());
    (job_id, flag)
}

fn cancel_all() {
    for flag in lock(cancel_flags()).values() {
        flag.store(true, Ordering::Relaxed);
    }
}

pub(super) fn check_cancelled(cancel_flag: &AtomicBool) -> Result<(), Error> {
    if cancel_flag.load(Ordering::Relaxed) {
        Err(Error::Cancelled)
    } else {
        Ok(())
    }
}

pub(super) struct JobGuard(pub(super) JobId);

impl Drop for JobGuard {
    fn drop(&mut self) {
        lock(cancel_flags()).remove(&self.0);
    }
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct ChatMessage {
    pub role: String,
    pub content: String,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub tool_calls: Vec<ToolCall>,
}

impl ChatMessage {
    pub fn new(role: impl Into<String>, content: impl Into<String>) -> Self {
        Self {
            role: role.into(),
            content: content.into(),
            tool_calls: Vec::new(),
        }
    }
}

struct SamplingParams {
    temperature: Option<f32>,
    top_p: Option<f32>,
    top_k: Option<i32>,
    repeat_penalty: Option<f32>,
    frequency_penalty: Option<f32>,
    presence_penalty: Option<f32>,
    seed: Option<i64>,
    grammar: Option<String>,
}

#[derive(Debug, Default, Clone, Copy, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Sampling {
    pub temperature: Option<f32>,
    pub top_p: Option<f32>,
    pub top_k: Option<i32>,
    pub repeat_penalty: Option<f32>,
    pub frequency_penalty: Option<f32>,
    pub presence_penalty: Option<f32>,
    pub seed: Option<i64>,
}

#[derive(Debug, Default, Clone, Serialize, Deserialize)]
pub struct ChatRequest {
    pub messages: Vec<ChatMessage>,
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
    #[serde(default)]
    pub tools: Option<ToolRequest>,
}

fn token_piece_string(model: &LlamaModel, token: LlamaToken) -> Option<String> {
    if token.0 < 0 {
        return None;
    }
    String::from_utf8(model.vocab().token_to_piece(token, true, None)).ok()
}

fn should_add_bos(model: &LlamaModel, prompt: &str) -> bool {
    if let Some(bos) = token_piece_string(model, model.vocab().bos())
        && !bos.is_empty()
        && prompt.starts_with(&bos)
    {
        return false;
    }
    true
}

fn tokenize_text_prompt(
    model: &LlamaModel,
    prompt: &str,
    tail: Option<&Tail>,
) -> Result<Vec<LlamaToken>, Error> {
    let (tokens, _) = splice(tail, prompt, &|text, first| {
        model
            .vocab()
            .tokenize(text.as_bytes(), first && should_add_bos(model, text), true)
    });
    if tokens.is_empty() {
        return Err(Error::InvalidInput("Prompt produced no tokens".to_string()));
    }
    Ok(tokens)
}

fn drain_utf8(pending: &mut Vec<u8>) -> String {
    let mut output = String::new();
    loop {
        match std::str::from_utf8(pending) {
            Ok(text) => {
                output.push_str(text);
                pending.clear();
                break;
            }
            Err(err) => {
                let valid_up_to = err.valid_up_to();
                if valid_up_to > 0 {
                    #[expect(clippy::expect_used, reason = "Utf8Error identifies a valid prefix")]
                    let valid =
                        std::str::from_utf8(&pending[..valid_up_to]).expect("valid UTF-8 prefix");
                    output.push_str(valid);
                    pending.drain(..valid_up_to);
                }

                match err.error_len() {
                    None => break,
                    Some(len) => {
                        let len = len.min(pending.len());
                        let lossy = String::from_utf8_lossy(&pending[..len]);
                        output.push_str(&lossy);
                        pending.drain(..len);
                    }
                }
            }
        }
    }
    output
}

struct DecodeStep {
    text: Option<String>,
    stop: bool,
}

struct StreamDecoder {
    pending_text: String,
    pending_bytes: Vec<u8>,
    stop_sequences: Vec<String>,
}

impl StreamDecoder {
    fn new(stop_sequences: &[String]) -> Self {
        Self {
            pending_text: String::new(),
            pending_bytes: Vec::new(),
            stop_sequences: stop_sequences.to_vec(),
        }
    }

    fn push_bytes(&mut self, bytes: &[u8]) -> DecodeStep {
        self.pending_bytes.extend_from_slice(bytes);
        self.pending_text
            .push_str(&drain_utf8(&mut self.pending_bytes));
        self.emit(false)
    }

    fn flush(&mut self) -> DecodeStep {
        self.pending_text
            .push_str(&String::from_utf8_lossy(&self.pending_bytes));
        self.pending_bytes.clear();
        self.emit(true)
    }

    fn emit(&mut self, final_piece: bool) -> DecodeStep {
        let stop_index = self
            .stop_sequences
            .iter()
            .filter(|stop| !stop.is_empty())
            .filter_map(|stop| self.pending_text.find(stop))
            .min();
        let keep = if stop_index.is_none() && !final_piece {
            self.stop_sequences
                .iter()
                .flat_map(|stop| {
                    stop.char_indices()
                        .skip(1)
                        .filter(|(end, _)| self.pending_text.ends_with(&stop[..*end]))
                        .map(|(end, _)| end)
                })
                .max()
                .unwrap_or(0)
        } else {
            0
        };
        let end = stop_index.unwrap_or(self.pending_text.len() - keep);
        let text = self.pending_text[..end].to_owned();
        if stop_index.is_some() {
            self.pending_text.clear();
        } else {
            self.pending_text.drain(..end);
        }
        DecodeStep {
            text: (!text.is_empty()).then_some(text),
            stop: stop_index.is_some(),
        }
    }
}

pub(super) fn token_batch(
    tokens: &[LlamaToken],
    start: i32,
    last_logits: bool,
    op: &'static str,
) -> Result<LlamaBatch<'static>, Error> {
    let mut batch = LlamaBatch::new(tokens.len(), 1);
    for (index, token) in tokens.iter().enumerate() {
        batch
            .add(
                *token,
                start + index as i32,
                &[0],
                last_logits && index + 1 == tokens.len(),
            )
            .map_err(|err| Error::Llama {
                op,
                message: err.to_string(),
            })?;
    }
    Ok(batch)
}

pub(super) fn decode_batch(
    ctx: &mut LlamaContext,
    batch: &mut LlamaBatch,
    synchronize: bool,
    op: &'static str,
) -> Result<(), Error> {
    ctx.decode(batch).map_err(|err| Error::Llama {
        op,
        message: err.to_string(),
    })?;
    if synchronize {
        let _ = ctx.get_logits();
    }
    Ok(())
}

struct GenerationCache<'a> {
    prompt: &'a mut PromptCache,
    multimodal: Option<MultimodalPrompt<'a>>,
}

struct GenerationJob<'a> {
    cancel_flag: &'a AtomicBool,
    sink: &'a mut dyn EventSink,
    job_id: JobId,
    max_tokens: usize,
    stop_sequences: &'a [String],
    prompt_tokens: i32,
    generated_tokens: i32,
    finish_reason: FinishReason,
    tool: Option<ToolDecode>,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum ToolState {
    Undecided,
    Reply,
    Call,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Pick {
    Token(LlamaToken),
    Abstain,
}

trait Constraint {
    fn allows(&mut self, token: LlamaToken, logit: f32) -> bool;
    fn best(&mut self, logits: &[f32]) -> Option<LlamaToken>;
    fn accept(&mut self, token: LlamaToken);
}

impl Constraint for LlamaSampler {
    fn allows(&mut self, token: LlamaToken, logit: f32) -> bool {
        let mut single =
            LlamaTokenDataArray::new(vec![LlamaTokenData::new(token, logit, 0.0)], false);
        self.apply(&mut single);
        single.data[0].logit().is_finite()
    }

    fn best(&mut self, logits: &[f32]) -> Option<LlamaToken> {
        let mut all = LlamaTokenDataArray::new(
            logits
                .iter()
                .enumerate()
                .map(|(index, &logit)| LlamaTokenData::new(LlamaToken(index as i32), logit, 0.0))
                .collect(),
            false,
        );
        self.apply(&mut all);
        all.data
            .iter()
            .filter(|candidate| candidate.logit().is_finite())
            .max_by(|a, b| a.logit().total_cmp(&b.logit()))
            .map(LlamaTokenData::id)
    }

    fn accept(&mut self, token: LlamaToken) {
        LlamaSampler::accept(self, token);
    }
}

struct ToolDecode<G: Constraint = LlamaSampler> {
    format: Format,
    request: ToolRequest,
    open: LlamaToken,
    grammar: G,
    veto: Option<G>,
    abstained: bool,
    rejected_steps: u32,
    state: ToolState,
    raw: Vec<u8>,
    tokens: Vec<LlamaToken>,
    probability: Option<f32>,
}

type ToolGrammars = (String, Option<String>);

fn tool_grammars(
    format: Format,
    request: &ToolRequest,
    token: &dyn Fn(&str) -> Option<i32>,
) -> Result<Option<ToolGrammars>, Error> {
    if request.allowed.as_ref().is_some_and(Vec::is_empty) {
        return Ok(None);
    }
    let grammar = tools::grammar(format, request, false, token)?;
    let veto = request
        .allowed
        .as_ref()
        .map(|_| tools::grammar(format, request, true, token))
        .transpose()?;
    Ok(Some((grammar, veto)))
}

fn token_probability(logits: &[f32], token: LlamaToken) -> f32 {
    let Some(target) = usize::try_from(token.0).ok().and_then(|i| logits.get(i)) else {
        return 0.0;
    };
    let max = logits.iter().copied().fold(f32::NEG_INFINITY, f32::max);
    let sum: f64 = logits
        .iter()
        .map(|logit| f64::from(logit - max).exp())
        .sum();
    (f64::from(target - max).exp() / sum) as f32
}

impl ToolDecode {
    fn pick(
        &mut self,
        ctx: &LlamaContext,
        index: i32,
        reply: &mut LlamaSampler,
    ) -> Result<Pick, Error> {
        self.step(
            ctx.get_logits_ith(index),
            |token| ctx.model.vocab().is_eog(token),
            || reply.sample(ctx, index),
        )
    }
}

impl<G: Constraint> ToolDecode<G> {
    fn step(
        &mut self,
        logits: &[f32],
        is_eog: impl FnOnce(LlamaToken) -> bool,
        sample_reply: impl FnOnce() -> LlamaToken,
    ) -> Result<Pick, Error> {
        match self.state {
            ToolState::Undecided => {
                let probability = token_probability(logits, self.open);
                self.probability = Some(probability);
                if probability >= self.request.min_call_probability {
                    self.state = ToolState::Call;
                    self.grammar.accept(self.open);
                    if let Some(veto) = &mut self.veto {
                        veto.accept(self.open);
                    }
                    Ok(Pick::Token(self.open))
                } else {
                    self.state = ToolState::Reply;
                    Ok(Pick::Token(sample_reply()))
                }
            }
            ToolState::Reply => Ok(Pick::Token(sample_reply())),
            ToolState::Call => self.constrained(logits, is_eog),
        }
    }

    fn constrained(
        &mut self,
        logits: &[f32],
        is_eog: impl FnOnce(LlamaToken) -> bool,
    ) -> Result<Pick, Error> {
        let best = logits
            .iter()
            .enumerate()
            .max_by(|a, b| a.1.total_cmp(b.1))
            .map(|(i, logit)| (i as i32, *logit))
            .ok_or(super::ToolCallFailure::Invalid)?;
        let preferred = LlamaToken(best.0);
        let token = if self.grammar.allows(preferred, best.1) {
            preferred
        } else {
            self.grammar
                .best(logits)
                .ok_or(super::ToolCallFailure::Invalid)?
        };
        self.rejected_steps += u32::from(token != preferred);
        if self
            .veto
            .as_mut()
            .is_some_and(|veto| !veto.allows(token, logits[token.0 as usize]))
        {
            self.abstained = true;
            return Ok(Pick::Abstain);
        }
        if !is_eog(token) {
            self.grammar.accept(token);
            if let Some(veto) = &mut self.veto {
                veto.accept(token);
            }
        }
        Ok(Pick::Token(token))
    }

    fn finish(&self, reason: FinishReason) -> Result<ToolOutcome, Error> {
        let calls = if self.abstained {
            tools::calls_before_abstention(self.format, &self.raw, &self.request)
        } else if self.state == ToolState::Call {
            tools::finished_calls(
                self.format,
                &self.raw,
                &self.request,
                reason == FinishReason::Eog,
            )?
        } else {
            Vec::<ToolCall>::new()
        };
        Ok(ToolOutcome {
            calls,
            call_probability: self.probability,
            abstained: self.abstained,
            rejected_steps: self.rejected_steps,
        })
    }
}

impl GenerationJob<'_> {
    fn run(
        &mut self,
        ctx: &mut ExecutionContext,
        sampler: &mut LlamaSampler,
        cache: GenerationCache<'_>,
        mut pos: i32,
        mut logits_index: i32,
    ) -> Result<(), Error> {
        let mut decoder = StreamDecoder::new(self.stop_sequences);
        let mut stop_triggered = false;
        let n_ctx = ctx.n_ctx();

        self.finish_reason = FinishReason::OutputLimit;
        for sample_index in 0..self.max_tokens {
            check_cancelled(self.cancel_flag)?;

            let token = match self.tool.as_mut() {
                Some(tool) => match tool.pick(ctx.get()?, logits_index, sampler)? {
                    Pick::Token(token) => token,
                    Pick::Abstain => {
                        self.finish_reason = FinishReason::StopSequence;
                        break;
                    }
                },
                None => sampler.sample(ctx.get()?, logits_index),
            };
            check_cancelled(self.cancel_flag)?;

            if ctx.model.vocab().is_eog(token) {
                self.generated_tokens = self.generated_tokens.saturating_add(1);
                self.finish_reason = FinishReason::Eog;
                break;
            }
            if pos >= n_ctx as i32 {
                self.finish_reason = FinishReason::ContextLimit;
                break;
            }
            self.generated_tokens = self.generated_tokens.saturating_add(1);

            let bytes = ctx.model.vocab().token_to_piece(token, true, None);
            let step = match self.tool.as_mut() {
                Some(tool) if tool.state == ToolState::Call => {
                    tool.raw.extend_from_slice(&bytes);
                    tool.tokens.push(token);
                    DecodeStep {
                        text: None,
                        stop: false,
                    }
                }
                _ => decoder.push_bytes(&bytes),
            };

            if let Some(text) = step.text {
                self.emit_text(text, Some(token.0));
            }
            check_cancelled(self.cancel_flag)?;

            if step.stop {
                stop_triggered = true;
                self.finish_reason = FinishReason::StopSequence;
                break;
            }

            if sample_index + 1 == self.max_tokens {
                break;
            }

            let mut step_batch = token_batch(&[token], pos, true, "Failed to add token")?;
            let allow_gpu = ctx.can_checkpoint_partially();
            if let Err(err) = ctx.run(
                allow_gpu,
                ExecutionState::Replay {
                    tokens: cache.prompt.tokens(),
                    multimodal: cache.multimodal,
                    cancelled: self.cancel_flag,
                },
                |ctx, _, synchronize| {
                    check_cancelled(self.cancel_flag)?;
                    decode_batch(ctx, &mut step_batch, synchronize, "Decode failed")
                },
            ) {
                ctx.clear_kv_cache();
                cache.prompt.clear();
                return Err(err);
            }
            cache.prompt.sync(ctx.epoch());
            cache.prompt.push(token);

            logits_index = 0;
            pos += 1;
        }

        if !stop_triggered {
            let step = decoder.flush();
            if step.stop {
                self.finish_reason = FinishReason::StopSequence;
            }
            if let Some(text) = step.text {
                self.emit_text(text, None);
            }
        }

        check_cancelled(self.cancel_flag)?;

        Ok(())
    }

    fn emit_text(&mut self, text: String, token_id: Option<i32>) {
        self.sink.add(GenerationEvent::Text {
            job_id: self.job_id,
            text,
            token_id,
        });
    }
}

fn build_sampler(
    model: &LlamaModel,
    request: &SamplingParams,
    context_size: i32,
    banned: &[LlamaToken],
) -> Result<LlamaSampler, Error> {
    let mut samplers = Vec::new();
    if !banned.is_empty() {
        let biases: Vec<_> = banned
            .iter()
            .map(|token| LlamaLogitBias::new(*token, f32::NEG_INFINITY))
            .collect();
        samplers.push(LlamaSampler::logit_bias(model.vocab().n_tokens(), &biases));
    }

    let mut repeat_penalty = request.repeat_penalty.unwrap_or(1.0);
    if repeat_penalty <= 0.0 {
        repeat_penalty = 1.0;
    }
    let mut frequency_penalty = request.frequency_penalty.unwrap_or(0.0);
    if frequency_penalty < 0.0 {
        frequency_penalty = 0.0;
    }
    let mut presence_penalty = request.presence_penalty.unwrap_or(0.0);
    if presence_penalty < 0.0 {
        presence_penalty = 0.0;
    }

    if (repeat_penalty - 1.0).abs() > f32::EPSILON
        || frequency_penalty != 0.0
        || presence_penalty != 0.0
    {
        samplers.push(LlamaSampler::penalties(
            model.vocab().n_tokens(),
            context_size,
            repeat_penalty,
            frequency_penalty,
            presence_penalty,
        ));
    }

    if let Some(grammar) = request.grammar.as_deref() {
        samplers.push(
            LlamaSampler::grammar(model, grammar, "root")
                .map_err(|err| Error::InvalidInput(format_error("Invalid grammar", err)))?,
        );
    }

    if let Some(top_k) = request.top_k
        && top_k > 0
    {
        samplers.push(LlamaSampler::top_k(top_k));
    }

    if let Some(top_p) = request.top_p
        && top_p > 0.0
        && top_p < 1.0
    {
        samplers.push(LlamaSampler::top_p(top_p, 1));
    }

    let temperature = request.temperature.unwrap_or(1.0);
    if temperature > 0.0 {
        samplers.push(LlamaSampler::temp(temperature));
        let seed = request.seed.unwrap_or(0);
        let seed = u32::try_from(seed).unwrap_or(0);
        samplers.push(LlamaSampler::dist(seed));
    } else {
        samplers.push(LlamaSampler::greedy());
    }

    Ok(LlamaSampler::chain_simple(samplers))
}

impl LocalContext {
    pub fn measure_text_chat_prompt(&self, request: &ChatRequest) -> Result<usize, Error> {
        self.measure_with_tail(request, None)
    }

    pub(super) fn measure_with_tail(
        &self,
        request: &ChatRequest,
        tail: Option<&Tail>,
    ) -> Result<usize, Error> {
        if request
            .image_paths
            .as_ref()
            .is_some_and(|paths| !paths.is_empty())
        {
            return Err(Error::Unsupported(
                "Text measurement does not count image positions",
            ));
        }
        self.with_model(|model| {
            let prompt = build_prompt(
                model,
                request.messages.clone(),
                request.template_override.clone(),
                request.add_assistant.unwrap_or(true),
                request.tools.as_ref(),
                self.specials.get_or_init(|| vocab::specials(model)),
            )?;
            Ok(tokenize_text_prompt(model, &prompt.text, tail)?.len())
        })
    }

    pub fn truncate_text_chat_messages(
        &self,
        messages: Vec<ChatMessage>,
        max_tokens: u32,
    ) -> Result<Vec<ChatMessage>, Error> {
        let max_tokens = max_tokens.min(self.context_size());
        let mut request = ChatRequest {
            messages,
            ..Default::default()
        };
        loop {
            let tokens = self.measure_text_chat_prompt(&request)?;
            if tokens <= max_tokens as usize {
                return Ok(request.messages);
            }
            let index = request
                .messages
                .iter()
                .rposition(|message| message.role != "system")
                .ok_or(Error::PromptTooLong {
                    tokens,
                    context_size: max_tokens,
                })?;
            let content = std::mem::take(&mut request.messages[index].content);
            let tokens = self.measure_text_chat_prompt(&request)?;
            if tokens > max_tokens as usize {
                if request.messages[..index]
                    .iter()
                    .all(|message| message.role == "system")
                {
                    return Err(Error::PromptTooLong {
                        tokens,
                        context_size: max_tokens,
                    });
                }
                request.messages.remove(index);
                continue;
            }
            let (mut low, mut high) = (0, content.len());
            while low < high {
                let end = content.ceil_char_boundary(low + (high - low).div_ceil(2));
                request.messages[index].content = content[..end].to_owned();
                if self.measure_text_chat_prompt(&request)? <= max_tokens as usize {
                    low = end;
                } else {
                    high = content.floor_char_boundary(end - 1);
                }
            }
            request.messages[index].content = content[..low].to_owned();
            return Ok(request.messages);
        }
    }
}

pub(super) struct Tail {
    text: String,
    tokens: Vec<LlamaToken>,
}

fn splice(
    tail: Option<&Tail>,
    prompt: &str,
    tokenize: &dyn Fn(&str, bool) -> Vec<LlamaToken>,
) -> (Vec<LlamaToken>, bool) {
    if let Some(tail) = tail
        && let Some(suffix) = prompt.strip_prefix(&tail.text)
        && !suffix.is_empty()
    {
        let mut tokens = tail.tokens.clone();
        tokens.extend(tokenize(suffix, false));
        return (tokens, true);
    }
    (tokenize(prompt, true), false)
}

fn token_mark(model: &LlamaModel, text: &str, tokens: &[LlamaToken], at: usize) -> Option<usize> {
    let suffix = model
        .vocab()
        .tokenize(text.get(at..)?.as_bytes(), false, true);
    (!suffix.is_empty() && tokens.ends_with(&suffix)).then(|| tokens.len() - suffix.len())
}

pub(super) fn generate_pass(
    context: &LocalContext,
    request: ChatRequest,
    tail: Option<&Tail>,
    sink: &mut dyn EventSink,
    job_id: JobId,
    cancel_flag: Arc<AtomicBool>,
    start: Instant,
) -> Result<(GenerationSummary, Option<Tail>), Error> {
    let ChatRequest {
        messages,
        template_override,
        add_assistant,
        image_paths,
        mmproj_path,
        media_marker,
        max_tokens,
        temperature,
        top_p,
        top_k,
        repeat_penalty,
        frequency_penalty,
        presence_penalty,
        seed,
        stop_sequences,
        grammar,
        tools: tool_request,
    } = request;
    if let Some(request) = &tool_request {
        if grammar.is_some() {
            return Err(Error::InvalidInput(
                "Tools cannot be combined with a custom grammar".into(),
            ));
        }
        if image_paths.as_ref().is_some_and(|paths| !paths.is_empty()) {
            return Err(Error::Unsupported("Tools are not available with images"));
        }
        request.validate()?;
    }
    let tools_requested = tool_request.is_some();

    let max_tokens = max_tokens.unwrap_or(DEFAULT_GENERATION_MAX_TOKENS);
    let max_tokens = usize::try_from(max_tokens.max(0)).unwrap_or(0);
    let stop_sequences = stop_sequences.unwrap_or_default();

    let mut job = GenerationJob {
        cancel_flag: &cancel_flag,
        sink,
        job_id,
        max_tokens,
        stop_sequences: &stop_sequences,
        prompt_tokens: 0,
        generated_tokens: 0,
        finish_reason: FinishReason::Unknown,
        tool: None,
    };

    let result = match catch_unwind(AssertUnwindSafe(|| {
        context.with_context_and_cache_mut(|ctx, prompt_cache| {
            let add_assistant = add_assistant.unwrap_or(true);
            let mut messages = messages;
            let image_paths = image_paths.unwrap_or_default();
            let marker = media_marker
                .clone()
                .unwrap_or_else(|| mtmd_default_marker().to_string());

            if !image_paths.is_empty() {
                let mut marker_count = messages
                    .iter()
                    .map(|message| message.content.matches(&marker).count())
                    .sum::<usize>();
                if marker_count == 0 {
                    let target_index = messages
                        .iter()
                        .rposition(|message| message.role == "user")
                        .or_else(|| messages.len().checked_sub(1))
                        .ok_or_else(|| {
                            Error::InvalidInput("No chat messages provided".to_string())
                        })?;
                    if !messages[target_index].content.ends_with('\n') {
                        messages[target_index].content.push('\n');
                    }
                    messages[target_index].content.push_str(&marker);
                    marker_count = messages
                        .iter()
                        .map(|message| message.content.matches(&marker).count())
                        .sum();
                }
                if marker_count != image_paths.len() {
                    return Err(Error::InvalidInput(format!(
                        "Found {marker_count} media markers but {} images were provided",
                        image_paths.len()
                    )));
                }
            }

            let built = build_prompt(
                ctx.model,
                messages,
                template_override,
                add_assistant,
                tool_request.as_ref(),
                context.specials.get_or_init(|| vocab::specials(ctx.model)),
            )?;
            let marks = built.marks;
            let prompt = built.text;
            let mut banned = Vec::new();
            if let Some(format) = built.native_format
                && let Some(open) = vocab::single_token(ctx.model, format.open())
            {
                banned.push(open);
                if let Some(request) = tool_request
                    && let Some((grammar, veto)) = tool_grammars(format, &request, &|text| {
                        vocab::single_token(ctx.model, text).map(|token| token.0)
                    })?
                {
                    let compile = |grammar: &str| {
                        LlamaSampler::grammar(ctx.model, grammar, "root").map_err(|error| {
                            Error::InvalidInput(format_error("Invalid tool grammar", error))
                        })
                    };
                    let grammar = compile(&grammar)?;
                    let veto = veto.as_deref().map(compile).transpose()?;
                    job.tool = Some(ToolDecode {
                        format,
                        request,
                        open,
                        grammar,
                        veto,
                        abstained: false,
                        rejected_steps: 0,
                        state: ToolState::Undecided,
                        raw: Vec::new(),
                        tokens: Vec::new(),
                        probability: None,
                    });
                }
            }

            let sampler_request = SamplingParams {
                temperature,
                top_p,
                top_k,
                repeat_penalty,
                frequency_penalty,
                presence_penalty,
                seed,
                grammar: grammar.clone(),
            };

            if image_paths.is_empty() {
                let prompt_tokens = tokenize_text_prompt(ctx.model, &prompt, tail)?;

                let n_ctx = ctx.n_ctx();
                if prompt_tokens.len() as u32 > n_ctx {
                    return Err(Error::PromptTooLong {
                        tokens: prompt_tokens.len(),
                        context_size: n_ctx,
                    });
                }
                job.prompt_tokens =
                    i32::try_from(prompt_tokens.len()).map_err(|_| Error::PromptTooLong {
                        tokens: prompt_tokens.len(),
                        context_size: n_ctx,
                    })?;

                let n_batch = ctx.n_batch() as usize;
                if n_batch == 0 {
                    return Err(Error::InvalidInput("Context batch size is 0".to_string()));
                }

                let locate = |mark: Option<usize>| {
                    mark.filter(|_| ctx.can_checkpoint_partially())
                        .and_then(|at| token_mark(ctx.model, &prompt, &prompt_tokens, at))
                };
                let turn_start = locate(marks.turn_start);
                let turn_end = locate(marks.turn_end);
                let keep = prompt_cache.prepare(ctx.get_mut()?, &prompt_tokens, turn_start);
                prompt_cache.release_on_low_memory(ctx.available_memory());
                let allow_gpu = !cfg!(target_os = "ios")
                    || ctx.can_checkpoint_partially()
                    || prompt_tokens.len() - keep >= MIN_GPU_PROMPT_TOKENS;

                job.sink.add(GenerationEvent::PromptProgress {
                    job_id,
                    processed_tokens: keep as i32,
                    total_tokens: job.prompt_tokens,
                });
                let mut token_offset = keep;
                let mut logits_index: i32 = 0;
                while token_offset < prompt_tokens.len() {
                    check_cancelled(&cancel_flag)?;
                    let checkpoints = [
                        (turn_start, Mark::TurnStart),
                        (turn_end, Mark::TurnEnd),
                        (prompt_cache.pending_divergence(), Mark::Divergence),
                    ];
                    let stop = next_prompt_stop(
                        token_offset,
                        prompt_tokens.len(),
                        checkpoints.map(|(position, _)| position),
                    );
                    let decoded = ctx.run(
                        allow_gpu,
                        ExecutionState::Replay {
                            tokens: prompt_cache.tokens(),
                            multimodal: None,
                            cancelled: &cancel_flag,
                        },
                        |ctx, batch_size, synchronize| {
                            check_cancelled(&cancel_flag)?;
                            let end = (token_offset + batch_size).min(stop);
                            let chunk = &prompt_tokens[token_offset..end];
                            let mut batch = token_batch(
                                chunk,
                                token_offset as i32,
                                end == prompt_tokens.len() || synchronize,
                                "Failed to add prompt token",
                            )?;
                            decode_batch(ctx, &mut batch, synchronize, "Prompt decode failed")?;
                            check_cancelled(&cancel_flag)?;
                            Ok(end)
                        },
                    );
                    let end = match decoded {
                        Ok(end) => end,
                        Err(err) => {
                            ctx.clear_kv_cache();
                            prompt_cache.clear();
                            return Err(err);
                        }
                    };
                    let chunk = &prompt_tokens[token_offset..end];
                    prompt_cache.sync(ctx.epoch());
                    prompt_cache.extend(chunk);
                    let available = ctx.available_memory();
                    for (position, mark) in checkpoints {
                        if position == Some(end) {
                            prompt_cache.capture(ctx.get()?, mark, available);
                        }
                    }

                    if end == prompt_tokens.len() {
                        logits_index = (chunk.len() - 1) as i32;
                    }
                    token_offset = end;
                    job.sink.add(GenerationEvent::PromptProgress {
                        job_id,
                        processed_tokens: end as i32,
                        total_tokens: job.prompt_tokens,
                    });
                }

                let mut sampler =
                    build_sampler(ctx.model, &sampler_request, ctx.n_ctx() as i32, &banned)?;
                sampler.accept_many(prompt_tokens.iter());

                let pos = prompt_tokens.len() as i32;
                job.run(
                    ctx,
                    &mut sampler,
                    GenerationCache {
                        prompt: prompt_cache,
                        multimodal: None,
                    },
                    pos,
                    logits_index,
                )?;

                return Ok(Some((prompt, prompt_tokens)));
            }

            let mmproj_path = mmproj_path.ok_or_else(|| {
                Error::InvalidInput(
                    "mmproj_path is required when image_paths are provided".to_string(),
                )
            })?;
            let mtmd_ctx = context.cached_mtmd_context(ctx.model, &mmproj_path, &marker)?;

            let mut bitmaps = Vec::with_capacity(image_paths.len());
            for image_path in &image_paths {
                check_cancelled(&cancel_flag)?;
                if !Path::new(image_path).exists() {
                    return Err(Error::NotFound {
                        what: "Image file",
                        path: image_path.clone(),
                    });
                }
                let bitmap =
                    MtmdBitmap::from_file(&mtmd_ctx, image_path, false).map_err(|err| {
                        Error::Llama {
                            op: "Failed to load image",
                            message: err.to_string(),
                        }
                    })?;
                if bitmap.is_audio() {
                    return Err(Error::Unsupported("Audio inputs are not supported"));
                }
                bitmaps.push(bitmap);
            }
            let bitmap_refs = bitmaps.iter().collect::<Vec<_>>();

            let add_special = should_add_bos(ctx.model, &prompt);
            let input_text = MtmdInputText {
                text: prompt,
                add_special,
                parse_special: true,
            };

            let chunks =
                mtmd_ctx
                    .tokenize(input_text, &bitmap_refs)
                    .map_err(|err| Error::Llama {
                        op: "Failed to tokenize multimodal input",
                        message: err.to_string(),
                    })?;

            if chunks.is_empty() {
                return Err(Error::InvalidInput("Prompt produced no tokens".to_string()));
            }

            let n_ctx = ctx.n_ctx();
            let total_positions = chunks.total_positions();
            if total_positions as u32 > n_ctx {
                return Err(Error::PromptTooLong {
                    tokens: total_positions as usize,
                    context_size: n_ctx,
                });
            }
            job.prompt_tokens =
                i32::try_from(chunks.total_tokens()).map_err(|_| Error::PromptTooLong {
                    tokens: chunks.total_tokens(),
                    context_size: n_ctx,
                })?;

            let n_batch = ctx.n_batch() as i32;
            if n_batch <= 0 {
                return Err(Error::InvalidInput("Context batch size is 0".to_string()));
            }

            ctx.clear_kv_cache();
            prompt_cache.clear();
            check_cancelled(&cancel_flag)?;

            let multimodal = MultimodalPrompt {
                context: &mtmd_ctx,
                chunks: &chunks,
            };
            let n_past = ctx.run(
                true,
                ExecutionState::Replay {
                    tokens: &[],
                    multimodal: None,
                    cancelled: &cancel_flag,
                },
                |ctx, batch_size, synchronize| {
                    check_cancelled(&cancel_flag)?;
                    multimodal.eval(ctx, batch_size, synchronize)
                },
            )?;
            check_cancelled(&cancel_flag)?;

            let mut sampler =
                build_sampler(ctx.model, &sampler_request, ctx.n_ctx() as i32, &banned)?;
            let mut prompt_tokens = Vec::new();
            for index in 0..chunks.len() {
                if let Some(chunk) = chunks.get(index)
                    && let Some(tokens) = chunk.text_tokens()
                {
                    prompt_tokens.extend_from_slice(tokens);
                }
            }
            sampler.accept_many(prompt_tokens.iter());

            job.run(
                ctx,
                &mut sampler,
                GenerationCache {
                    prompt: &mut PromptCache::default(),
                    multimodal: Some(multimodal),
                },
                n_past,
                -1,
            )?;

            Ok(None)
        })
    })) {
        Ok(inner) => inner,
        Err(_) => {
            context.invalidate_cache();
            Err(Error::Panicked)
        }
    };
    let prompt = result?;
    let mut next_tail = None;

    let tools = match job.tool.take() {
        Some(tool) => {
            let outcome = tool.finish(job.finish_reason)?;
            if !outcome.abstained
                && !outcome.calls.is_empty()
                && let Some((mut text, mut tokens)) = prompt
                && let Ok(raw) = std::str::from_utf8(&tool.raw)
            {
                text.push_str(raw);
                tokens.extend(tool.tokens);
                next_tail = Some(Tail { text, tokens });
            }
            Some(outcome)
        }
        None if tools_requested => Some(ToolOutcome::default()),
        None => None,
    };
    let summary = GenerationSummary {
        job_id,
        prompt_tokens: Some(job.prompt_tokens),
        generated_tokens: Some(job.generated_tokens),
        total_time_ms: Some(start.elapsed().as_millis() as i64),
        finish_reason: job.finish_reason,
        tools,
    };

    Ok((summary, next_tail))
}

pub fn cancel(job_id: JobId) {
    if job_id <= 0 {
        cancel_all();
        return;
    }
    if let Some(flag) = lock(cancel_flags()).get(&job_id) {
        flag.store(true, Ordering::Relaxed);
    }
}

#[cfg(test)]
mod tests {
    use super::{StreamDecoder, token_probability};
    use llama_cpp_2::token::LlamaToken;

    fn toy_tokens(text: &str, first: bool) -> Vec<LlamaToken> {
        match (text, first) {
            ("startend", true) => vec![LlamaToken(1), LlamaToken(2)],
            ("end", false) => vec![LlamaToken(5), LlamaToken(6)],
            _ => vec![LlamaToken(7)],
        }
    }

    #[derive(Default)]
    struct TestGrammar {
        legal: Vec<LlamaToken>,
        accepted: Vec<LlamaToken>,
    }

    impl super::Constraint for TestGrammar {
        fn allows(&mut self, token: LlamaToken, _: f32) -> bool {
            self.legal.contains(&token)
        }

        fn best(&mut self, logits: &[f32]) -> Option<LlamaToken> {
            logits
                .iter()
                .enumerate()
                .filter(|(id, _)| self.legal.contains(&LlamaToken(*id as i32)))
                .max_by(|(_, a), (_, b)| a.total_cmp(b))
                .map(|(id, _)| LlamaToken(id as i32))
        }

        fn accept(&mut self, token: LlamaToken) {
            self.accepted.push(token);
        }
    }

    fn decoder(allowed: &[i32], veto: Option<&[i32]>) -> super::ToolDecode<TestGrammar> {
        let grammar = |ids: &[i32]| TestGrammar {
            legal: ids.iter().copied().map(LlamaToken).collect(),
            ..Default::default()
        };
        let mut request = crate::todo::chat_tools("Buy milk", &[]);
        request.min_call_probability = 0.5;
        super::ToolDecode {
            format: super::Format::Lfm,
            request,
            open: LlamaToken(0),
            grammar: grammar(allowed),
            veto: veto.map(grammar),
            abstained: false,
            rejected_steps: 0,
            state: super::ToolState::Undecided,
            raw: Vec::new(),
            tokens: Vec::new(),
            probability: None,
        }
    }

    fn open(decoder: &mut super::ToolDecode<TestGrammar>) {
        assert_eq!(
            decoder
                .step(&[10.0, 0.0], |_| false, || panic!("expected tool opening"))
                .unwrap(),
            super::Pick::Token(LlamaToken(0))
        );
    }

    #[test]
    fn the_open_token_is_accepted_by_both_grammars() {
        let mut decoder = decoder(&[], Some(&[]));
        open(&mut decoder);
        assert_eq!(decoder.grammar.accepted, [LlamaToken(0)]);
        assert_eq!(decoder.veto.unwrap().accepted, [LlamaToken(0)]);
    }

    #[test]
    fn a_low_call_probability_never_touches_the_grammars() {
        let mut decoder = decoder(&[], Some(&[]));
        assert_eq!(
            decoder
                .step(&[0.0, 10.0], |_| false, || LlamaToken(1))
                .unwrap(),
            super::Pick::Token(LlamaToken(1))
        );
        assert!(decoder.grammar.accepted.is_empty());
        assert!(decoder.veto.unwrap().accepted.is_empty());
    }

    #[test]
    fn the_fallback_token_counts_a_rejected_step() {
        let mut decoder = decoder(&[1], None);
        open(&mut decoder);
        assert_eq!(
            decoder
                .step(&[10.0, 1.0], |_| false, || panic!("expected tool call"))
                .unwrap(),
            super::Pick::Token(LlamaToken(1))
        );
        assert_eq!(decoder.rejected_steps, 1);
        assert_eq!(decoder.grammar.accepted, [LlamaToken(0), LlamaToken(1)]);
    }

    #[test]
    fn a_vetoed_token_abstains_and_is_not_accepted() {
        let mut decoder = decoder(&[1], Some(&[]));
        open(&mut decoder);
        assert_eq!(
            decoder
                .step(&[0.0, 10.0], |_| false, || panic!("expected tool call"))
                .unwrap(),
            super::Pick::Abstain
        );
        assert!(decoder.abstained);
        assert_eq!(decoder.grammar.accepted, [LlamaToken(0)]);
        assert_eq!(decoder.veto.unwrap().accepted, [LlamaToken(0)]);
    }

    #[test]
    fn eog_is_not_fed_to_the_grammars() {
        let mut decoder = decoder(&[1], Some(&[1]));
        open(&mut decoder);
        assert_eq!(
            decoder
                .step(
                    &[0.0, 10.0],
                    |token| token == LlamaToken(1),
                    || panic!("expected tool call")
                )
                .unwrap(),
            super::Pick::Token(LlamaToken(1))
        );
        assert_eq!(decoder.grammar.accepted, [LlamaToken(0)]);
        assert_eq!(decoder.veto.unwrap().accepted, [LlamaToken(0)]);
    }

    #[test]
    fn no_legal_token_is_invalid() {
        let mut decoder = decoder(&[], None);
        open(&mut decoder);
        assert!(
            decoder
                .step(&[10.0, 0.0], |_| false, || panic!("expected tool call"))
                .is_err()
        );
    }

    #[test]
    fn only_the_veto_grammar_is_narrowed() {
        for format in [
            super::Format::Gemma,
            super::Format::Lfm,
            super::Format::Qwen,
        ] {
            let mut request = crate::todo::chat_tools("Buy milk", &[]);
            let token = |_: &str| Some(1);
            let (full, no_veto) = super::tool_grammars(format, &request, &token)
                .unwrap()
                .unwrap();
            assert!(no_veto.is_none());
            request.allowed = Some(vec![crate::todo::SAVE_TOOL.into()]);
            let (same, veto) = super::tool_grammars(format, &request, &token)
                .unwrap()
                .unwrap();
            assert_eq!(same, full);
            assert!(
                veto.unwrap()
                    .lines()
                    .any(|line| line.starts_with("call ::=")
                        && !line.contains(crate::todo::LIST_TOOL))
            );
            request.allowed = Some(vec![]);
            assert!(
                super::tool_grammars(format, &request, &token)
                    .unwrap()
                    .is_none()
            );
        }
    }

    #[test]
    fn spliced_tokens_keep_the_sampled_tail() {
        let tail = super::Tail {
            text: "start".into(),
            tokens: vec![LlamaToken(8), LlamaToken(9)],
        };
        let (tokens, spliced) = super::splice(Some(&tail), "startend", &toy_tokens);
        assert!(spliced);
        assert_eq!(
            tokens,
            [LlamaToken(8), LlamaToken(9), LlamaToken(5), LlamaToken(6)]
        );
    }

    #[test]
    fn measure_counts_the_tokens_the_pass_will_decode() {
        let tail = super::Tail {
            text: "start".into(),
            tokens: vec![LlamaToken(8), LlamaToken(9)],
        };
        let canonical = super::splice(None, "startend", &toy_tokens).0.len();
        let measured = super::splice(Some(&tail), "startend", &toy_tokens).0.len();
        assert_eq!((canonical, measured), (2, 4));
    }

    #[test]
    fn a_tail_that_is_not_a_prefix_falls_back() {
        for text in ["different", "startend"] {
            let tail = super::Tail {
                text: text.into(),
                tokens: vec![LlamaToken(8), LlamaToken(9)],
            };
            assert_eq!(
                super::splice(Some(&tail), "startend", &toy_tokens),
                (vec![LlamaToken(1), LlamaToken(2)], false)
            );
        }
    }

    #[test]
    #[ignore = "requires ENSU_TEST_MODEL pointing to a local attention GGUF model"]
    fn splice_reuses_a_non_canonical_tail() {
        use super::{
            ChatMessage, ChatRequest, GenerationEvent, JobGuard, LocalContext, Tail, build_prompt,
            generate_pass, register_job, should_add_bos, token_batch, vocab,
        };
        use crate::llm::{ContextParams, Model, ModelLoadParams};
        use std::time::Instant;

        let model = Model::load(ModelLoadParams {
            model_path: std::env::var("ENSU_TEST_MODEL").unwrap(),
            n_gpu_layers: Some(99),
            use_mmap: Some(true),
            use_mlock: None,
        })
        .unwrap();
        let context = LocalContext::new(
            &model,
            ContextParams {
                context_size: Some(1024),
                n_threads: Some(4),
                n_threads_generation: None,
                n_batch: Some(128),
            },
        )
        .unwrap();
        let request = ChatRequest {
            messages: vec![
                ChatMessage::new("user", "Greet me."),
                ChatMessage::new("assistant", "Hello"),
                ChatMessage::new("user", "Say it again."),
            ],
            temperature: Some(0.0),
            max_tokens: Some(1),
            ..Default::default()
        };
        let model = model.model();
        let prompt = build_prompt(
            model,
            request.messages.clone(),
            None,
            true,
            None,
            &vocab::specials(model),
        )
        .unwrap()
        .text;
        let (prefix, _) = prompt.split_once("Hello").unwrap();
        let mut tokens =
            model
                .vocab()
                .tokenize(prefix.as_bytes(), should_add_bos(model, prefix), true);
        for byte in b"Hello" {
            tokens.extend(
                model
                    .vocab()
                    .tokenize(std::slice::from_ref(byte), false, true),
            );
        }
        let text = format!("{prefix}Hello");
        assert_ne!(
            tokens,
            model
                .vocab()
                .tokenize(text.as_bytes(), should_add_bos(model, &text), true)
        );
        let tail = Tail { text, tokens };
        context
            .with_context_and_cache_mut(|ctx, cache| {
                let mut batch = token_batch(&tail.tokens, 0, true, "Failed to build test prefix")?;
                super::decode_batch(
                    ctx.get_mut()?,
                    &mut batch,
                    false,
                    "Failed to decode test prefix",
                )?;
                cache.extend(&tail.tokens);
                Ok(())
            })
            .unwrap();
        let measured = context.measure_with_tail(&request, Some(&tail)).unwrap();
        let mut reused = None;
        let (job, flag) = register_job();
        let _guard = JobGuard(job);
        let (summary, _) = generate_pass(
            &context,
            request,
            Some(&tail),
            &mut |event| {
                if let GenerationEvent::PromptProgress {
                    processed_tokens, ..
                } = event
                {
                    reused.get_or_insert(processed_tokens);
                }
            },
            job,
            flag,
            Instant::now(),
        )
        .unwrap();
        assert_eq!(reused, Some(tail.tokens.len() as i32));
        assert_eq!(summary.prompt_tokens, Some(measured as i32));
    }

    #[test]
    fn token_probability_is_the_softmax_share() {
        let logits = [0.0, (3.0_f32).ln(), 0.0];
        assert!((token_probability(&logits, LlamaToken(1)) - 0.6).abs() < 1e-6);
        assert!((token_probability(&logits, LlamaToken(0)) - 0.2).abs() < 1e-6);
        let large = [1000.0, 1000.0];
        assert!((token_probability(&large, LlamaToken(0)) - 0.5).abs() < 1e-6);
        assert_eq!(token_probability(&logits, LlamaToken(3)), 0.0);
        assert_eq!(token_probability(&logits, LlamaToken(-1)), 0.0);
    }

    #[test]
    fn stream_decoder_emits_complete_utf8() {
        let mut decoder = StreamDecoder::new(&[]);
        let step = decoder.push_bytes(&[0xF0, 0x9F]);
        assert!(step.text.is_none());
        assert!(!step.stop);

        let step = decoder.push_bytes(&[0x99, 0x82]);
        assert_eq!(step.text.as_deref(), Some("🙂"));
        assert!(!step.stop);
    }

    #[test]
    fn stop_sequences_are_withheld_across_stream_boundaries() {
        for (pieces, stops, expected, stopped) in [
            (
                vec!["hello <", "END", "> ignored"],
                vec!["<END>"],
                "hello ",
                true,
            ),
            (vec!["🙂é", "FIN rest"], vec!["éFIN"], "🙂", true),
            (vec!["hello <EN"], vec!["<END>"], "hello <EN", false),
            (vec!["hello <E", "lse"], vec!["<END>"], "hello <Else", false),
            (
                vec!["before STOP after END"],
                vec!["END", "STOP"],
                "before ",
                true,
            ),
            (vec!["hello", " world"], vec![""], "hello world", false),
            (
                vec!["{\"fragment", "_start_byte\":0"],
                vec!["{\"fragment_start_byte\":"],
                "",
                true,
            ),
        ] {
            let mut decoder =
                StreamDecoder::new(&stops.into_iter().map(str::to_owned).collect::<Vec<_>>());
            let mut output = String::new();
            let mut did_stop = false;
            for piece in pieces {
                let step = decoder.push_bytes(piece.as_bytes());
                output.push_str(step.text.as_deref().unwrap_or(""));
                if step.stop {
                    did_stop = true;
                    break;
                }
            }
            if !did_stop {
                let step = decoder.flush();
                output.push_str(step.text.as_deref().unwrap_or(""));
                did_stop = step.stop;
            }
            assert_eq!(output, expected);
            assert_eq!(did_stop, stopped);
        }
    }
}
