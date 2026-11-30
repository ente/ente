use std::ops::{Deref, DerefMut};
use std::sync::Arc;

use crate::db::chat::ConversationSnapshot;
use crate::db::{self, ChatDb, Message, SqliteBackend};
use crate::llm::ToolCall;
use crate::testing;
use crate::tools::turn::ToolTurnState;

pub(crate) use crate::testing::{SURE, UNSURE, call, text};

pub(crate) fn zone() -> chrono::FixedOffset {
    testing::zone().unwrap()
}

pub(crate) fn local_ms(text: &str) -> i64 {
    testing::local_ms(text).unwrap()
}

pub(crate) fn db() -> ChatDb<SqliteBackend> {
    testing::db().unwrap()
}

pub(crate) fn db_with_clock() -> (ChatDb<SqliteBackend>, Arc<testing::TestClock>) {
    testing::db_with_clock().unwrap()
}

pub(crate) fn finish(
    db: &ChatDb<SqliteBackend>,
    snapshot: &ConversationSnapshot,
    calls: &[ToolCall],
    confidence: Option<f32>,
) -> db::Result<testing::ToolTurn> {
    testing::finish(db, snapshot, calls, confidence)
}

pub(crate) struct Chat<'a>(testing::Chat<'a>);

impl<'a> Chat<'a> {
    pub(crate) fn new(db: &'a ChatDb<SqliteBackend>) -> Self {
        Self(testing::Chat::new(db).unwrap())
    }

    pub(crate) fn send(&mut self, user: &str, calls: &[ToolCall]) -> testing::ToolTurn {
        self.0.send(user, calls).unwrap()
    }

    pub(crate) fn user(&mut self, user: &str) {
        self.0.user(user).unwrap();
    }

    pub(crate) fn send_as(
        &mut self,
        user: &str,
        calls: &[ToolCall],
        confidence: Option<f32>,
    ) -> testing::ToolTurn {
        self.0.send_as(user, calls, confidence).unwrap()
    }

    pub(crate) fn snapshot(&self) -> ConversationSnapshot {
        self.0.snapshot().unwrap()
    }
}

impl<'a> Deref for Chat<'a> {
    type Target = testing::Chat<'a>;

    fn deref(&self) -> &Self::Target {
        &self.0
    }
}

impl DerefMut for Chat<'_> {
    fn deref_mut(&mut self) -> &mut Self::Target {
        &mut self.0
    }
}

pub(crate) fn state(db: &ChatDb<SqliteBackend>, reply: &Message) -> Option<ToolTurnState> {
    testing::state(db, reply).unwrap()
}
