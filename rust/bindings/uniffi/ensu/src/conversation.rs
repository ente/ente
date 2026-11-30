use std::sync::{
    Arc, Mutex, OnceLock,
    atomic::{AtomicBool, AtomicI64, Ordering},
};

use ente_ensu::{conversation as core, db, llm, retrieval};
use thiserror::Error;
use uuid::Uuid;

use crate::db::{DbAttachmentMeta, EnsuDb, to_message};
use crate::llm::{
    CallbackSink, LlmChatMessage, LlmContext, LlmError, LlmGenerationEventCallback,
    LlmGenerationSummary, LlmSampling, LlmToolRequest,
};
use crate::retrieval::GroundedExcerpt;
use crate::todos::FinishedReply;

#[derive(Debug, Error, uniffi::Error)]
pub enum ConversationError {
    #[error("Conversation preparation was cancelled")]
    Cancelled,
    #[error("Conversation changed; retry the reply")]
    Stale,
    #[error(
        "This message is too long for the model, even without earlier messages. Shorten it or split it into smaller messages. Your full text is still available to edit or copy."
    )]
    CurrentInputTooLarge,
    #[error("{detail}")]
    Refused {
        reason: crate::db::RefusalReason,
        detail: String,
    },
    #[error("{detail}")]
    Other { detail: String },
}

pub(crate) fn error(cause: impl std::fmt::Display) -> ConversationError {
    ConversationError::Other {
        detail: cause.to_string(),
    }
}

impl From<core::PrepareError> for ConversationError {
    fn from(cause: core::PrepareError) -> Self {
        match cause {
            core::PrepareError::Cancelled => Self::Cancelled,
            core::PrepareError::Stale => Self::Stale,
            core::PrepareError::CurrentInputTooLarge => Self::CurrentInputTooLarge,
            cause => error(cause),
        }
    }
}

#[derive(Clone, uniffi::Record)]
pub struct ConversationRequest {
    pub session_uuid: String,
    pub path: Vec<String>,
    pub system: String,
    pub current: String,
    pub expected_user_text: String,
    pub history_query: Option<String>,
    pub max_tokens: Option<u32>,
    pub searched: Vec<GroundedExcerpt>,
    pub followup: Option<Arc<crate::followup::ConversationFollowup>>,
    pub reloaded: Vec<GroundedExcerpt>,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct ConversationResult {
    pub messages: Vec<LlmChatMessage>,
    pub max_tokens: u32,
    pub tools: Option<Arc<LlmToolRequest>>,
}

#[uniffi::export(foreign)]
pub trait ConversationProgressCallback: Send + Sync {
    fn on_progress(&self);
    fn prefer_large_summary_chunks(&self) -> bool;
}

enum Work {
    Pending(Box<ConversationRequest>),
    Ready(Box<PreparedWork>),
}

struct PreparedWork {
    snapshot: db::chat::ConversationSnapshot,
    tools: Option<Arc<LlmToolRequest>>,
}

#[derive(uniffi::Object)]
pub struct ConversationPreparation {
    db: Arc<db::ChatDb<db::SqliteBackend>>,
    context: llm::ContextRef,
    grounding: Arc<core::GroundingCache>,
    work: Mutex<Work>,
    turn: OnceLock<Arc<core::Turn>>,
    cancelled: AtomicBool,
    summary_job: AtomicI64,
}

#[uniffi::export]
impl EnsuDb {
    pub fn prepare_conversation(
        &self,
        context: Arc<LlmContext>,
        input: ConversationRequest,
    ) -> Result<Arc<ConversationPreparation>, ConversationError> {
        if input.path.is_empty() || input.path.len() > core::MAX_HISTORY_MESSAGES {
            return Err(error("Invalid preparation history"));
        }
        Ok(Arc::new(ConversationPreparation {
            db: self.inner.clone(),
            context: context.handle.clone(),
            grounding: context.grounding.clone(),
            work: Mutex::new(Work::Pending(Box::new(input))),
            turn: OnceLock::new(),
            cancelled: AtomicBool::new(false),
            summary_job: AtomicI64::new(0),
        }))
    }
}

impl ConversationPreparation {
    fn check_cancelled(&self) -> Result<(), ConversationError> {
        if self.cancelled.load(Ordering::Acquire) {
            return Err(ConversationError::Cancelled);
        }
        Ok(())
    }

    fn check(&self, work: &Work) -> Result<(), ConversationError> {
        self.check_cancelled()?;
        if let Work::Ready(work) = work
            && (self.turn.get().is_none_or(|turn| turn.is_saved())
                || !self
                    .db
                    .conversation_snapshot_matches(&work.snapshot)
                    .map_err(error)?)
        {
            return Err(ConversationError::Stale);
        }
        Ok(())
    }

    fn start(
        &self,
        mut input: ConversationRequest,
        callback: &dyn ConversationProgressCallback,
    ) -> Result<(db::chat::ConversationSnapshot, Arc<core::Turn>), ConversationError> {
        self.check_cancelled()?;
        let session = Uuid::parse_str(&input.session_uuid).map_err(error)?;
        let path = input
            .path
            .iter()
            .map(|id| Uuid::parse_str(id))
            .collect::<Result<Vec<_>, _>>()
            .map_err(error)?;
        let mut snapshot = self
            .db
            .conversation_snapshot(session, &path)
            .map_err(error)?;
        self.check_cancelled()?;
        let mut referenced = Vec::new();
        if let Some(turn) = &input.followup {
            let (query, references) = turn.prepare(&self.db, &snapshot, &input.searched)?;
            input.history_query = Some(query);
            for reference in references {
                self.check_cancelled()?;
                let Some(hit) = input.reloaded.iter().find(|hit| {
                    retrieval::PassageLocator::from(hit.locator.clone()) == reference.locator
                }) else {
                    continue;
                };
                let Some(passages) = reference.verified_spans(&hit.text) else {
                    continue;
                };
                referenced.push(retrieval::ReferencedPassage {
                    passages,
                    source: hit.source.clone().into(),
                    reference,
                });
            }
        }
        let candidates = core::GroundingCandidates::new(
            referenced,
            input.searched.into_iter().map(Into::into).collect(),
            core::MAX_GROUNDING_BYTES,
        )?;
        let request = core::TurnRequest {
            session,
            expected_user_text: input.expected_user_text,
            system: input.system,
            current: input.current,
            history_query: input.history_query,
            context: self.context.context_size() as usize,
            output: input.max_tokens.map(|value| value as usize),
            candidates,
        };
        let turn = prepare_work(
            &self.db,
            &mut snapshot,
            request,
            &self.grounding,
            &core::LocalTimeZone,
            |snapshot| {
                let host = MobileHost {
                    owner: self,
                    callback,
                };
                core::ContextEffects::new(&self.context, &self.db, snapshot, host)
            },
        )?;
        Ok((snapshot, turn))
    }
}

#[uniffi::export]
impl ConversationPreparation {
    pub fn cancel(&self) {
        self.cancelled.store(true, Ordering::Release);
        let job = self.summary_job.load(Ordering::Acquire);
        if job > 0 {
            llm::cancel(job);
        }
        self.stop();
    }

    pub fn stop(&self) {
        if let Some(turn) = self.turn.get() {
            turn.stop();
        }
    }

    pub fn run(
        &self,
        callback: Arc<dyn ConversationProgressCallback>,
    ) -> Result<ConversationResult, ConversationError> {
        let mut work = self.work.lock().map_err(error)?;
        self.check(&work)?;
        if let Work::Pending(input) = &*work {
            let (snapshot, turn) = self.start(input.as_ref().clone(), callback.as_ref())?;
            let tools = turn.tools().map(|_| Arc::new(LlmToolRequest(turn.clone())));
            self.turn.set(turn).map_err(|_| ConversationError::Stale)?;
            *work = Work::Ready(Box::new(PreparedWork { snapshot, tools }));
        }
        let Work::Ready(work) = &*work else {
            return Err(ConversationError::Stale);
        };
        let turn = self.prepared_turn()?;
        Ok(ConversationResult {
            messages: turn.messages().into_iter().map(Into::into).collect(),
            max_tokens: turn.max_tokens() as u32,
            tools: work.tools.clone(),
        })
    }

    pub fn validate(&self) -> Result<(), ConversationError> {
        let work = self.work.lock().map_err(error)?;
        self.check(&work)?;
        let Work::Ready(_) = &*work else {
            return Err(error("Conversation preparation is not complete"));
        };
        Ok(())
    }

    pub fn generate(
        &self,
        sampling: LlmSampling,
        callback: Arc<dyn LlmGenerationEventCallback>,
    ) -> Result<LlmGenerationSummary, LlmError> {
        self.validate().map_err(generation_error)?;
        let turn = self.prepared_turn().map_err(generation_error)?;
        let mut sink = CallbackSink { callback };
        let mut runner = core::ContextRunner::begin(&self.context, &mut sink);
        generate_work(
            turn,
            &mut runner,
            sampling.into(),
            &mut sink,
            &core::LocalTimeZone,
        )
        .map(Into::into)
    }

    pub fn finish(&self, stopped: bool) -> Result<Option<FinishedReply>, ConversationError> {
        let work = self.work.lock().map_err(error)?;
        self.check(&work)?;
        let Work::Ready(work) = &*work else {
            return Err(error("Conversation preparation is not complete"));
        };
        finish_work(
            self.prepared_turn()?,
            &self.db,
            &work.snapshot,
            stopped,
            &core::LocalTimeZone,
        )
        .map(|finished| finished.map(finished_reply))
    }

    pub fn finish_text(
        &self,
        text: String,
        attachments: Vec<DbAttachmentMeta>,
    ) -> Result<FinishedReply, ConversationError> {
        let work = self.work.lock().map_err(error)?;
        self.check(&work)?;
        let Work::Ready(work) = &*work else {
            return Err(error("Conversation preparation is not complete"));
        };
        self.prepared_turn()?
            .finish_text(
                &self.db,
                &work.snapshot,
                &text,
                attachments.into_iter().map(Into::into).collect(),
                &core::LocalTimeZone,
            )
            .map(finished_reply)
            .map_err(finish_error)
    }
}

impl ConversationPreparation {
    fn prepared_turn(&self) -> Result<&core::Turn, ConversationError> {
        self.turn
            .get()
            .map(Arc::as_ref)
            .ok_or_else(|| error("Conversation preparation is not complete"))
    }
}

fn prepare_work<'a, E: core::Effects>(
    db: &'a db::ChatDb<db::SqliteBackend>,
    snapshot: &'a mut db::chat::ConversationSnapshot,
    request: core::TurnRequest,
    grounding: &Arc<core::GroundingCache>,
    zone: &impl core::TimeZone,
    effects: impl FnOnce(&'a mut db::chat::ConversationSnapshot) -> E,
) -> Result<Arc<core::Turn>, ConversationError> {
    let draft = core::Turn::begin(db, snapshot, request, zone).map_err(error)?;
    Ok(Arc::new(draft.prepare(
        Some(grounding.clone()),
        &mut effects(snapshot),
    )?))
}

fn generate_work(
    turn: &core::Turn,
    runner: &mut dyn core::PassRunner,
    sampling: llm::Sampling,
    sink: &mut dyn llm::EventSink,
    zone: &impl core::TimeZone,
) -> Result<llm::GenerationSummary, LlmError> {
    turn.generate(runner, sampling, sink, zone)
        .map_err(LlmError::from)
}

fn finish_work(
    turn: &core::Turn,
    db: &db::ChatDb<db::SqliteBackend>,
    snapshot: &db::chat::ConversationSnapshot,
    stopped: bool,
    zone: &impl core::TimeZone,
) -> Result<Option<core::FinishedTurn>, ConversationError> {
    turn.finish(db, snapshot, stopped, zone)
        .map_err(finish_error)
}

fn generation_error(cause: ConversationError) -> LlmError {
    match cause {
        ConversationError::Cancelled => LlmError::Cancelled,
        cause => LlmError::Other {
            detail: cause.to_string(),
        },
    }
}

fn finish_error(cause: db::Error) -> ConversationError {
    match cause {
        db::Error::Refused(refusal) => ConversationError::Refused {
            reason: refusal.into(),
            detail: refusal.to_string(),
        },
        db::Error::ConversationChanged => ConversationError::Stale,
        cause => error(cause),
    }
}

fn finished_reply(finished: core::FinishedTurn) -> FinishedReply {
    for warning in &finished.warnings {
        ente_uniffi_log::warn!(target: "Conversation", "{warning}");
    }
    FinishedReply {
        message: to_message(finished.reply.message),
        tool_turn: finished.reply.tool_turn.map(Into::into),
    }
}

struct MobileHost<'a> {
    owner: &'a ConversationPreparation,
    callback: &'a dyn ConversationProgressCallback,
}

impl core::TurnHost for MobileHost<'_> {
    fn cancelled(&self) -> bool {
        self.owner.cancelled.load(Ordering::Acquire)
    }

    fn progress(&self, _: core::SummaryProgress) {
        self.callback.on_progress();
    }

    fn prefer_large_summary_chunks(&self) -> bool {
        self.callback.prefer_large_summary_chunks()
    }

    fn summary_job(&self, job_id: llm::JobId) {
        self.owner.summary_job.store(job_id, Ordering::Release);
    }

    fn check_current_before_summary_error(&self) -> bool {
        true
    }
}

#[cfg(test)]
mod tests {
    use ente_ensu::testing::{Golden, ScriptedEffects, ScriptedRunner, scripts, zone};

    use super::*;

    #[test]
    fn mobile_turn_contract_matches_shared_scripts() {
        for mut script in scripts() {
            let (db, mut snapshot) = script.set_up().unwrap();
            let zone = zone().unwrap();
            let request = script.request(&snapshot);
            let turn = prepare_work(&db, &mut snapshot, request, &Arc::default(), &zone, |_| {
                ScriptedEffects
            })
            .unwrap();
            let mut runner = ScriptedRunner::new(std::mem::take(&mut script.passes));
            runner.stop = script.stop.map(|point| (turn.as_ref(), point));
            let result = generate_work(
                &turn,
                &mut runner,
                llm::Sampling::default(),
                &mut |_| {},
                &zone,
            );
            if script.stop.is_some() {
                assert!(
                    matches!(result, Err(LlmError::Cancelled)),
                    "{}",
                    script.name
                );
            } else {
                result.unwrap();
            }
            assert!(runner.is_done(), "{}", script.name);
            let finished = finish_work(&turn, &db, &snapshot, false, &zone).unwrap();
            assert_eq!(
                Golden::read(&db, finished.as_ref()).unwrap(),
                script.golden,
                "{}",
                script.name
            );
        }
    }
}
