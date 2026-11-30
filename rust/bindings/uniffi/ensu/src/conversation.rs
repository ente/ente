use std::sync::{
    Arc, Mutex,
    atomic::{AtomicBool, AtomicI64, Ordering},
};

use ente_ensu::{conversation as core, db, llm, retrieval};
use thiserror::Error;
use uuid::Uuid;

use crate::db::{DbAttachmentMeta, EnsuDb, to_message};
use crate::llm::{LlmChatMessage, LlmContext, LlmToolRequest};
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
    turn: Arc<core::Turn>,
    tools: Option<Arc<LlmToolRequest>>,
}

#[derive(uniffi::Object)]
pub struct ConversationPreparation {
    db: Arc<db::ChatDb<db::SqliteBackend>>,
    context: llm::ContextRef,
    grounding: Arc<core::GroundingCache>,
    work: Mutex<Work>,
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
            && (work.turn.is_saved()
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
    ) -> Result<PreparedWork, ConversationError> {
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
        let draft = core::Turn::begin(
            &self.db,
            &snapshot,
            core::TurnRequest {
                session,
                expected_user_text: input.expected_user_text,
                system: input.system,
                current: input.current,
                history_query: input.history_query,
                context: self.context.context_size() as usize,
                output: input.max_tokens.map(|value| value as usize),
                candidates,
            },
            &core::LocalTimeZone,
        )
        .map_err(error)?;
        let host = MobileHost {
            owner: self,
            callback,
        };
        let mut effects = core::ContextEffects::new(&self.context, &self.db, &mut snapshot, host);
        let turn = Arc::new(draft.prepare(Some(self.grounding.clone()), &mut effects)?);
        let tools = turn.tools().map(|_| Arc::new(LlmToolRequest(turn.clone())));
        Ok(PreparedWork {
            snapshot,
            turn,
            tools,
        })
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
    }

    pub fn run(
        &self,
        callback: Arc<dyn ConversationProgressCallback>,
    ) -> Result<ConversationResult, ConversationError> {
        let mut work = self.work.lock().map_err(error)?;
        self.check(&work)?;
        if let Work::Pending(input) = &*work {
            let prepared = self.start(input.as_ref().clone(), callback.as_ref())?;
            *work = Work::Ready(Box::new(prepared));
        }
        let Work::Ready(work) = &*work else {
            return Err(ConversationError::Stale);
        };
        Ok(ConversationResult {
            messages: work.turn.messages().into_iter().map(Into::into).collect(),
            max_tokens: work.turn.max_tokens() as u32,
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

    pub fn finish(
        &self,
        text: String,
        attachments: Vec<DbAttachmentMeta>,
    ) -> Result<FinishedReply, ConversationError> {
        let mut work = self.work.lock().map_err(error)?;
        self.check(&work)?;
        let Work::Ready(work) = &mut *work else {
            return Err(error("Conversation preparation is not complete"));
        };
        let finished = work
            .turn
            .finish_text(
                &self.db,
                &work.snapshot,
                &text,
                attachments.into_iter().map(Into::into).collect(),
                &core::LocalTimeZone,
            )
            .map_err(|cause| match cause {
                db::Error::Refused(refusal) => ConversationError::Refused {
                    reason: refusal.into(),
                    detail: refusal.to_string(),
                },
                db::Error::ConversationChanged => ConversationError::Stale,
                cause => error(cause),
            })?;
        for warning in &finished.warnings {
            ente_uniffi_log::warn!(target: "Conversation", "{warning}");
        }
        Ok(FinishedReply {
            message: to_message(finished.reply.message),
            tool_turn: finished.reply.tool_turn.map(Into::into),
        })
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
