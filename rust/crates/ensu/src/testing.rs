use std::collections::VecDeque;
use std::sync::{
    Arc,
    atomic::{AtomicI64, Ordering},
};

use chrono::{FixedOffset, NaiveDateTime, TimeZone};
use uuid::Uuid;

use crate::conversation::{
    ConversationState, Effects, FinishedTurn, GroundingCandidates, PassRunner, PrepareError, Turn,
    TurnRequest,
};
use crate::db::chat::ConversationSnapshot;
use crate::db::{self, ChatDb, Clock, Message, RandomUuidGen, SqliteBackend};
use crate::llm::{
    self, ChatMessage, ChatRequest, EventSink, FinishReason, GenerationEvent, GenerationSummary,
    ToolCall, ToolOutcome, ToolRequest, ToolValue,
};
use crate::todo::{LIST_TOOL, SAVE_TOOL, timing};
use crate::tools::turn::{self as tool_turn, Confirm, ToolTurnState, Undo};

const NOW: &str = "2026-11-12 14:30";
pub const SURE: Option<f32> = Some(1.0);
pub const UNSURE: Option<f32> = Some(0.6);

pub struct TestClock(AtomicI64);

impl Clock for TestClock {
    fn now_us(&self) -> i64 {
        self.0.fetch_add(1_000, Ordering::Relaxed)
    }
}

impl TestClock {
    pub fn set(&self, at: i64) {
        self.0.store(at * 1000, Ordering::Relaxed);
    }
}

pub fn zone() -> db::Result<FixedOffset> {
    FixedOffset::east_opt(5 * 3600 + 30 * 60)
        .ok_or_else(|| db::Error::UnsupportedOperation("Invalid fixture time zone".into()))
}

pub fn local_ms(text: &str) -> db::Result<i64> {
    let local = NaiveDateTime::parse_from_str(text, "%Y-%m-%d %H:%M")
        .map_err(|error| db::Error::UnsupportedOperation(error.to_string()))?;
    timing::local_millis(local, &zone()?)
        .ok_or_else(|| db::Error::UnsupportedOperation("Invalid fixture date".into()))
}

pub fn db() -> db::Result<ChatDb<SqliteBackend>> {
    db_with_clock().map(|(db, _)| db)
}

pub fn db_with_clock() -> db::Result<(ChatDb<SqliteBackend>, Arc<TestClock>)> {
    let clock = Arc::new(TestClock(AtomicI64::new(local_ms(NOW)? * 1000)));
    let db = ChatDb::new(
        SqliteBackend::open_in_memory()?,
        vec![7; 32],
        clock.clone(),
        Arc::new(RandomUuidGen),
    )?;
    Ok((db, clock))
}

pub fn call(name: &str, args: &[(&str, ToolValue)]) -> ToolCall {
    ToolCall {
        name: name.into(),
        arguments: args
            .iter()
            .map(|(key, value)| ((*key).to_owned(), value.clone()))
            .collect(),
    }
}

pub fn text(value: &str) -> ToolValue {
    ToolValue::Text(value.into())
}

pub struct ToolTurn {
    pub reply: Message,
    pub state: ToolTurnState,
}

pub fn finish(
    db: &ChatDb<SqliteBackend>,
    snapshot: &ConversationSnapshot,
    calls: &[ToolCall],
    confidence: Option<f32>,
) -> db::Result<ToolTurn> {
    let outcome = ToolOutcome {
        calls: calls.to_vec(),
        call_probability: confidence,
        ..Default::default()
    };
    let finished = tool_turn::finish_reply(db, snapshot, "", vec![], Some(&outcome), &zone()?)?;
    let state = finished.tool_turn.ok_or_else(|| {
        db::Error::UnsupportedOperation("Fixture did not produce a To Do turn".into())
    })?;
    Ok(ToolTurn {
        reply: finished.message,
        state,
    })
}

pub struct Chat<'a> {
    db: &'a ChatDb<SqliteBackend>,
    pub session: Uuid,
    pub path: Vec<Uuid>,
}

impl<'a> Chat<'a> {
    pub fn new(db: &'a ChatDb<SqliteBackend>) -> db::Result<Self> {
        let session = db.create_session("To Do")?;
        Ok(Self {
            db,
            session: session.uuid,
            path: Vec::new(),
        })
    }

    pub fn user(&mut self, text: &str) -> db::Result<()> {
        self.insert("self", text)
    }

    fn insert(&mut self, sender: &str, text: &str) -> db::Result<()> {
        let message = self.db.insert_message(
            self.session,
            sender,
            text,
            self.path.last().copied(),
            vec![],
        )?;
        self.path.push(message.uuid);
        Ok(())
    }

    pub fn send(&mut self, user: &str, calls: &[ToolCall]) -> db::Result<ToolTurn> {
        self.send_as(user, calls, SURE)
    }

    pub fn send_as(
        &mut self,
        user: &str,
        calls: &[ToolCall],
        confidence: Option<f32>,
    ) -> db::Result<ToolTurn> {
        self.user(user)?;
        let turn = self.answer(calls, confidence)?;
        self.path.push(turn.reply.uuid);
        Ok(turn)
    }

    pub fn answer(&self, calls: &[ToolCall], confidence: Option<f32>) -> db::Result<ToolTurn> {
        let snapshot = self.snapshot()?;
        finish(self.db, &snapshot, calls, confidence)
    }

    pub fn snapshot(&self) -> db::Result<ConversationSnapshot> {
        self.db.conversation_snapshot(self.session, &self.path)
    }

    pub fn back(&mut self) {
        self.path.pop();
    }
}

pub fn state(db: &ChatDb<SqliteBackend>, reply: &Message) -> db::Result<Option<ToolTurnState>> {
    Ok(tool_turn::states(db, reply.session_uuid)?.remove(&reply.uuid))
}

#[derive(Default)]
pub struct Pass {
    pub text: &'static str,
    pub calls: Vec<ToolCall>,
    pub probability: Option<f32>,
    pub generated: i32,
    pub abstained: bool,
    pub error: Option<llm::Error>,
    pub cancel_after: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum StopPoint {
    BeforePass(usize),
    AfterPass(usize),
    Measure,
}

pub struct ScriptedRunner<'a> {
    passes: VecDeque<Pass>,
    pub seen: Vec<ChatRequest>,
    pub measured: usize,
    pub cancel_on_measure: bool,
    cancel: bool,
    pub stop: Option<(&'a Turn, StopPoint)>,
}

impl ScriptedRunner<'_> {
    pub fn new(passes: impl IntoIterator<Item = Pass>) -> Self {
        Self {
            passes: passes.into_iter().collect(),
            seen: Vec::new(),
            measured: 16,
            cancel_on_measure: false,
            cancel: false,
            stop: None,
        }
    }

    pub fn is_done(&self) -> bool {
        self.passes.is_empty()
    }

    fn stop_at(&self, point: StopPoint) -> bool {
        if let Some((turn, stop)) = self.stop
            && stop == point
        {
            turn.stop();
            return true;
        }
        false
    }
}

impl PassRunner for ScriptedRunner<'_> {
    fn job_id(&self) -> llm::JobId {
        0
    }

    fn context_size(&self) -> usize {
        4096
    }

    fn measure(&mut self, _: &ChatRequest) -> Result<usize, llm::Error> {
        self.cancel |= self.cancel_on_measure;
        self.stop_at(StopPoint::Measure);
        Ok(self.measured)
    }

    fn pass(
        &mut self,
        request: ChatRequest,
        sink: &mut dyn EventSink,
    ) -> Result<GenerationSummary, llm::Error> {
        let tools = request.tools.is_some();
        self.seen.push(request);
        let number = self.seen.len();
        if self.stop_at(StopPoint::BeforePass(number)) {
            return Err(llm::Error::Cancelled);
        }
        let pass = self
            .passes
            .pop_front()
            .ok_or_else(|| llm::Error::InvalidInput("Script has no pass remaining".into()))?;
        if !pass.text.is_empty() {
            sink.add(GenerationEvent::Text {
                job_id: 1,
                text: pass.text.into(),
                token_id: None,
            });
        }
        self.cancel = pass.cancel_after;
        self.stop_at(StopPoint::AfterPass(number));
        if let Some(error) = pass.error {
            return Err(error);
        }
        Ok(GenerationSummary {
            job_id: 1,
            prompt_tokens: Some(16),
            generated_tokens: Some(pass.generated),
            total_time_ms: None,
            finish_reason: llm::FinishReason::Eog,
            tools: tools.then_some(ToolOutcome {
                calls: pass.calls,
                call_probability: pass.probability,
                abstained: pass.abstained,
                ..Default::default()
            }),
        })
    }

    fn cancelled(&self) -> bool {
        self.cancel
    }
}

pub struct ScriptedEffects;

impl Effects for ScriptedEffects {
    fn check_current(&mut self) -> Result<(), PrepareError> {
        Ok(())
    }

    fn measure(
        &mut self,
        messages: &[ChatMessage],
        _: Option<&ToolRequest>,
    ) -> Result<usize, PrepareError> {
        Ok(messages
            .iter()
            .map(|message| message.content.len().div_ceil(4) + 8)
            .sum())
    }

    fn summarize(
        &mut self,
        _: Vec<ChatMessage>,
        _: usize,
    ) -> Result<(String, FinishReason), PrepareError> {
        Err(PrepareError::Backend(
            "Scripted history should fit without summarization".into(),
        ))
    }

    fn checkpoint(&mut self, _: &ConversationState) -> Result<(), PrepareError> {
        Err(PrepareError::Backend(
            "Scripted history should fit without a checkpoint".into(),
        ))
    }
}

pub enum Exchange {
    Text {
        user: &'static str,
        reply: &'static str,
    },
    Tool {
        user: &'static str,
        calls: Vec<ToolCall>,
    },
}

pub struct Script {
    pub name: &'static str,
    pub todos: &'static [&'static str],
    pub history: Vec<Exchange>,
    pub user: &'static str,
    pub passes: Vec<Pass>,
    pub stop: Option<StopPoint>,
    pub golden: Golden,
}

impl Script {
    pub fn set_up(&self) -> db::Result<(ChatDb<SqliteBackend>, ConversationSnapshot)> {
        let db = db()?;
        for title in self.todos {
            db.create_todo(title, None)?;
        }
        let mut chat = Chat::new(&db)?;
        for exchange in &self.history {
            match exchange {
                Exchange::Text { user, reply } => {
                    chat.user(user)?;
                    chat.insert("other", reply)?;
                }
                Exchange::Tool { user, calls } => {
                    chat.send(user, calls)?;
                }
            }
        }
        chat.user(self.user)?;
        let snapshot = chat.snapshot()?;
        Ok((db, snapshot))
    }

    pub fn request(&self, snapshot: &ConversationSnapshot) -> TurnRequest {
        TurnRequest {
            session: snapshot.session_uuid(),
            system: "Be brief.".into(),
            current: self.user.into(),
            expected_user_text: self.user.into(),
            history_query: None,
            context: 4096,
            output: Some(128),
            candidates: GroundingCandidates {
                referenced: Vec::new(),
                searched: Vec::new(),
                max_utf8_bytes: 0,
            },
        }
    }
}

#[derive(Debug, PartialEq, Eq)]
pub struct Golden {
    pub reply_text: Option<String>,
    pub tool_turn: Option<ToolTurnState>,
    pub todos_after: Vec<(String, Option<String>, bool)>,
}

impl Golden {
    pub fn read(db: &ChatDb<SqliteBackend>, finished: Option<&FinishedTurn>) -> db::Result<Self> {
        let zone = zone()?;
        let mut todos_after = Vec::new();
        for todo in db.list_todos()? {
            let due = todo
                .due_at_ms
                .and_then(|due| zone.timestamp_millis_opt(due).single())
                .map(|due| due.format("%Y-%m-%d %H:%M").to_string());
            let completed = !todo.is_open();
            todos_after.push((todo.title, due, completed));
        }
        todos_after.sort();
        Ok(Self {
            reply_text: finished.map(|turn| turn.reply.message.text.clone()),
            tool_turn: finished.and_then(|turn| turn.reply.tool_turn),
            todos_after,
        })
    }
}

pub fn scripts() -> Vec<Script> {
    let list = || Pass {
        calls: vec![call(LIST_TOOL, &[])],
        probability: SURE,
        generated: 10,
        ..Default::default()
    };
    let no_due = |title: &str| (title.to_owned(), None, false);
    vec![
        Script {
            name: "plain reply",
            todos: &[],
            history: vec![Exchange::Text {
                user: "Hi",
                reply: "Hello",
            }],
            user: "How are you?",
            passes: vec![Pass {
                text: "  I'm well. ",
                ..Default::default()
            }],
            stop: None,
            golden: Golden {
                reply_text: Some("I'm well.".into()),
                tool_turn: None,
                todos_after: vec![],
            },
        },
        Script {
            name: "save with a due date",
            todos: &[],
            history: vec![],
            user: "Add buy milk tomorrow at 9am.",
            passes: vec![Pass {
                calls: vec![call(
                    SAVE_TOOL,
                    &[
                        ("title", text("Buy milk")),
                        ("when", text("tomorrow at 9am")),
                    ],
                )],
                probability: SURE,
                ..Default::default()
            }],
            stop: None,
            golden: Golden {
                reply_text: Some("Saved “Buy milk”, due Fri 13 Nov 2026, 09:00.".into()),
                tool_turn: Some(ToolTurnState {
                    undo: Undo::Available,
                    confirm: Confirm::None,
                    can_retry: false,
                }),
                todos_after: vec![("Buy milk".into(), Some("2026-11-13 09:00".into()), false)],
            },
        },
        Script {
            name: "list with follow-up text",
            todos: &["Call Ana"],
            history: vec![],
            user: "Show my tasks and add buy milk.",
            passes: vec![
                list(),
                Pass {
                    text: "Anything else?",
                    ..Default::default()
                },
            ],
            stop: None,
            golden: Golden {
                reply_text: Some("1. Call Ana — no due date\n\nAnything else?".into()),
                tool_turn: Some(ToolTurnState {
                    undo: Undo::None,
                    confirm: Confirm::None,
                    can_retry: true,
                }),
                todos_after: vec![no_due("Call Ana")],
            },
        },
        Script {
            name: "stopped between passes",
            todos: &["Call Ana"],
            history: vec![],
            user: "Show my tasks and add buy milk.",
            passes: vec![list()],
            stop: Some(StopPoint::Measure),
            golden: Golden {
                reply_text: None,
                tool_turn: None,
                todos_after: vec![no_due("Call Ana")],
            },
        },
        Script {
            name: "retry after an applied change",
            todos: &[],
            history: vec![Exchange::Tool {
                user: "Add buy milk.",
                calls: vec![call(SAVE_TOOL, &[("title", text("Buy milk"))])],
            }],
            user: "Try again",
            passes: vec![],
            stop: None,
            golden: Golden {
                reply_text: Some("That action already succeeded.".into()),
                tool_turn: Some(ToolTurnState {
                    undo: Undo::None,
                    confirm: Confirm::None,
                    can_retry: true,
                }),
                todos_after: vec![no_due("Buy milk")],
            },
        },
    ]
}
