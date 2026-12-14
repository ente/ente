#![cfg(test)]
#![cfg(feature = "sqlite")]

use std::io::{BufWriter, Write};
use std::sync::{
    Arc,
    atomic::{AtomicI64, AtomicU64, Ordering},
};
use std::time::Duration;

use ente_ensu::conversation::{
    ConversationState, GroundingCache, GroundingCandidates, Summary, fingerprint,
};
use ente_ensu::db::{ChatDb, Clock, Sender, SqliteBackend, UuidGen};
use ente_ensu::llm::GenerationEvent;
use ente_ensu::retrieval::{GroundedExcerpt, GroundedSource, PassageLocator, SourceCitation};
use ente_ensu::todo;
use ente_ensu::tools::turn::{self as tool_turn, Confirm, Undo};
use serde::Serialize;
use serde_json::{Value, json};
use uuid::Uuid;

mod support;

const CONTEXT_SIZE: i32 = 4096;

struct StepClock(AtomicI64);

impl Clock for StepClock {
    fn now_us(&self) -> i64 {
        self.0.fetch_add(1_000, Ordering::Relaxed)
    }
}

struct SeqUuid(AtomicU64);

impl UuidGen for SeqUuid {
    fn new_uuid(&self) -> Uuid {
        Uuid::from_u128(self.0.fetch_add(1, Ordering::Relaxed).into())
    }
}

enum Step {
    Say(&'static str, &'static str),
    Grounded(&'static str, &'static str, Note),
    RenameTask(&'static str, &'static str),
    SwapSummary {
        memory: &'static str,
        regenerate: bool,
    },
    Summarize,
    UndoLast,
    Regenerate,
}

#[derive(Clone, Copy)]
enum Note {
    Library,
    Office,
}

impl Note {
    fn candidates(self) -> GroundingCandidates {
        let (row, title, passage) = match self {
            Self::Library => (
                1,
                "Library access",
                "The North branch library desk opens at 10:30 on Sundays. The contact extension for Sunday access is 726.",
            ),
            Self::Office => (
                2,
                "Office access",
                "Temporary office visitors check in at the East desk. The East desk closes at 18:45.",
            ),
        };
        let hit = GroundedExcerpt {
            locator: PassageLocator::EnsuPack {
                dataset_id: "cache-test".into(),
                revision_sha256: "a".repeat(64),
                row,
            },
            source: GroundedSource::EnsuPack {
                citation: SourceCitation {
                    dataset_id: "cache-test".into(),
                    dataset_label: "Test notes".into(),
                    credit: "Test fixture".into(),
                    title: title.into(),
                    source_url: format!("https://example.test/access/{row}"),
                    license_label: "CC BY 4.0".into(),
                    license_url: "https://creativecommons.org/licenses/by/4.0/".into(),
                },
            },
            score: 0.9,
            text: passage.into(),
        };
        GroundingCandidates::new(vec![], vec![hit], 6000).unwrap()
    }
}

#[derive(Serialize)]
struct Pass {
    prompt_tokens: i32,
    reused: i32,
    redecoded: i32,
    prefill_ms: u128,
    first_text_ms: Option<u128>,
    #[serde(skip)]
    started: Duration,
    #[serde(skip)]
    prefilled: bool,
}

fn passes(events: &[(Duration, GenerationEvent)]) -> Vec<Pass> {
    let mut passes: Vec<Pass> = Vec::new();
    for (elapsed, event) in events {
        match *event {
            GenerationEvent::PromptProgress {
                processed_tokens,
                total_tokens,
                ..
            } => {
                if passes
                    .last()
                    .is_none_or(|pass| pass.prefilled || pass.prompt_tokens != total_tokens)
                {
                    passes.push(Pass {
                        prompt_tokens: total_tokens,
                        reused: processed_tokens,
                        redecoded: total_tokens - processed_tokens,
                        prefill_ms: 0,
                        first_text_ms: None,
                        started: *elapsed,
                        prefilled: false,
                    });
                }
                if processed_tokens == total_tokens {
                    let pass = passes.last_mut().unwrap();
                    pass.prefill_ms = (*elapsed - pass.started).as_millis();
                    pass.prefilled = true;
                }
            }
            GenerationEvent::Text { ref text, .. } if !text.is_empty() => {
                let pass = passes.last_mut().unwrap();
                pass.first_text_ms
                    .get_or_insert_with(|| (*elapsed - pass.started).as_millis());
            }
            _ => {}
        }
    }
    passes
}

fn write_line(output: &mut impl Write, value: &Value) {
    serde_json::to_writer(&mut *output, value).unwrap();
    writeln!(output).unwrap();
    output.flush().unwrap();
}

#[test]
#[ignore = "requires ENSU_TEST_MODEL"]
fn scripted_conversation_reports_prompt_reuse_per_turn() {
    let context = support::model_context(CONTEXT_SIZE);
    let cache = Arc::<GroundingCache>::default();
    let system = support::system_prompt();
    let temp = tempfile::tempdir().unwrap();
    let now = chrono::NaiveDate::from_ymd_opt(2026, 11, 12)
        .unwrap()
        .and_hms_opt(14, 30, 0)
        .unwrap();
    let now_us = todo::timing::local_millis(now, &support::zone()).unwrap() * 1_000;
    let db = ChatDb::new(
        SqliteBackend::open(temp.path().join("chat.sqlite")).unwrap(),
        vec![7; 32],
        Arc::new(StepClock(AtomicI64::new(now_us))),
        Arc::new(SeqUuid(AtomicU64::new(1))),
    )
    .unwrap();
    for task in [
        "Renew passport",
        "Water the plants",
        "Return library books",
        "Call the electrician",
        "Wash the car",
    ] {
        db.create_todo(task, None).unwrap();
    }
    let session = db.create_session("Prompt cache").unwrap();
    let mut path = Vec::new();
    let steps = [
        Step::Say("chat", "Say hello in three words."),
        Step::Say("add", "Add buy milk to my to-do list."),
        Step::Say("chat", "What is 2 + 2? Reply with just the number."),
        Step::Say(
            "mention",
            "What do I need to renew my passport? One sentence.",
        ),
        Step::Say("chat", "What is the capital of France? One word."),
        Step::Say("list_then_act", "Show my open tasks and add buy eggs."),
        Step::Say("chat", "Say good morning in French."),
        Step::Say("complete", "Mark Water the plants as done."),
        Step::Say("retry", "Try again"),
        Step::UndoLast,
        Step::Say("chat", "What color is the sky on a clear day? One word."),
        Step::Regenerate,
        Step::Say(
            "mention",
            "How long can I keep library books? One sentence.",
        ),
        Step::Say("add", "Add pick up dry cleaning tomorrow to my to-do list."),
        Step::Say("retry", "Try again"),
        Step::UndoLast,
        Step::Say("chat", "What is 8 + 6? Reply with just the number."),
        Step::Regenerate,
        Step::Say("list_then_act", "Show my open tasks and add buy bread."),
        Step::Say("chat", "Say good evening in Spanish."),
        Step::Say("mention", "How often should I wash the car? One sentence."),
        Step::Say("complete", "Mark Return library books as done."),
        Step::Say("retry", "Try again"),
        Step::UndoLast,
        Step::Say("chat", "What is 12 + 9? Reply with just the number."),
        Step::Regenerate,
        Step::Say("list_then_act", "Show my open tasks and add buy coffee."),
        Step::Say("chat", "Say goodbye in three words."),
        Step::Say("list", "Show my open tasks."),
        Step::Say("chat", "Say hello in one word."),
        Step::RenameTask("Wash the car", "Wash the blue car"),
        Step::RenameTask("Wash the blue car", "Wash the red car"),
        Step::Grounded(
            "grounded",
            "What time does the Library access note say the North branch opens on Sundays?",
            Note::Library,
        ),
        Step::Grounded(
            "different_grounded",
            "Where do visitors check in according to the Office access note?",
            Note::Office,
        ),
        Step::Grounded(
            "same_grounding",
            "What time does the East desk close according to the Office access note?",
            Note::Office,
        ),
        Step::SwapSummary {
            memory: "The reservation code is ALOE-706.",
            regenerate: false,
        },
        Step::SwapSummary {
            memory: "The reservation code is ALOE-927.",
            regenerate: true,
        },
        Step::Summarize,
        Step::Say(
            "after_summary",
            "What is the reservation code? Reply with the code only.",
        ),
        Step::Say(
            "after_summary",
            "What is the site name from the conference notes?",
        ),
    ];
    let model = std::env::var("ENSU_TEST_MODEL").unwrap();
    let model = std::path::Path::new(&model)
        .parent()
        .and_then(std::path::Path::file_name)
        .and_then(|name| name.to_str())
        .unwrap_or(&model);
    let out = std::env::var("ENSU_CACHE_OUT").unwrap();
    let mut output = BufWriter::new(std::fs::File::create(&out).unwrap());
    write_line(
        &mut output,
        &json!({
            "model": model,
            "partial_prompt_reuse": context.supports_partial_prompt_reuse(),
            "rewindable": context.prompt_cache_stats().unwrap().rewindable,
            "supports_tools": context.supports_tools(),
        }),
    );
    let append = |path: &mut Vec<Uuid>, sender: &str, text: &str| {
        let message = db
            .insert_message(session.uuid, sender, text, path.last().copied(), vec![])
            .unwrap();
        path.push(message.uuid);
    };
    let mut previous_list = None;
    let mut previous_chat = None;
    let mut checked_chat_reuse = false;
    let mut previous_task_change = None;
    let mut previous_summary_swap = None;
    let mut previous_grounded = None;
    let mut first_prompt_tokens = 0;
    for (index, step) in steps.iter().enumerate() {
        let turn = index + 1;
        let mut candidates = GroundingCandidates::new(vec![], vec![], 0).unwrap();
        let mut summary_swap = None;
        let (label, run) = match step {
            Step::Say(label, text) => {
                append(&mut path, "self", text);
                (*label, true)
            }
            Step::Grounded(label, text, note) => {
                append(&mut path, "self", text);
                candidates = note.candidates();
                (*label, true)
            }
            Step::RenameTask(old, title) => {
                let task = db
                    .list_todos()
                    .unwrap()
                    .into_iter()
                    .find(|task| task.title == *old)
                    .unwrap();
                db.update_todo(task.id, task.version, title, task.due_at_ms)
                    .unwrap();
                append(&mut path, "self", "Reply with the word ready.");
                ("task_change", true)
            }
            Step::SwapSummary { memory, regenerate } => {
                if *regenerate {
                    if path.last().is_some_and(|uuid| {
                        db.get_message(*uuid)
                            .unwrap()
                            .is_some_and(|message| message.sender == Sender::Other)
                    }) {
                        path.pop();
                    }
                } else {
                    append(
                        &mut path,
                        "self",
                        "What is the reservation code? Reply with the code only.",
                    );
                }
                summary_swap = Some(*memory);
                ("summary_swap", true)
            }
            Step::Summarize => {
                for index in 0..12 {
                    let detail =
                        "Prepare the slide deck and check that the presentation equipment works. "
                            .repeat(19);
                    append(
                        &mut path,
                        "self",
                        &format!(
                            "Conference note {index}. The site is Hazel Hall and the reservation code is ALOE-927. {detail}"
                        ),
                    );
                    append(
                        &mut path,
                        "other",
                        "Noted Hazel Hall and the reservation code ALOE-927.",
                    );
                }
                append(
                    &mut path,
                    "self",
                    "What is the site name and reservation code for my conference?",
                );
                ("summarize", true)
            }
            Step::UndoLast => {
                let states = tool_turn::states(&db, session.uuid).unwrap();
                let target = path.iter().rev().find(|uuid| {
                    states
                        .get(uuid)
                        .is_some_and(|state| state.undo == Undo::Available)
                });
                if let Some(&reply) = target {
                    tool_turn::undo(&db, reply).unwrap();
                }
                write_line(
                    &mut output,
                    &json!({
                        "turn": turn, "label": "undo", "skipped": target.is_none(),
                        "passes": [], "generated_tokens": null, "called": [],
                        "offered": false, "applied": false, "cache": context.prompt_cache_stats().unwrap(),
                    }),
                );
                continue;
            }
            Step::Regenerate => {
                let states = tool_turn::states(&db, session.uuid).unwrap();
                let allowed = path.last().is_some_and(|reply| {
                    db.get_message(*reply)
                        .unwrap()
                        .is_some_and(|message| message.sender == Sender::Other)
                        && states.get(reply).is_none_or(|state| state.can_retry)
                });
                if allowed {
                    path.pop();
                }
                ("regenerate", allowed)
            }
        };
        if !run {
            write_line(
                &mut output,
                &json!({
                    "turn": turn, "label": label, "skipped": true,
                    "passes": [], "generated_tokens": null, "called": [],
                    "offered": false, "applied": false, "cache": context.prompt_cache_stats().unwrap(),
                }),
            );
            continue;
        }
        let mut snapshot = db.conversation_snapshot(session.uuid, &path).unwrap();
        if let Some(memory) = summary_swap {
            let covered = &snapshot.messages()[..2];
            let state = ConversationState {
                session_uuid: session.uuid,
                summary: Summary {
                    covered_boundary_message_uuid: covered.last().unwrap().uuid,
                    covered_prefix_fingerprint: fingerprint(covered),
                    text: memory.into(),
                },
            };
            assert!(
                db.replace_conversation_state(&mut snapshot, Some(state))
                    .unwrap()
            );
        }
        let run = support::run_turn(
            &db,
            &context,
            &cache,
            &mut snapshot,
            support::TurnOptions {
                system: &system,
                output: 96,
                candidates,
                allow_summary: true,
            },
            |_| {},
        );
        let passes = passes(&run.events);
        let calls = run
            .summary
            .tools
            .as_ref()
            .map(|outcome| outcome.calls.as_slice())
            .unwrap_or_default();
        let names: Vec<_> = calls.iter().map(|call| call.name.as_str()).collect();
        let plain_chat = matches!(label, "chat" | "mention") && calls.is_empty();
        if !passes.is_empty() {
            assert!((1..=2).contains(&passes.len()), "step {turn}");
            assert_eq!(
                run.summary.prompt_tokens,
                Some(passes.iter().map(|pass| pass.prompt_tokens).sum()),
                "step {turn}"
            );
        }
        if passes.len() == 2 {
            assert_eq!(names.first(), Some(&todo::LIST_TOOL), "step {turn}");
            assert!(passes[0].first_text_ms.is_none(), "step {turn}");
        }
        for pass in &passes {
            assert!(pass.prefilled, "step {turn}");
            assert!(
                (0..=pass.prompt_tokens).contains(&pass.reused),
                "step {turn}"
            );
            assert!(pass.prompt_tokens <= CONTEXT_SIZE, "step {turn}");
        }
        if index == 0 {
            assert_eq!(passes[0].reused, 0);
        }
        assert_eq!(
            passes.iter().any(|pass| pass.first_text_ms.is_some()),
            !run.reply.is_empty(),
            "step {turn}"
        );
        let finished = run.finished.as_ref();
        if let Some(reply) = finished {
            path.push(reply.message.uuid);
        }
        let state = finished.and_then(|reply| reply.tool_turn);
        let cache_stats = context.prompt_cache_stats().unwrap();
        let applied = state.is_some_and(|state| state.undo == Undo::Available);
        write_line(
            &mut output,
            &json!({
                "turn": turn, "label": label, "skipped": false, "passes": passes,
                "generated_tokens": run.summary.generated_tokens, "called": names,
                "reply": finished.map(|reply| &reply.message.text),
                "summarized": run.summarized,
                "cache": cache_stats,
                "offered": state.is_some_and(|state| state.confirm == Confirm::Offered),
                "applied": applied,
            }),
        );
        if index == 0 && !cache_stats.rewindable {
            assert!(
                cache_stats.checkpoints > 0,
                "first hybrid turn did not capture a checkpoint"
            );
        }
        if let Some(pass) = passes.first() {
            if index == 0 {
                first_prompt_tokens = pass.prompt_tokens;
            }
            if label == "summarize" {
                assert!(run.summarized, "step {turn} did not run summarization");
            }
            if label == "summary_swap" {
                assert!(
                    !run.summarized,
                    "step {turn} ran summarization for a stored swap"
                );
                if cache_stats.rewindable {
                    assert!(
                        pass.reused >= first_prompt_tokens - 32,
                        "step {turn} re-read the tool declarations"
                    );
                } else if let Some((last_turn, position)) = previous_summary_swap
                    && last_turn + 1 == turn
                {
                    assert_eq!(
                        pass.reused, position as i32,
                        "step {turn} failed to reuse the summary divergence checkpoint"
                    );
                }
            }
            if label == "regenerate" {
                let limit = if cache_stats.rewindable { 1 } else { 8 };
                assert!(
                    pass.redecoded <= limit,
                    "step {turn} decoded {} tokens",
                    pass.redecoded
                );
            }
            if label == "different_grounded" && !cache_stats.rewindable {
                let checkpoint = previous_grounded.unwrap();
                assert!(
                    pass.reused >= checkpoint as i32,
                    "step {turn} reused {} tokens and the previous grounded question began at {checkpoint}",
                    pass.reused,
                );
            }
            if label == "same_grounding" {
                assert!(
                    pass.redecoded <= 64,
                    "step {turn} decoded {} tokens",
                    pass.redecoded
                );
            }
            if label == "chat"
                && let Some(previous_prompt) = previous_list
            {
                assert!(
                    pass.reused >= previous_prompt - 32,
                    "step {turn} reused {} tokens (previous list {previous_prompt})",
                    pass.reused
                );
            }
            if plain_chat
                && !cache_stats.rewindable
                && let Some((previous_turn, previous_prompt)) = previous_chat
                && previous_turn + 1 == turn
            {
                assert!(
                    pass.reused >= previous_prompt - 8,
                    "step {turn} reused only {} of the previous {previous_prompt} tokens",
                    pass.reused
                );
                checked_chat_reuse = true;
            }
            if label == "task_change"
                && !cache_stats.rewindable
                && let Some((previous_turn, position)) = previous_task_change
                && previous_turn + 1 == turn
                && cache_stats.divergence == Some(position)
            {
                assert_eq!(
                    pass.reused, position as i32,
                    "step {turn} failed to reuse the stored divergence"
                );
            }
        }
        previous_list = if !applied && names.contains(&todo::LIST_TOOL) {
            passes.first().map(|pass| pass.prompt_tokens)
        } else {
            None
        };
        previous_chat = if plain_chat {
            passes.first().map(|pass| (turn, pass.prompt_tokens))
        } else {
            None
        };
        previous_grounded = if label == "grounded" {
            cache_stats.turn_start
        } else {
            None
        };
        previous_summary_swap = if label == "summary_swap" {
            if !cache_stats.rewindable {
                assert!(
                    cache_stats.divergence.is_some(),
                    "step {turn} did not retain a summary checkpoint"
                );
            }
            cache_stats.divergence.map(|position| (turn, position))
        } else {
            None
        };
        previous_task_change = if label == "task_change" {
            if !cache_stats.rewindable {
                assert!(
                    cache_stats.divergence.is_some(),
                    "step {turn} did not retain a task-change checkpoint"
                );
            }
            cache_stats.divergence.map(|position| (turn, position))
        } else {
            None
        };
    }
    assert!(
        context.prompt_cache_stats().unwrap().rewindable || checked_chat_reuse,
        "hybrid cache reuse was never checked on consecutive plain chat turns"
    );
    output.flush().unwrap();
    assert_eq!(
        std::fs::read_to_string(out).unwrap().lines().count(),
        steps.len() + 1
    );
}
