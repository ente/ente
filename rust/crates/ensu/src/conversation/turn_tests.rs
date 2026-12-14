use std::collections::VecDeque;

use super::{tests::Fake, *};
use crate::db::chat::ConversationSnapshot;
use crate::db::{self, ChatDb, SqliteBackend};
use crate::llm::{
    self, EventSink, GenerationEvent, GenerationSummary, ToolCall, ToolOutcome, ToolValue,
};
use crate::todo::{COMPLETE_TOOL, LIST_TOOL, SAVE_TOOL};
use crate::tools::test_support::*;
use crate::tools::turn::{self as tool_turn, Confirm, Undo};

const MIXED: &str = "Show my tasks and add buy milk.";
const FOLLOW_UP_NOTICE: &str =
    "I couldn't work out the rest of that message. If you asked for something more, send it again.";

fn prepare(
    db: &ChatDb<SqliteBackend>,
    snapshot: &ConversationSnapshot,
    user: &str,
    no_tools: bool,
) -> Turn {
    let mut effects = Fake::default();
    effects.no_tools = no_tools;
    draft(db, snapshot, user, 128)
        .prepare(None, &mut effects)
        .unwrap()
}

fn draft<'a>(
    db: &'a ChatDb<SqliteBackend>,
    snapshot: &ConversationSnapshot,
    user: &str,
    output: usize,
) -> TurnDraft<'a, SqliteBackend> {
    Turn::begin(
        db,
        snapshot,
        TurnRequest {
            session: snapshot.session_uuid(),
            system: "Be brief.".into(),
            current: user.into(),
            expected_user_text: user.into(),
            history_query: None,
            context: 4096,
            output: Some(output),
            candidates: GroundingCandidates::new(vec![], vec![], 0).unwrap(),
        },
        &zone(),
    )
    .unwrap()
}

fn execute(
    turn: &Turn,
    runner: &mut ScriptedRunner<'_>,
) -> (Result<GenerationSummary, llm::Error>, Vec<GenerationEvent>) {
    let mut events = Vec::new();
    let result = turn.generate(
        runner,
        llm::Sampling::default(),
        &mut |event| events.push(event),
        &zone(),
    );
    assert!(runner.is_done());
    (result, events)
}

fn list() -> Pass {
    Pass {
        calls: vec![call(LIST_TOOL, &[])],
        probability: Some(0.97),
        generated: 10,
        ..Default::default()
    }
}

fn save(probability: Option<f32>) -> Pass {
    Pass {
        calls: vec![call(SAVE_TOOL, &[("title", text("Buy milk"))])],
        probability,
        generated: 7,
        ..Default::default()
    }
}

#[test]
fn a_prepared_turn_supplies_its_prompt_and_saves_its_streamed_text() {
    for no_tools in [false, true] {
        let db = db();
        let mut chat = Chat::new(&db);
        chat.user("Hi");
        let snapshot = chat.snapshot();
        let turn = prepare(&db, &snapshot, "Hi", no_tools);
        let mut runner = ScriptedRunner::new([Pass {
            text: "  Hello\0 there  \n",
            ..Default::default()
        }]);
        turn.generate(
            &mut runner,
            llm::Sampling {
                temperature: Some(0.2),
                seed: Some(42),
                ..Default::default()
            },
            &mut |_| {},
            &zone(),
        )
        .unwrap();
        assert!(runner.is_done());
        let request = &runner.seen[0];
        assert_eq!(request.messages, turn.messages());
        assert_eq!(request.max_tokens, Some(128));
        assert_eq!(request.tools.as_ref(), turn.tools());
        assert_eq!(request.temperature, Some(0.2));
        assert_eq!(request.seed, Some(42));
        let finished = turn
            .finish(&db, &snapshot, false, &zone())
            .unwrap()
            .unwrap();
        assert_eq!(finished.reply.message.text, "Hello there");
        assert!(finished.reply.tool_turn.is_none());
    }
}

#[test]
fn stop_keeps_only_streamed_text_until_the_turn_commits() {
    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    enum StopAt {
        DuringPrepare,
        BeforeGeneration,
        Text,
        Runner(StopPoint),
        Done,
        Finish,
        AfterCommit,
    }

    let partial = || Pass {
        text: "Partial reply",
        ..Default::default()
    };
    let add = "Add buy milk.";
    for (when, user, passes, expected) in [
        (StopAt::DuringPrepare, add, vec![], None),
        (StopAt::BeforeGeneration, add, vec![], None),
        (
            StopAt::Text,
            "Tell me a story",
            vec![partial()],
            Some("Partial reply"),
        ),
        (StopAt::Runner(StopPoint::BeforePass(1)), add, vec![], None),
        (
            StopAt::Runner(StopPoint::AfterPass(1)),
            MIXED,
            vec![list()],
            None,
        ),
        (
            StopAt::Runner(StopPoint::Measure),
            MIXED,
            vec![list()],
            None,
        ),
        (
            StopAt::Text,
            MIXED,
            vec![list(), partial()],
            Some("Partial reply"),
        ),
        (StopAt::Done, add, vec![save(SURE)], None),
        (
            StopAt::Done,
            MIXED,
            vec![list(), partial()],
            Some("Partial reply"),
        ),
        (StopAt::Finish, add, vec![save(SURE)], None),
        (StopAt::Done, "Try again", vec![], None),
        (
            StopAt::AfterCommit,
            add,
            vec![save(SURE)],
            Some("Saved “Buy milk”."),
        ),
    ] {
        let db = db();
        db.create_todo("Call Ana", None).unwrap();
        let mut chat = Chat::new(&db);
        if user == "Try again" {
            chat.send(add, &save(SURE).calls);
        }
        chat.user(user);
        let snapshot = chat.snapshot();
        let before = db.list_todos().unwrap();
        let states_before = tool_turn::states(&db, chat.session).unwrap();
        if when == StopAt::DuringPrepare {
            let mut effects = Fake::default();
            effects.cancel_during_measure = true;
            assert!(matches!(
                draft(&db, &snapshot, user, 128).prepare(None, &mut effects),
                Err(PrepareError::Cancelled)
            ));
            assert_eq!(db.get_messages(chat.session).unwrap().len(), 1);
            assert_eq!(db.list_todos().unwrap(), before);
            assert_eq!(tool_turn::states(&db, chat.session).unwrap(), states_before);
            continue;
        }
        let turn = prepare(&db, &snapshot, user, false);
        let mut runner = ScriptedRunner::new(passes);
        if let StopAt::Runner(point) = when {
            runner.stop = Some((&turn, point));
        }
        if when == StopAt::BeforeGeneration {
            turn.stop();
        }
        let result = turn.generate(
            &mut runner,
            llm::Sampling::default(),
            &mut |event| match (when, event) {
                (StopAt::Text, GenerationEvent::Text { .. })
                | (StopAt::Done, GenerationEvent::Done { .. }) => turn.stop(),
                _ => {}
            },
            &zone(),
        );
        assert!(runner.is_done());
        match when {
            StopAt::BeforeGeneration | StopAt::Text | StopAt::Runner(_) => {
                assert!(matches!(result, Err(llm::Error::Cancelled)), "{when:?}");
            }
            _ => {
                result.unwrap();
            }
        }
        if when == StopAt::BeforeGeneration {
            assert!(runner.seen.is_empty());
        }
        let finished = turn
            .finish(&db, &snapshot, when == StopAt::Finish, &zone())
            .unwrap();
        assert_eq!(
            finished
                .as_ref()
                .map(|finished| finished.reply.message.text.as_str()),
            expected,
            "{when:?}"
        );
        if when == StopAt::AfterCommit {
            turn.stop();
            let reply = finished.unwrap().reply;
            assert_eq!(state(&db, &reply.message).unwrap().undo, Undo::Available);
            assert_eq!(db.list_todos().unwrap().len(), before.len() + 1);
        } else {
            assert!(
                finished.is_none_or(|finished| finished.reply.tool_turn.is_none()),
                "{when:?}"
            );
            assert_eq!(db.list_todos().unwrap(), before, "{when:?}");
            assert_eq!(
                tool_turn::states(&db, chat.session).unwrap(),
                states_before,
                "{when:?}"
            );
        }
    }
}

#[test]
fn save_is_applied_or_offered_at_the_recorded_probability() {
    for probability in [SURE, UNSURE] {
        let db = db();
        let mut chat = Chat::new(&db);
        chat.user("Add buy milk.");
        let snapshot = chat.snapshot();
        let turn = prepare(&db, &snapshot, "Add buy milk.", false);
        execute(&turn, &mut ScriptedRunner::new([save(probability)]))
            .0
            .unwrap();
        let finished = turn
            .finish(&db, &snapshot, false, &zone())
            .unwrap()
            .unwrap();
        let state = finished.reply.tool_turn.unwrap();
        if probability == SURE {
            assert_eq!(finished.reply.message.text, "Saved “Buy milk”.");
            assert_eq!(state.undo, Undo::Available);
        } else {
            assert_eq!(state.confirm, Confirm::Offered);
            assert!(db.list_todos().unwrap().is_empty());
            tool_turn::confirm(&db, finished.reply.message.uuid).unwrap();
        }
        assert_eq!(db.list_todos().unwrap().len(), 1);
    }
}

#[test]
fn a_list_only_turn_runs_one_pass() {
    let db = db();
    db.create_todo("Call Ana", None).unwrap();
    let mut chat = Chat::new(&db);
    let user = "What's on my list?";
    chat.user(user);
    let snapshot = chat.snapshot();
    let turn = prepare(&db, &snapshot, user, false);
    execute(&turn, &mut ScriptedRunner::new([list()]))
        .0
        .unwrap();
    assert!(
        turn.finish(&db, &snapshot, false, &zone())
            .unwrap()
            .unwrap()
            .reply
            .message
            .text
            .contains("1. Call Ana")
    );
}

#[test]
fn list_then_save_merges_both_passes() {
    for probability in [Some(0.93), UNSURE] {
        let db = db();
        db.create_todo("Call Ana", None).unwrap();
        let mut chat = Chat::new(&db);
        chat.user(MIXED);
        let snapshot = chat.snapshot();
        let turn = prepare(&db, &snapshot, MIXED, false);
        let mut runner = ScriptedRunner::new([list(), save(probability)]);
        let (result, events) = execute(&turn, &mut runner);
        let result = result.unwrap();
        assert_eq!(result.prompt_tokens, Some(32));
        assert_eq!(result.generated_tokens, Some(17));
        let outcome = result.tools.unwrap();
        assert_eq!(outcome.call_probability, probability);
        assert_eq!(
            outcome
                .calls
                .iter()
                .map(|call| call.name.as_str())
                .collect::<Vec<_>>(),
            [LIST_TOOL, SAVE_TOOL]
        );
        assert!(matches!(events.as_slice(), [GenerationEvent::Done { .. }]));
        let [first, second] = runner.seen.as_slice() else {
            panic!("expected two passes")
        };
        assert_eq!(first.messages, second.messages[..first.messages.len()]);
        let a = first.tools.as_ref().unwrap();
        let b = second.tools.as_ref().unwrap();
        assert_eq!(a.tools, b.tools);
        assert_eq!(a.examples, b.examples);
        assert_eq!(b.allowed.as_deref(), Some(&[SAVE_TOOL.to_owned()][..]));
        assert_eq!(b.max_calls, 3);
        assert_eq!(second.max_tokens, Some(118));
        assert_eq!(
            second.messages[first.messages.len()].tool_calls,
            list().calls
        );
        let tool_message = second.messages.last().unwrap();
        assert_eq!(tool_message.role, "tool");
        assert!(tool_message.content.contains("1. Call Ana"));
        assert!(tool_message.content.contains("The listing is complete."));
        let finished = turn
            .finish(&db, &snapshot, false, &zone())
            .unwrap()
            .unwrap()
            .reply;
        let state = finished.tool_turn.unwrap();
        if probability == UNSURE {
            assert_eq!(state.confirm, Confirm::Offered);
            assert_eq!(db.list_todos().unwrap().len(), 1);
        } else {
            assert_eq!(state.undo, Undo::Available);
            assert!(finished.message.text.ends_with("Saved “Buy milk”."));
            assert!(!finished.message.text.contains("Client reply"));
            assert_eq!(db.list_todos().unwrap().len(), 2);
        }
    }
}

#[test]
fn list_then_reply_keeps_probability_and_stores_streamed_text() {
    let db = db();
    db.create_todo("Call Ana", None).unwrap();
    let mut chat = Chat::new(&db);
    chat.user(MIXED);
    let snapshot = chat.snapshot();
    let turn = prepare(&db, &snapshot, MIXED, false);
    let mut runner = ScriptedRunner::new([
        list(),
        Pass {
            text: "What\0 else?",
            probability: Some(0.01),
            ..Default::default()
        },
    ]);
    let (result, events) = execute(&turn, &mut runner);
    assert_eq!(result.unwrap().tools.unwrap().call_probability, Some(0.97));
    assert!(matches!(
        events.as_slice(),
        [GenerationEvent::Text { .. }, GenerationEvent::Done { .. }]
    ));
    let reply = turn
        .finish(&db, &snapshot, false, &zone())
        .unwrap()
        .unwrap()
        .reply;
    assert_eq!(reply.tool_turn.unwrap().confirm, Confirm::None);
    assert!(reply.message.text.contains("1. Call Ana"));
    assert!(reply.message.text.ends_with("\n\nWhat else?"));
}

#[test]
fn the_follow_up_is_skipped_when_the_budget_is_spent_or_would_overflow() {
    for (budget, measured) in [(10, 16), (128, 4090)] {
        let db = db();
        let mut chat = Chat::new(&db);
        chat.user(MIXED);
        let snapshot = chat.snapshot();
        let turn = draft(&db, &snapshot, MIXED, budget)
            .prepare(None, &mut Fake::default())
            .unwrap();
        let mut runner = ScriptedRunner::new([list()]);
        runner.measured = measured;
        assert_eq!(
            execute(&turn, &mut runner).0.unwrap().tools.unwrap().calls,
            list().calls
        );
    }
}

#[test]
fn interrupted_follow_up_keeps_no_outcome_and_emits_no_done() {
    let mut between_passes = list();
    between_passes.cancel_after = true;
    let mut during_measurement = ScriptedRunner::new([list()]);
    during_measurement.measured = 4090;
    during_measurement.cancel_on_measure = true;
    let failed_pass = |error| {
        ScriptedRunner::new([
            list(),
            Pass {
                error: Some(error),
                ..Default::default()
            },
        ])
    };
    for (mut runner, cancelled) in [
        (ScriptedRunner::new([between_passes]), true),
        (during_measurement, true),
        (failed_pass(llm::Error::Cancelled), true),
        (failed_pass(llm::Error::Panicked), false),
    ] {
        let db = db();
        let mut chat = Chat::new(&db);
        chat.user(MIXED);
        let snapshot = chat.snapshot();
        let turn = prepare(&db, &snapshot, MIXED, false);
        let (result, events) = execute(&turn, &mut runner);
        assert!(
            matches!(result, Err(llm::Error::Cancelled) if cancelled)
                || matches!(result, Err(llm::Error::Panicked) if !cancelled)
        );
        assert!(events.is_empty());
        assert!(!turn.has_outcome());
        assert!(
            turn.finish(&db, &snapshot, false, &zone())
                .unwrap()
                .is_none()
        );
        assert!(!turn.is_saved());
        assert!(
            tool_turn::states(&db, snapshot.session_uuid())
                .unwrap()
                .is_empty()
        );
        assert!(db.list_todos().unwrap().is_empty());
    }
}

#[test]
fn failed_generation_keeps_its_partial_text() {
    let db = db();
    let mut chat = Chat::new(&db);
    chat.user("Tell me a story");
    let snapshot = chat.snapshot();
    let turn = prepare(&db, &snapshot, "Tell me a story", false);
    let mut runner = ScriptedRunner::new([Pass {
        text: "  Once\0 upon a time ",
        error: Some(llm::Error::Panicked),
        ..Default::default()
    }]);
    let result = turn.generate(&mut runner, llm::Sampling::default(), &mut |_| {}, &zone());
    assert!(matches!(result, Err(llm::Error::Panicked)));
    let finished = turn
        .finish(&db, &snapshot, false, &zone())
        .unwrap()
        .unwrap();
    assert_eq!(finished.reply.message.text, "Once upon a time");
    assert!(finished.reply.tool_turn.is_none());
}

fn malformed_follow_up(first: &'static str, follow_up: &'static str) -> ScriptedRunner<'static> {
    ScriptedRunner::new([
        Pass {
            text: first,
            ..list()
        },
        Pass {
            text: follow_up,
            error: Some(llm::ToolCallFailure::Invalid.into()),
            ..Default::default()
        },
    ])
}

#[test]
fn malformed_follow_up_saves_the_list_with_a_notice() {
    let db = db();
    db.create_todo("Call Ana", None).unwrap();
    let before = db.list_todos().unwrap();
    let mut chat = Chat::new(&db);
    chat.user(MIXED);
    let snapshot = chat.snapshot();
    let turn = prepare(&db, &snapshot, MIXED, false);
    let (result, events) = execute(&turn, &mut malformed_follow_up("", "Discarded follow-up"));
    assert_eq!(result.unwrap().tools.unwrap().calls, list().calls);
    assert!(
        matches!(events.as_slice(), [GenerationEvent::Text { .. }, GenerationEvent::Text { text, .. }, GenerationEvent::Done { .. }] if text == FOLLOW_UP_NOTICE)
    );
    let reply = turn
        .finish(&db, &snapshot, false, &zone())
        .unwrap()
        .unwrap()
        .reply;
    assert_eq!(
        reply.message.text,
        format!("1. Call Ana — no due date\n\n{FOLLOW_UP_NOTICE}")
    );
    assert!(reply.tool_turn.is_some());
    assert_eq!(db.list_todos().unwrap(), before);
}

#[test]
fn stop_discards_the_malformed_follow_up_notice_from_saved_text() {
    #[derive(Debug)]
    enum StopAt {
        Finish,
        Notice,
        AfterDone,
    }

    for (stop_at, expected) in [
        (StopAt::Finish, None),
        (StopAt::Notice, Some("Here’s what’s on your list.")),
        (StopAt::AfterDone, None),
    ] {
        let db = db();
        db.create_todo("Call Ana", None).unwrap();
        let before = db.list_todos().unwrap();
        let mut chat = Chat::new(&db);
        chat.user(MIXED);
        let snapshot = chat.snapshot();
        let turn = prepare(&db, &snapshot, MIXED, false);
        let mut runner = malformed_follow_up(expected.unwrap_or_default(), "Discarded follow-up");
        let result = turn.generate(
            &mut runner,
            llm::Sampling::default(),
            &mut |event| {
                if matches!(stop_at, StopAt::Notice)
                    && matches!(event, GenerationEvent::Text { text, .. } if text == FOLLOW_UP_NOTICE)
                {
                    turn.stop();
                }
            },
            &zone(),
        );
        match stop_at {
            StopAt::Notice => assert!(matches!(result, Err(llm::Error::Cancelled))),
            StopAt::AfterDone => {
                result.unwrap();
                turn.stop();
            }
            StopAt::Finish => {
                result.unwrap();
            }
        }
        let finished = turn
            .finish(&db, &snapshot, matches!(stop_at, StopAt::Finish), &zone())
            .unwrap();
        assert_eq!(
            finished
                .as_ref()
                .map(|turn| turn.reply.message.text.as_str()),
            expected,
            "{stop_at:?}"
        );
        assert!(finished.is_none_or(|turn| turn.reply.tool_turn.is_none()));
        assert_eq!(
            db.get_messages(chat.session).unwrap().len(),
            1 + usize::from(expected.is_some())
        );
        assert_eq!(db.list_todos().unwrap(), before);
    }
}

#[test]
fn a_repeated_generation_saves_its_stopped_text_after_a_notice() {
    let db = db();
    let mut chat = Chat::new(&db);
    chat.user(MIXED);
    let snapshot = chat.snapshot();
    let turn = prepare(&db, &snapshot, MIXED, false);
    let (result, events) = execute(&turn, &mut malformed_follow_up("", ""));
    result.unwrap();
    assert!(
        matches!(events.as_slice(), [GenerationEvent::Text { text, .. }, GenerationEvent::Done { .. }] if text == FOLLOW_UP_NOTICE)
    );

    let mut runner = ScriptedRunner::new([Pass {
        text: "Partial",
        ..Default::default()
    }]);
    execute(&turn, &mut runner).0.unwrap();
    let finished = turn.finish(&db, &snapshot, true, &zone()).unwrap().unwrap();
    assert_eq!(finished.reply.message.text, "Partial");
    assert!(finished.reply.tool_turn.is_none());
    assert_eq!(db.get_messages(chat.session).unwrap().len(), 2);
}

#[test]
fn a_cancelled_repeat_saves_nothing_after_stopping_at_a_notice() {
    let db = db();
    let mut chat = Chat::new(&db);
    chat.user(MIXED);
    let snapshot = chat.snapshot();
    let turn = prepare(&db, &snapshot, MIXED, false);
    let mut runner = malformed_follow_up("Here’s what’s on your list.", "");
    let result = turn.generate(
        &mut runner,
        llm::Sampling::default(),
        &mut |event| {
            if matches!(event, GenerationEvent::Text { text, .. } if text == FOLLOW_UP_NOTICE) {
                turn.stop();
            }
        },
        &zone(),
    );
    assert!(matches!(result, Err(llm::Error::Cancelled)));

    let (result, events) = execute(&turn, &mut ScriptedRunner::new([]));
    assert!(matches!(result, Err(llm::Error::Cancelled)));
    assert!(events.is_empty());
    assert!(
        turn.finish(&db, &snapshot, false, &zone())
            .unwrap()
            .is_none()
    );
    assert_eq!(db.get_messages(chat.session).unwrap().len(), 1);
}

#[test]
fn an_abstained_follow_up_keeps_only_completed_calls() {
    for completed in [false, true] {
        let db = db();
        db.create_todo("Call Ana", None).unwrap();
        let before = db.list_todos().unwrap();
        let mut chat = Chat::new(&db);
        chat.user(MIXED);
        let snapshot = chat.snapshot();
        let turn = prepare(&db, &snapshot, MIXED, false);
        let mut follow_up = Pass {
            abstained: true,
            ..Default::default()
        };
        if completed {
            follow_up.calls = save(SURE).calls;
            follow_up.probability = SURE;
        }
        let expected = [list().calls, follow_up.calls.clone()].concat();
        let mut runner = ScriptedRunner::new([list(), follow_up]);
        let outcome = execute(&turn, &mut runner).0.unwrap().tools.unwrap();
        assert!(outcome.abstained);
        assert_eq!(outcome.calls, expected);
        let finished = turn
            .finish(&db, &snapshot, false, &zone())
            .unwrap()
            .unwrap();
        if completed {
            assert!(finished.reply.message.text.ends_with("Saved “Buy milk”."));
            assert_eq!(db.list_todos().unwrap().len(), before.len() + 1);
        } else {
            assert_eq!(db.list_todos().unwrap(), before);
        }
    }
}

#[test]
fn a_refused_finish_keeps_the_outcome() {
    let db = db();
    let mut chat = Chat::new(&db);
    let first = chat.send("Buy milk", &save(SURE).calls);
    chat.back();
    let snapshot = chat.snapshot();
    let turn = prepare(&db, &snapshot, "Buy milk", false);
    turn.generate(
        &mut ScriptedRunner::new([save(SURE)]),
        llm::Sampling::default(),
        &mut |_| {},
        &zone(),
    )
    .unwrap();
    assert!(matches!(
        turn.finish(&db, &snapshot, false, &zone()),
        Err(db::Error::Refused(crate::todo::Refusal::EarlierReplyStands))
    ));
    assert!(turn.has_outcome());
    tool_turn::undo(&db, first.reply.uuid).unwrap();
    assert!(
        turn.finish(&db, &chat.snapshot(), false, &zone())
            .unwrap()
            .is_some()
    );
    assert!(turn.is_saved() && !turn.has_outcome());
}

#[test]
fn list_then_complete_checks_commit_against_the_prepared_list() {
    enum Change {
        None,
        Rename,
        Midnight,
    }
    for change in [Change::None, Change::Rename, Change::Midnight] {
        let (db, clock) = db_with_clock();
        let bank = db
            .create_todo("Call bank", Some(local_ms("2026-11-11 18:00")))
            .unwrap();
        db.create_todo("Return books", Some(local_ms("2026-11-12 18:00")))
            .unwrap();
        clock.set(local_ms("2026-11-11 23:59"));
        let mut chat = Chat::new(&db);
        let user = "List today's tasks and mark the first one done";
        chat.user(user);
        let snapshot = chat.snapshot();
        let turn = prepare(&db, &snapshot, user, false);
        let mut first = list();
        first.calls = vec![call(LIST_TOOL, &[("filter", text("today"))])];
        let complete = Pass {
            calls: vec![call(COMPLETE_TOOL, &[("number", ToolValue::Integer(1))])],
            probability: SURE,
            ..Default::default()
        };
        execute(&turn, &mut ScriptedRunner::new([first, complete]))
            .0
            .unwrap();
        match change {
            Change::None => {}
            Change::Rename => {
                db.update_todo(bank.id, bank.version, "Call insurer", bank.due_at_ms)
                    .unwrap();
            }
            Change::Midnight => clock.set(local_ms("2026-11-12 00:00")),
        }
        let result = turn.finish(&db, &snapshot, false, &zone());
        if matches!(change, Change::None) {
            assert!(
                result
                    .unwrap()
                    .unwrap()
                    .reply
                    .message
                    .text
                    .ends_with("Marked “Call bank” as done.")
            );
            assert!(!db.get_todo(bank.id).unwrap().unwrap().is_open());
        } else {
            assert!(matches!(result, Err(db::Error::ConversationChanged)));
            assert!(
                db.list_todos()
                    .unwrap()
                    .iter()
                    .all(crate::todo::Todo::is_open)
            );
        }
    }
}

#[test]
fn a_time_qualified_save_after_a_title_is_kept() {
    let db = db();
    let done = db.create_todo("Research and save passwords", None).unwrap();
    db.set_todo_completed(done.id, done.version, true).unwrap();
    let user = "List research and save passwords today";
    let mut chat = Chat::new(&db);
    chat.user(user);
    let snapshot = chat.snapshot();
    let turn = prepare(&db, &snapshot, user, false);
    let mut first = list();
    first.calls = vec![call(LIST_TOOL, &[("query", text("research"))])];
    let second = Pass {
        calls: vec![call(
            SAVE_TOOL,
            &[("title", text("Save passwords")), ("when", text("today"))],
        )],
        probability: SURE,
        ..Default::default()
    };
    execute(&turn, &mut ScriptedRunner::new([first, second]))
        .0
        .unwrap();
    let finished = turn
        .finish(&db, &snapshot, false, &zone())
        .unwrap()
        .unwrap();
    let open = db
        .list_todos()
        .unwrap()
        .into_iter()
        .find(crate::todo::Todo::is_open)
        .unwrap();
    assert_eq!(open.title, "Save passwords");
    let today = local_ms("2026-11-12 00:00")..local_ms("2026-11-13 00:00");
    assert!(today.contains(&open.due_at_ms.unwrap()));
    assert!(
        finished
            .reply
            .message
            .text
            .contains("Saved “Save passwords”")
    );
}

#[test]
fn applied_retries_skip_prompt_preparation_and_generation() {
    let db = db();
    let mut chat = Chat::new(&db);
    chat.send("Add buy milk.", &save(SURE).calls);
    chat.user("Try again");
    let snapshot = chat.snapshot();
    let mut effects = Fake::default();
    effects.cancel_during_measure = true;
    let turn = draft(&db, &snapshot, "Try again", 128)
        .prepare(None, &mut effects)
        .unwrap();
    assert!(turn.messages().is_empty());

    let mut runner = ScriptedRunner::new([]);
    let (summary, events) = execute(&turn, &mut runner);
    assert_eq!(summary.unwrap().generated_tokens, Some(0));
    assert!(runner.seen.is_empty());
    assert!(matches!(events.as_slice(), [GenerationEvent::Done { .. }]));

    let finished = turn
        .finish(&db, &snapshot, false, &zone())
        .unwrap()
        .unwrap();
    assert_eq!(
        finished.reply.message.text,
        "That action already succeeded."
    );
    assert_eq!(db.list_todos().unwrap().len(), 1);
}

#[test]
fn applied_retry_refuses_to_finish_if_the_change_was_undone() {
    let db = db();
    let mut chat = Chat::new(&db);
    let original = chat.send("Add buy milk.", &save(SURE).calls);
    chat.user("Try again");
    let turn = prepare(&db, &chat.snapshot(), "Try again", false);
    execute(&turn, &mut ScriptedRunner::new([])).0.unwrap();

    tool_turn::undo(&db, original.reply.uuid).unwrap();
    let current = chat.snapshot();
    assert!(matches!(
        turn.finish(&db, &current, false, &zone()),
        Err(db::Error::ConversationChanged)
    ));
    assert!(db.list_todos().unwrap().is_empty());
    assert!(!turn.is_saved());
}

#[derive(Default)]
struct Pass {
    text: &'static str,
    calls: Vec<ToolCall>,
    probability: Option<f32>,
    generated: i32,
    abstained: bool,
    error: Option<llm::Error>,
    cancel_after: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum StopPoint {
    BeforePass(usize),
    AfterPass(usize),
    Measure,
}

struct ScriptedRunner<'a> {
    passes: VecDeque<Pass>,
    seen: Vec<ChatRequest>,
    measured: usize,
    cancel_on_measure: bool,
    cancel: bool,
    stop: Option<(&'a Turn, StopPoint)>,
}

impl ScriptedRunner<'_> {
    fn new(passes: impl IntoIterator<Item = Pass>) -> Self {
        Self {
            passes: passes.into_iter().collect(),
            seen: Vec::new(),
            measured: 16,
            cancel_on_measure: false,
            cancel: false,
            stop: None,
        }
    }

    fn is_done(&self) -> bool {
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
        let pass = self.passes.pop_front().unwrap();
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
