use std::sync::atomic::{AtomicBool, AtomicI64, Ordering};
use std::sync::{Arc, Mutex};

use crate::db::{self, AttachmentMeta, Backend, ChatDb, chat::ConversationSnapshot};
use crate::llm::{self, EventSink, GenerationEvent, GenerationSummary, ToolOutcome};
use crate::todo::{Todo, follow_up::FollowUp};
use crate::tools::turn as tool_turn;

use super::prompt::{Answer, ReplyMode, save_prepared_reply};
use super::*;

pub(crate) struct TurnInput {
    pub session: Uuid,
    pub messages: Vec<Message>,
    pub expected_user_text: String,
    pub system: String,
    pub current: String,
    pub history_query: Option<String>,
    pub context: usize,
    pub output: Option<usize>,
    pub state: Option<ConversationState>,
    pub candidates: GroundingCandidates,
    pub tools: TurnTools,
}

#[derive(Debug, Clone, Default)]
pub(crate) struct TurnTools {
    pub tools: Option<ToolRequest>,
    pub history: std::collections::HashMap<Uuid, ToolTurnHistory>,
    pub current_override: Option<String>,
}

pub(crate) struct PreparedTurn {
    pub preparation: Preparation,
    pub budget: GenerationBudget,
    pub grounding: FittedGrounding,
    pub tools: Option<ToolRequest>,
}

pub(crate) fn prepare_turn(
    input: TurnInput,
    effects: &mut impl Effects,
) -> Result<PreparedTurn, PrepareError> {
    prepare_turn_with_anchor(input, None, effects)
}

pub(super) fn prepare_turn_with_anchor(
    mut input: TurnInput,
    anchor: Option<GroundingAnchor>,
    effects: &mut impl Effects,
) -> Result<PreparedTurn, PrepareError> {
    effects.check_current()?;
    validate_path(&input.messages)?;
    if input
        .messages
        .first()
        .is_some_and(|message| message.session_uuid != input.session)
    {
        return Err(Error::InvalidHistory.into());
    }
    let current = input.messages.last().ok_or(Error::InvalidHistory)?;
    if current.sender != Sender::SelfUser || current.text != input.expected_user_text {
        return Err(PrepareError::Stale);
    }
    let budget = resolve_generation_budget(input.context, input.output)?;
    let asked = input
        .tools
        .current_override
        .take()
        .unwrap_or_else(|| input.current.clone());
    let tools = match input.tools.tools.take() {
        Some(tools)
            if effects.supports_tools()
                && effects.measure(
                    &answer_messages(&input.system, None, &[], &asked),
                    Some(&tools),
                )? <= budget.input =>
        {
            input.current = asked;
            Some(tools)
        }
        _ => None,
    };
    let required = input
        .history_query
        .as_deref()
        .map(|query| {
            requested_history(&input.messages[..input.messages.len() - 1], query, || {
                effects.check_cancelled()
            })
        })
        .transpose()?
        .flatten();
    effects.check_cancelled()?;
    let grounding_plan = input.candidates.select_sources(Some(
        input.history_query.as_deref().unwrap_or(&input.current),
    ))?;
    let placement = if effects.supports_partial_prompt_reuse() {
        GroundingPlacement::CurrentTurn
    } else {
        GroundingPlacement::System
    };
    let grounding = fit_grounding_with_history(
        &grounding_plan,
        required.as_ref(),
        &input.system,
        &input.current,
        budget.input,
        placement,
        |messages| {
            effects.check_cancelled()?;
            let tokens = effects.measure(messages, tools.as_ref())?;
            effects.check_cancelled()?;
            Ok(tokens)
        },
    )?;
    effects.check_current()?;
    if let Some(required) = required.filter(|_| grounding.history_included) {
        input.current = required.prepend_required(&input.current);
        input.history_query = None;
    }
    let prompt_grounding = match (placement, grounding.context.as_ref()) {
        (GroundingPlacement::CurrentTurn, Some(context)) => {
            Some(PromptGrounding::new(context, anchor, &input.messages)?)
        }
        _ => {
            (input.system, input.current) =
                placement.apply(&input.system, &input.current, grounding.context.as_ref());
            None
        }
    };
    input.messages.pop();
    let preparation = Preparation::new(
        input.session,
        input.messages,
        input.system,
        input.current,
        budget.context,
        budget.output,
        input.state,
    )?
    .with_history_query(input.history_query)
    .with_grounding(prompt_grounding)
    .with_tools(input.tools.history, tools.clone());
    effects.check_current()?;
    Ok(PreparedTurn {
        preparation,
        budget,
        grounding,
        tools,
    })
}

pub struct TurnRequest {
    pub session: Uuid,
    pub system: String,
    pub current: String,
    pub expected_user_text: String,
    pub history_query: Option<String>,
    pub context: usize,
    pub output: Option<usize>,
    pub candidates: GroundingCandidates,
}

pub struct TurnDraft<'a, B: Backend> {
    db: &'a ChatDb<B>,
    input: TurnInput,
    todos: Vec<Todo>,
}

struct ToolSession {
    request: ToolRequest,
    follow_up: FollowUp,
}

enum TurnPhase {
    Prepared,
    Interrupted,
    Completed(Option<ToolOutcome>),
}

impl TurnPhase {
    fn calls(&self) -> Option<&ToolOutcome> {
        match self {
            Self::Completed(Some(outcome)) if !outcome.calls.is_empty() => Some(outcome),
            _ => None,
        }
    }
}

struct TurnState {
    prepared: PreparationResult,
    phase: TurnPhase,
    text: String,
}

pub struct Turn {
    budget: GenerationBudget,
    grounding: FittedGrounding,
    cache: Option<Arc<GroundingCache>>,
    tools: Option<ToolSession>,
    running: Mutex<()>,
    stopped: AtomicBool,
    job_id: AtomicI64,
    state: Mutex<TurnState>,
}

impl<B: Backend> TurnDraft<'_, B> {
    pub fn prepare(
        self,
        cache: Option<Arc<GroundingCache>>,
        effects: &mut impl Effects,
    ) -> Result<Turn, PrepareError> {
        let mut prepared = match &cache {
            Some(cache) => cache.prepare_turn(self.input, effects)?,
            None => prepare_turn(self.input, effects)?,
        };
        let result = prepared.preparation.run(effects)?;
        effects.check_current()?;
        let tools = prepared.tools.map(|request| ToolSession {
            follow_up: FollowUp::new(self.todos, self.db.now_ms(), request.quote_source.clone()),
            request,
        });
        Ok(Turn {
            budget: prepared.budget,
            grounding: prepared.grounding,
            cache,
            tools,
            running: Mutex::new(()),
            stopped: AtomicBool::new(false),
            job_id: AtomicI64::new(0),
            state: Mutex::new(TurnState {
                prepared: result,
                phase: TurnPhase::Prepared,
                text: String::new(),
            }),
        })
    }
}

impl Turn {
    pub fn begin<'a, B: Backend>(
        db: &'a ChatDb<B>,
        snapshot: &ConversationSnapshot,
        request: TurnRequest,
        zone: &impl chrono::TimeZone,
    ) -> db::Result<TurnDraft<'a, B>> {
        let tools = tool_turn::turn_tools(db, snapshot, &request.expected_user_text, zone)?;
        Ok(TurnDraft {
            db,
            input: TurnInput {
                session: request.session,
                messages: snapshot.messages().to_vec(),
                expected_user_text: request.expected_user_text,
                system: request.system,
                current: request.current,
                history_query: request.history_query,
                context: request.context,
                output: request.output,
                state: snapshot.state().cloned(),
                candidates: request.candidates,
                tools,
            },
            todos: snapshot.todos().to_vec(),
        })
    }

    fn state(&self) -> std::sync::MutexGuard<'_, TurnState> {
        self.state
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    pub fn messages(&self) -> Vec<ChatMessage> {
        self.state().prepared.messages.clone()
    }

    pub fn max_tokens(&self) -> usize {
        self.budget.output
    }

    pub fn budget(&self) -> &GenerationBudget {
        &self.budget
    }

    pub fn grounding(&self) -> &FittedGrounding {
        &self.grounding
    }

    pub fn tools(&self) -> Option<&ToolRequest> {
        self.tools.as_ref().map(|session| &session.request)
    }

    pub fn tools_mut(&mut self) -> Option<&mut ToolRequest> {
        self.tools.as_mut().map(|session| &mut session.request)
    }

    #[cfg(all(test, feature = "sqlite"))]
    pub(super) fn has_outcome(&self) -> bool {
        matches!(self.state().phase, TurnPhase::Completed(Some(_)))
    }

    pub fn is_saved(&self) -> bool {
        self.state().prepared.is_saved()
    }

    pub fn generate(
        &self,
        runner: &mut dyn PassRunner,
        sampling: llm::Sampling,
        sink: &mut dyn EventSink,
        zone: &impl chrono::TimeZone,
    ) -> Result<GenerationSummary, llm::Error> {
        self.run(
            runner,
            || ChatRequest {
                messages: self.messages(),
                max_tokens: Some(self.budget.output as i32),
                temperature: sampling.temperature,
                top_p: sampling.top_p,
                top_k: sampling.top_k,
                repeat_penalty: sampling.repeat_penalty,
                frequency_penalty: sampling.frequency_penalty,
                presence_penalty: sampling.presence_penalty,
                seed: sampling.seed,
                ..Default::default()
            },
            sink,
            zone,
        )
    }

    pub fn stop(&self) {
        self.stopped.store(true, Ordering::SeqCst);
        let job_id = self.job_id.load(Ordering::SeqCst);
        if job_id > 0 {
            llm::cancel(job_id);
        }
    }

    fn check_cancelled(&self, runner: &dyn PassRunner) -> Result<(), llm::Error> {
        if self.stopped.load(Ordering::SeqCst) || runner.cancelled() {
            return Err(llm::Error::Cancelled);
        }
        Ok(())
    }

    pub fn generate_request(
        &self,
        runner: &mut dyn PassRunner,
        request: ChatRequest,
        sink: &mut dyn EventSink,
        zone: &impl chrono::TimeZone,
    ) -> Result<GenerationSummary, llm::Error> {
        self.run(runner, || request, sink, zone)
    }

    fn run(
        &self,
        runner: &mut dyn PassRunner,
        request: impl FnOnce() -> ChatRequest,
        sink: &mut dyn EventSink,
        zone: &impl chrono::TimeZone,
    ) -> Result<GenerationSummary, llm::Error> {
        let _running = self
            .running
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        {
            let mut state = self.state();
            state.phase = TurnPhase::Interrupted;
            state.text.clear();
        }
        let job_id = runner.job_id();
        self.job_id.store(job_id, Ordering::SeqCst);
        self.check_cancelled(runner)?;
        let mut request = request();
        request.tools = self.tools().cloned();
        let mut tee = |event| {
            if let GenerationEvent::Text { text: piece, .. } = &event {
                self.state()
                    .text
                    .extend(piece.chars().filter(|&c| c != '\0'));
            }
            sink.add(event);
        };
        let max_tokens = request.max_tokens.unwrap_or(8192);
        let follow_up = self
            .tools
            .as_ref()
            .map(|session| (&session.follow_up, request.clone()));
        let first = runner.pass(request, &mut tee)?;
        self.check_cancelled(runner)?;
        let remaining = max_tokens
            .saturating_sub(first.generated_tokens.unwrap_or(i32::MAX))
            .max(0);
        let next = follow_up
            .zip(first.tools.as_ref())
            .filter(|_| remaining > 0)
            .and_then(|((follow_up, request), outcome)| follow_up.next(request, outcome, zone));
        let mut summary = first;
        if let Some(mut next) = next {
            let measured = runner.measure(&next)?;
            self.check_cancelled(runner)?;
            if measured.saturating_add(remaining as usize) <= runner.context_size() {
                next.max_tokens = Some(remaining);
                let previous_text_len = self.state().text.len();
                match runner.pass(next, &mut tee) {
                    Ok(second) => summary = merge(summary, second),
                    Err(llm::Error::ToolCall(_)) if self.check_cancelled(runner).is_ok() => {
                        self.state().text.truncate(previous_text_len);
                        tee(GenerationEvent::Text {
                            job_id,
                            text: FollowUp::unfinished().into(),
                            token_id: None,
                        });
                    }
                    Err(error) => return Err(error),
                }
            }
        }
        self.check_cancelled(runner)?;
        sink.add(GenerationEvent::Done {
            summary: summary.clone(),
        });
        self.state().phase = TurnPhase::Completed(summary.tools.clone());
        Ok(summary)
    }

    pub fn finish<B: Backend>(
        &self,
        db: &ChatDb<B>,
        snapshot: &ConversationSnapshot,
        stopped: bool,
        zone: &impl chrono::TimeZone,
    ) -> db::Result<Option<FinishedTurn>> {
        let _running = self
            .running
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let mut state = self.state();
        let stopped = stopped || self.stopped.load(Ordering::SeqCst);
        let TurnState {
            prepared,
            phase,
            text,
        } = &mut *state;
        let mode = if !stopped && matches!(phase, TurnPhase::Completed(_)) {
            ReplyMode::ToolAware(phase.calls())
        } else {
            ReplyMode::Plain
        };
        let text = text.trim();
        if text.is_empty() && !prepared.is_saved() {
            match mode {
                ReplyMode::Plain => return Ok(None),
                ReplyMode::ToolAware(None) if !tool_turn::is_applied_retry(db, snapshot)? => {
                    return Ok(None);
                }
                _ => {}
            }
        }
        let answer = self.answer(text, Vec::new(), mode);
        let finished = self.save(db, snapshot, prepared, answer, zone)?;
        if let TurnPhase::Completed(outcome) = phase {
            *outcome = None;
        }
        Ok(Some(finished))
    }

    pub fn finish_text<B: Backend>(
        &self,
        db: &ChatDb<B>,
        snapshot: &ConversationSnapshot,
        text: &str,
        attachments: Vec<AttachmentMeta>,
        zone: &impl chrono::TimeZone,
    ) -> db::Result<FinishedTurn> {
        let mut state = self.state();
        let TurnState {
            prepared,
            phase,
            text: streamed,
        } = &mut *state;
        let calls = phase.calls();
        let text = if calls.is_some() { streamed } else { text };
        let answer = self.answer(text, attachments, ReplyMode::ToolAware(calls));
        let finished = self.save(db, snapshot, prepared, answer, zone)?;
        if let TurnPhase::Completed(outcome) = phase {
            *outcome = None;
        }
        Ok(finished)
    }

    fn answer<'a>(
        &'a self,
        text: &'a str,
        attachments: Vec<AttachmentMeta>,
        mode: ReplyMode<'a>,
    ) -> Answer<'a> {
        let (sources, passages) = self
            .grounding
            .context
            .as_ref()
            .map(|grounded| {
                (
                    grounded.sources.as_slice(),
                    grounded.included_passages.clone(),
                )
            })
            .unwrap_or_default();
        Answer {
            text,
            sources,
            passages,
            attachments,
            mode,
        }
    }

    fn save<B: Backend>(
        &self,
        db: &ChatDb<B>,
        snapshot: &ConversationSnapshot,
        prepared: &mut PreparationResult,
        answer: Answer<'_>,
        zone: &impl chrono::TimeZone,
    ) -> db::Result<FinishedTurn> {
        save_prepared_reply(
            self.cache.as_deref(),
            db,
            snapshot,
            prepared,
            answer,
            &|outcome, now| {
                self.tools
                    .as_ref()
                    .is_none_or(|tools| tools.follow_up.can_finish(outcome, now, zone))
            },
            zone,
        )
    }
}

fn merge(mut first: GenerationSummary, mut second: GenerationSummary) -> GenerationSummary {
    if let Some(mut outcome) = first.tools.take() {
        if let Some(later) = second.tools.take() {
            if !later.calls.is_empty() {
                outcome.calls.extend(later.calls);
                outcome.call_probability = outcome
                    .call_probability
                    .zip(later.call_probability)
                    .map(|(first, second)| first.min(second));
            }
            outcome.abstained |= later.abstained;
            outcome.rejected_steps += later.rejected_steps;
        }
        second.tools = Some(outcome);
    }
    second.prompt_tokens = first
        .prompt_tokens
        .zip(second.prompt_tokens)
        .map(|(first, second)| first + second);
    second.generated_tokens = first
        .generated_tokens
        .zip(second.generated_tokens)
        .map(|(first, second)| first + second);
    second
}
