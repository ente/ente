use super::*;
use crate::db::{self, Backend, ChatDb, chat::ConversationSnapshot};
use crate::retrieval::{
    GroundedSource, IncludedPassage, RetrievalError, finalize_grounded_assistant_text,
};
use std::collections::HashMap;
use std::sync::Mutex;

#[derive(Debug, Clone, PartialEq, Eq)]
pub(super) struct BlockAnchor {
    message_uuid: Uuid,
    prefix_fingerprint: String,
    content_fingerprint: [u8; 32],
}

#[derive(Default)]
struct Anchors {
    writes: u64,
    sessions: HashMap<Uuid, (u64, BlockAnchor)>,
}

#[derive(Default)]
pub struct GroundingCache {
    anchors: Mutex<Anchors>,
}

impl GroundingCache {
    pub(super) fn anchor(&self, session: Uuid) -> Option<BlockAnchor> {
        let anchors = self.anchors.lock().ok()?;
        anchors
            .sessions
            .get(&session)
            .map(|(_, anchor)| anchor.clone())
    }

    pub(super) fn set_anchor(&self, session: Uuid, anchor: Option<BlockAnchor>) {
        const MAX_ANCHORS: usize = 8;
        let Ok(mut anchors) = self.anchors.lock() else {
            return;
        };
        let Some(anchor) = anchor else {
            anchors.sessions.remove(&session);
            return;
        };
        anchors.writes = anchors.writes.wrapping_add(1);
        let sequence = anchors.writes;
        anchors.sessions.insert(session, (sequence, anchor));
        if anchors.sessions.len() > MAX_ANCHORS
            && let Some(oldest) = anchors
                .sessions
                .iter()
                .min_by_key(|(_, (sequence, _))| *sequence)
                .map(|(session, _)| *session)
        {
            anchors.sessions.remove(&oldest);
        }
    }

    pub(crate) fn prepare_turn(
        &self,
        input: TurnInput,
        effects: &mut impl Effects,
    ) -> Result<PreparedTurn, PrepareError> {
        let anchor = self.anchor(input.session);
        super::turn::prepare_turn_with_anchor(input, anchor, effects)
    }
}

#[derive(Debug)]
pub enum FinishWarning {
    SourcesDropped(RetrievalError),
    EvidenceNotRetained,
    EvidenceFailed(db::Error),
}

impl std::fmt::Display for FinishWarning {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::SourcesDropped(cause) => write!(f, "Reply saved without sources: {cause}"),
            Self::EvidenceNotRetained => {
                f.write_str("Reply saved, but its source references could not be retained")
            }
            Self::EvidenceFailed(cause) => write!(
                f,
                "Reply saved but source reference persistence failed: {cause}"
            ),
        }
    }
}

#[derive(Debug)]
pub struct FinishedTurn {
    pub reply: crate::tools::turn::FinishedReply,
    pub warnings: Vec<FinishWarning>,
}

pub(super) enum ReplyMode<'a> {
    Plain,
    AppliedRetry,
    ToolAware(Option<&'a crate::llm::ToolOutcome>),
}

pub(super) struct Answer<'a> {
    pub text: &'a str,
    pub sources: &'a [GroundedSource],
    pub passages: Vec<IncludedPassage>,
    pub mode: ReplyMode<'a>,
}

pub(super) fn save_prepared_reply<B: Backend>(
    cache: Option<&GroundingCache>,
    db: &ChatDb<B>,
    snapshot: &ConversationSnapshot,
    prepared: &mut PreparationResult,
    reply: Answer<'_>,
    can_finish: &dyn Fn(&crate::llm::ToolOutcome, i64) -> bool,
    zone: &impl chrono::TimeZone,
) -> db::Result<FinishedTurn> {
    if prepared.is_saved() {
        return Err(db::Error::UnsupportedOperation(
            "Answer already saved".into(),
        ));
    }
    let finished = save_reply(db, snapshot, reply, can_finish, zone)?;
    prepared.saved = true;
    if finished.reply.tool_turn.is_none()
        && let Some(cache) = cache
    {
        cache.set_anchor(snapshot.session_uuid(), prepared.grounding_anchor.take());
    }
    Ok(finished)
}

fn save_reply<B: Backend>(
    db: &ChatDb<B>,
    snapshot: &ConversationSnapshot,
    reply: Answer<'_>,
    can_finish: &dyn Fn(&crate::llm::ToolOutcome, i64) -> bool,
    zone: &impl chrono::TimeZone,
) -> db::Result<FinishedTurn> {
    let mut warnings = Vec::new();
    let text = if matches!(reply.mode, ReplyMode::ToolAware(Some(outcome)) if
        outcome
            .calls
            .iter()
            .any(|call| call.name != crate::todo::LIST_TOOL)
    ) {
        String::new()
    } else {
        match finalize_grounded_assistant_text(reply.text, reply.sources) {
            Ok(text) => text,
            Err(cause) => {
                let plain = finalize_grounded_assistant_text(reply.text, &[])
                    .map_err(|error| db::Error::UnsupportedOperation(error.to_string()))?;
                warnings.push(FinishWarning::SourcesDropped(cause));
                plain
            }
        }
    };
    let finished = match reply.mode {
        ReplyMode::Plain => crate::tools::turn::finish_plain_reply(db, snapshot, &text, Vec::new()),
        ReplyMode::AppliedRetry => crate::tools::turn::finish_applied_retry(db, snapshot, zone),
        ReplyMode::ToolAware(outcome) => crate::tools::turn::finish_reply_inner(
            db,
            snapshot,
            &text,
            Vec::new(),
            outcome,
            can_finish,
            zone,
        ),
    }?;
    if finished.tool_turn.is_none() && !reply.passages.is_empty() {
        match db.save_answer_evidence(snapshot, finished.message.uuid, reply.passages) {
            Ok(true) => {}
            Ok(false) => warnings.push(FinishWarning::EvidenceNotRetained),
            Err(error) => warnings.push(FinishWarning::EvidenceFailed(error)),
        }
    }
    Ok(FinishedTurn {
        reply: finished,
        warnings,
    })
}

pub(super) struct BlockPart<'a> {
    pub(super) text: &'a str,
    pub(super) fingerprint_input: &'a [u8],
}

pub(super) struct VolatileBlock {
    text: String,
    previous: Option<BlockAnchor>,
    current: BlockAnchor,
}

impl VolatileBlock {
    pub(super) fn new(
        parts: &[BlockPart<'_>],
        previous: Option<BlockAnchor>,
        history: &[Message],
    ) -> Result<Self, PrepareError> {
        let current = history.last().ok_or(Error::InvalidHistory)?;
        let mut fingerprint_input = Vec::new();
        for part in parts {
            fingerprint_input
                .extend_from_slice(&(part.fingerprint_input.len() as u64).to_le_bytes());
            fingerprint_input.extend_from_slice(part.fingerprint_input);
        }
        let content_fingerprint = ente_ensu_crypto::sha256(&fingerprint_input);
        let previous = previous.filter(|anchor| {
            anchor.content_fingerprint == content_fingerprint
                && history
                    .iter()
                    .position(|message| {
                        message.uuid == anchor.message_uuid && message.sender == Sender::SelfUser
                    })
                    .is_some_and(|index| {
                        fingerprint(&history[..=index]) == anchor.prefix_fingerprint
                    })
        });
        Ok(Self {
            text: parts
                .iter()
                .map(|part| part.text)
                .collect::<Vec<_>>()
                .join("\n\n"),
            previous,
            current: BlockAnchor {
                message_uuid: current.uuid,
                prefix_fingerprint: fingerprint(history),
                content_fingerprint,
            },
        })
    }

    fn target<'a>(&'a self, tail: &[Message]) -> (usize, &'a BlockAnchor) {
        if let Some(anchor) = &self.previous
            && let Some(index) = tail
                .iter()
                .position(|message| message.uuid == anchor.message_uuid)
        {
            (index + 1, anchor)
        } else {
            (tail.len() + 1, &self.current)
        }
    }

    pub(super) fn apply(&self, tail: &[Message], messages: &mut [ChatMessage]) {
        let (index, _) = self.target(tail);
        messages[index].content = format!("{}\n\n{}", self.text, messages[index].content);
    }

    pub(super) fn anchor(&self, tail: &[Message]) -> BlockAnchor {
        self.target(tail).1.clone()
    }
}
