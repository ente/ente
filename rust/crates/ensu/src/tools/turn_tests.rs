use crate::db::{ChatDb, Error, SqliteBackend};
use crate::llm::{ToolOutcome, ToolValue};
use crate::todo::Refusal;
use crate::todo::{COMPLETE_TOOL, LIST_TOOL, SAVE_TOOL, Todo};
use crate::tools::test_support::*;
use crate::tools::turn::{self as tool_turn, Confirm, ToolTurnState, Undo};

const COMMAND_SEPARATORS: &[&str] = &[
    " and ",
    " then ",
    " and then ",
    " but ",
    "; ",
    "\n",
    ";\n",
    "\nand ",
    " and\n",
    " and then\n",
    ";\nand ",
    ";\nthen ",
    ";\nbut ",
    "\r\n",
    " AND THEN ",
    "\r\nand then ",
];

fn plain_exchange(db: &ChatDb<SqliteBackend>, chat: &mut Chat<'_>, text: &str) {
    chat.user("Thanks");
    let reply = tool_turn::finish_reply(db, &chat.snapshot(), text, vec![], None, &zone()).unwrap();
    chat.path.push(reply.message.uuid);
}

#[test]
fn list_references_cross_small_talk_but_respect_the_gap_and_reply_content() {
    for (reply, gap, age_minutes, expected) in [
        ("You're welcome.", 1, 0, "Marked “Buy milk” as done."),
        ("You're welcome.", 4, 0, "Mark “Buy milk” as done?"),
        ("You're welcome.", 9, 0, "There's no task 1"),
        ("You're welcome.", 0, 31, "Mark “Buy milk” as done?"),
        ("You're welcome.", 0, 25 * 60, "There's no task 1"),
        (
            "Exercises:\n1. Neck stretch\n(2) Shoulder stretch",
            1,
            0,
            "There's no task 1",
        ),
        (
            "Try this:\n- Neck stretch",
            1,
            0,
            "Mark “Buy milk” as done?",
        ),
    ] {
        let (db, clock) = db_with_clock();
        let start = db.now_ms();
        let milk = db.create_todo("Buy milk", None).unwrap();
        let mut chat = Chat::new(&db);
        chat.send("List my tasks", &[call(LIST_TOOL, &[])]);
        for _ in 0..gap {
            plain_exchange(&db, &mut chat, reply);
        }
        if age_minutes > 0 {
            clock.set(start + age_minutes * 60_000);
        }
        let selected = chat.send(
            "Mark the first one done",
            &[call(COMPLETE_TOOL, &[("number", ToolValue::Integer(1))])],
        );
        assert!(
            selected.reply.text.starts_with(expected),
            "{}",
            selected.reply.text
        );
        let milk = db.get_todo(milk.id).unwrap().unwrap();
        assert_eq!(milk.is_open(), !expected.starts_with("Marked"));
    }
}

#[test]
fn named_completions_can_apply_after_a_weak_list_reference() {
    for (reply, gap, age_minutes, user) in [
        ("", 0, 31, "I called the bank"),
        ("You're welcome.", 4, 0, "Mark call bank done"),
        (
            "Try this:\n- Neck stretch\n- Shoulder stretch",
            1,
            0,
            "I called the bank",
        ),
    ] {
        let (db, clock) = db_with_clock();
        let start = db.now_ms();
        let bank = db.create_todo("Call bank", None).unwrap();
        let milk = db.create_todo("Buy milk", None).unwrap();
        let mut chat = Chat::new(&db);
        chat.send("List my tasks", &[call(LIST_TOOL, &[])]);
        for _ in 0..gap {
            plain_exchange(&db, &mut chat, reply);
        }
        clock.set(start + age_minutes * 60_000);
        let result = chat.send(user, &[call(COMPLETE_TOOL, &[("task", text("Call bank"))])]);
        assert_eq!(result.reply.text, "Marked “Call bank” as done.", "{user}");
        assert_eq!(result.state.confirm, Confirm::None);
        assert!(!db.get_todo(bank.id).unwrap().unwrap().is_open());
        assert!(db.get_todo(milk.id).unwrap().unwrap().is_open());
    }
}

#[test]
fn a_weak_list_does_not_skip_completion_rivals() {
    for rival_already_shown in [true, false] {
        let (db, clock) = db_with_clock();
        let start = db.now_ms();
        db.create_todo("Call bank", None).unwrap();
        if rival_already_shown {
            db.create_todo("Email bank", None).unwrap();
        }
        let mut chat = Chat::new(&db);
        chat.send("List my tasks", &[call(LIST_TOOL, &[])]);
        if !rival_already_shown {
            db.create_todo("Email bank", None).unwrap();
        }
        let before = db.list_todos().unwrap();
        clock.set(start + 31 * 60_000);
        let user = if rival_already_shown {
            "I rang the bank"
        } else {
            "The bank one"
        };
        let result = chat.send(user, &[call(COMPLETE_TOOL, &[("task", text("Call bank"))])]);
        assert!(
            result
                .reply
                .text
                .starts_with("Which one should I mark as done?\n1. Call bank"),
            "{user}: {}",
            result.reply.text
        );
        assert!(result.reply.text.contains("2. Email bank"));
        assert_eq!(result.state.confirm, Confirm::None);
        assert_eq!(db.list_todos().unwrap(), before);
    }
}

#[test]
fn naming_a_shown_task_requires_words_other_than_its_time() {
    const MORNING_TASKS: &[&str] = &["Call bank", "Morning run", "Buy milk"];
    for (titles, user, picked, expected, confirm) in [
        (
            MORNING_TASKS,
            "Done this morning",
            "Morning run",
            "Mark “Morning run” as done?",
            Confirm::Offered,
        ),
        (
            MORNING_TASKS,
            "Finished it this morning",
            "Morning run",
            "Mark “Morning run” as done?",
            Confirm::Offered,
        ),
        (
            MORNING_TASKS,
            "The morning run",
            "Morning run",
            "Marked “Morning run” as done.",
            Confirm::None,
        ),
        (
            &["Book car", "Book May rent"],
            "book done in May",
            "Book May rent",
            "Which one should I mark as done?",
            Confirm::None,
        ),
        (
            &["Pay gas bill", "Pay phone bill"],
            "the gas one",
            "Pay gas bill",
            "Marked “Pay gas bill” as done.",
            Confirm::None,
        ),
    ] {
        let db = db();
        for title in titles {
            db.create_todo(*title, None).unwrap();
        }
        let before = db.list_todos().unwrap();
        let mut chat = Chat::new(&db);
        chat.send("List my tasks", &[call(LIST_TOOL, &[])]);
        let result = chat.send(user, &[call(COMPLETE_TOOL, &[("task", text(picked))])]);
        assert_eq!(result.reply.text.lines().next(), Some(expected), "{user}");
        assert_eq!(result.state.confirm, confirm, "{user}");
        if expected.starts_with("Marked") {
            let after = db.list_todos().unwrap();
            assert_eq!(
                after
                    .iter()
                    .filter(|todo| !todo.is_open())
                    .map(|todo| todo.title.as_str())
                    .collect::<Vec<_>>(),
                [picked]
            );
        } else {
            assert_eq!(db.list_todos().unwrap(), before);
            if expected.starts_with("Which") {
                for title in titles {
                    assert!(
                        result
                            .reply
                            .text
                            .contains(&format!(". {title} — no due date"))
                    );
                }
            }
        }
    }
}

#[test]
fn a_trusted_list_does_not_hide_tasks_added_after_it() {
    const BANK_TASKS: [&str; 2] = ["Call bank about loan", "Buy milk"];
    for (listed, added, user, rival) in [
        (BANK_TASKS, Some("Email bank"), "Bank done", true),
        (BANK_TASKS, None, "Bank done", false),
        (BANK_TASKS, Some("Buy stamps"), "Bank done", false),
        (
            ["Pay gas bill", "Pay phone bill"],
            Some("Buy gas canister"),
            "the gas one",
            true,
        ),
    ] {
        let db = db();
        let [picked, other] = listed;
        let selected = db.create_todo(picked, None).unwrap();
        db.create_todo(other, None).unwrap();
        let mut chat = Chat::new(&db);
        chat.send("List my tasks", &[call(LIST_TOOL, &[])]);
        if let Some(title) = added {
            let saved = chat.send(
                &format!("Add {}", title.to_lowercase()),
                &[call(SAVE_TOOL, &[("title", text(title))])],
            );
            assert_eq!(saved.reply.text, format!("Saved “{title}”."));
        }
        let before = db.list_todos().unwrap();
        let result = chat.send(user, &[call(COMPLETE_TOOL, &[("task", text(picked))])]);
        assert_eq!(result.state.confirm, Confirm::None);
        if rival {
            assert!(
                result
                    .reply
                    .text
                    .starts_with("Which one should I mark as done?\n"),
                "{user}: {}",
                result.reply.text
            );
            for title in [picked, added.unwrap()] {
                assert!(
                    result
                        .reply
                        .text
                        .contains(&format!(". {title} — no due date"))
                );
            }
            assert_eq!(db.list_todos().unwrap(), before);
        } else {
            assert_eq!(result.reply.text, format!("Marked “{picked}” as done."));
            assert!(!db.get_todo(selected.id).unwrap().unwrap().is_open());
        }
    }
}

#[test]
fn a_save_neither_restarts_nor_copies_a_weak_list_reference() {
    for (save_after_minutes, expected) in
        [(29, "Mark “Call Mom” as done?"), (31, "There's no task 1")]
    {
        let (db, clock) = db_with_clock();
        let start = db.now_ms();
        db.create_todo("Call Mom", None).unwrap();
        let mut chat = Chat::new(&db);
        chat.send("List my tasks", &[call(LIST_TOOL, &[])]);
        clock.set(start + save_after_minutes * 60_000);
        chat.send(
            "Add buy milk",
            &[call(SAVE_TOOL, &[("title", text("Buy milk"))])],
        );
        clock.set(start + 58 * 60_000);
        let selected = chat.send(
            "Mark the first one done",
            &[call(COMPLETE_TOOL, &[("number", ToolValue::Integer(1))])],
        );
        assert!(
            selected.reply.text.starts_with(expected),
            "{}",
            selected.reply.text
        );
    }
}

#[test]
fn full_tool_batch_warns_only_when_the_message_has_more_items() {
    for (user, truncated) in [
        (
            "Buy milk, then call Mom, book flight, pay rent, and buy tea",
            true,
        ),
        ("- Buy milk\n- Call Mom\n- Book flight\n- Pay rent", false),
        ("Buy milk, then call Mom; book flight，and pay rent", false),
    ] {
        let db = db();
        let calls = ["Buy milk", "Call Mom", "Book flight", "Pay rent"]
            .map(|title| call(SAVE_TOOL, &[("title", text(title))]));
        let result = Chat::new(&db).send(user, &calls);
        assert_eq!(db.list_todos().unwrap().len(), 4);
        assert_eq!(result.reply.text.ends_with("I can do up to 4 To Do actions per message, so I may have missed some. Send the rest again."), truncated);
    }
}

#[test]
fn a_save_of_only_part_of_a_named_open_task_is_offered() {
    let db = db();
    db.create_todo("Buy bread and milk", None).unwrap();
    let result = Chat::new(&db).send(
        "Show buy bread and milk",
        &[call(SAVE_TOOL, &[("title", text("milk"))])],
    );
    assert_eq!(result.reply.text, "Add “Milk” to your To Dos?");
    assert_eq!(result.state.confirm, Confirm::Offered);
    assert_eq!(db.list_todos().unwrap().len(), 1);
}

#[test]
fn a_completion_asks_when_another_task_fits_as_well() {
    for (user, picked, expected) in [
        ("I emailed the bank", "Email bank", Some("Email bank")),
        ("I emailed the bank", "Call bank", None),
        ("I rang the bank", "Email bank", None),
        ("I rang the bank", "Call bank", None),
    ] {
        let db = db();
        db.create_todo("Call bank", None).unwrap();
        db.create_todo("Email bank", None).unwrap();
        let before = db.list_todos().unwrap();
        let result = Chat::new(&db).send(user, &[call(COMPLETE_TOOL, &[("task", text(picked))])]);
        assert_eq!(result.state.confirm, Confirm::None);
        if let Some(title) = expected {
            assert_eq!(result.reply.text, format!("Marked “{title}” as done."));
        } else {
            assert!(
                result
                    .reply
                    .text
                    .starts_with("Which one should I mark as done?\n1. Call bank")
            );
            assert_eq!(db.list_todos().unwrap(), before);
        }
    }

    for (tasks, user, picked) in [
        (
            ["Buy milk", "Buy oat milk"],
            "I bought the oat milk",
            "Buy oat milk",
        ),
        (
            ["Call client", "Call client 3"],
            "I called client 3",
            "Call client 3",
        ),
    ] {
        let db = db();
        for title in tasks {
            db.create_todo(title, None).unwrap();
        }
        let result = Chat::new(&db).send(user, &[call(COMPLETE_TOOL, &[("task", text(picked))])]);
        assert_eq!(result.reply.text, format!("Marked “{picked}” as done."));
    }

    for other in ["Pay gas bill", "Buy milk"] {
        let db = db();
        db.create_todo(other, None).unwrap();
        db.create_todo("Pay phone bill", None).unwrap();
        let before = db.list_todos().unwrap();
        let mut chat = Chat::new(&db);
        let result = chat.send(
            "Check off the electricity bill",
            &[call(COMPLETE_TOOL, &[("task", text("Pay phone bill"))])],
        );
        assert_eq!(db.list_todos().unwrap(), before);
        if other == "Pay gas bill" {
            assert!(
                result
                    .reply
                    .text
                    .starts_with("Which one should I mark as done?\n1. Pay gas bill")
            );
            assert_eq!(result.state.confirm, Confirm::None);
            let clarified = chat.send(
                "the gas one",
                &[call(COMPLETE_TOOL, &[("task", text("Pay gas bill"))])],
            );
            assert_eq!(clarified.reply.text, "Marked “Pay gas bill” as done.");
        } else {
            assert_eq!(result.reply.text, "Mark “Pay phone bill” as done?");
            assert_eq!(result.state.confirm, Confirm::Offered);
        }
    }
}

#[test]
fn a_title_number_must_be_said_separately_from_a_time_or_date() {
    for user in ["I called the client at 3:30", "I called the client on 3/12"] {
        let db = db();
        db.create_todo("Call client", None).unwrap();
        db.create_todo("Call client 3", None).unwrap();
        let before = db.list_todos().unwrap();
        let result = Chat::new(&db).send(
            user,
            &[call(COMPLETE_TOOL, &[("task", text("Call client 3"))])],
        );
        assert!(
            result
                .reply
                .text
                .starts_with("Which one should I mark as done?\n"),
            "{user}: {}",
            result.reply.text
        );
        for title in ["Call client", "Call client 3"] {
            assert!(
                result
                    .reply
                    .text
                    .contains(&format!(". {title} — no due date"))
            );
        }
        assert_eq!(result.state.confirm, Confirm::None);
        assert_eq!(db.list_todos().unwrap(), before);
    }
}

#[test]
fn named_completion_keeps_time_words_in_task_titles() {
    enum Reply {
        Applied,
        Offered,
        Question,
    }
    use Reply::{Applied, Offered, Question};

    for (picked, rival, user, expected) in [
        (
            "Call tonight",
            Some("Buy milk"),
            "I called the bank",
            Offered,
        ),
        (
            "Read later",
            Some("Buy milk"),
            "I read the article",
            Offered,
        ),
        (
            "Pay May rent",
            Some("Pay June rent"),
            "I paid the May rent",
            Applied,
        ),
        ("Call bank", None, "I called the bank today", Applied),
        (
            "Book trip",
            Some("Book weekend trip"),
            "I booked the weekend trip",
            Question,
        ),
        (
            "Call mom",
            Some("Call mom Sunday"),
            "I called mom on Sunday",
            Question,
        ),
        (
            "Friday report",
            Some("Expense report"),
            "I finished the Friday report",
            Applied,
        ),
        (
            "Morning run",
            Some("Long run"),
            "Mark morning run as done",
            Applied,
        ),
        (
            "May rent",
            Some("June rent"),
            "I paid the May rent",
            Applied,
        ),
        (
            "Call bank",
            Some("Call tonight"),
            "I called the bank tonight",
            Applied,
        ),
        (
            "Buy oat milk",
            Some("Order milk tonight"),
            "I bought the oat milk tonight",
            Applied,
        ),
        (
            "Call bank",
            Some("Call bank tomorrow"),
            "I called the bank",
            Applied,
        ),
        (
            "Renew home insurance",
            Some("Morning run"),
            "Sorted the insurance this morning",
            Offered,
        ),
    ] {
        let db = db();
        let selected = db.create_todo(picked, None).unwrap();
        let rival = rival.map(|title| db.create_todo(title, None).unwrap());
        let before = db.list_todos().unwrap();
        let result = Chat::new(&db).send(user, &[call(COMPLETE_TOOL, &[("task", text(picked))])]);
        match expected {
            Applied => {
                assert_eq!(
                    result.reply.text,
                    format!("Marked “{picked}” as done."),
                    "{user}"
                );
                assert_eq!(result.state.confirm, Confirm::None);
                assert!(!db.get_todo(selected.id).unwrap().unwrap().is_open());
                if let Some(other) = rival {
                    assert_eq!(db.get_todo(other.id).unwrap(), Some(other));
                }
            }
            Offered => {
                assert_eq!(
                    result.reply.text,
                    format!("Mark “{picked}” as done?"),
                    "{user}"
                );
                assert_eq!(result.state.confirm, Confirm::Offered);
                assert_eq!(db.list_todos().unwrap(), before);
            }
            Question => {
                assert!(
                    result
                        .reply
                        .text
                        .starts_with("Which one should I mark as done?\n"),
                    "{user}: {}",
                    result.reply.text
                );
                let other = rival.unwrap();
                for title in [picked, other.title.as_str()] {
                    assert!(
                        result
                            .reply
                            .text
                            .contains(&format!(". {title} — no due date")),
                        "{user}: {}",
                        result.reply.text
                    );
                }
                assert_eq!(result.state.confirm, Confirm::None);
                assert_eq!(db.list_todos().unwrap(), before);
            }
        }
    }
}

#[test]
fn chat_calls_save_list_and_complete_tasks_with_one_reply_each() {
    let db = db();
    let mut chat = Chat::new(&db);
    let saved = chat.send(
        "Buy apples tomorrow and call Lee at 4 PM. Also water plants someday",
        &[
            call(
                SAVE_TOOL,
                &[("title", text("buy apples")), ("when", text("tomorrow"))],
            ),
            call(
                SAVE_TOOL,
                &[("title", text("Call Lee")), ("when", text("at 4 PM"))],
            ),
            call(
                SAVE_TOOL,
                &[("title", text("Water plants")), ("when", text("someday"))],
            ),
        ],
    );
    assert_eq!(
        saved.reply.text,
        [
            "Saved “Buy apples”, due Fri 13 Nov 2026, 09:00. No time was given, so I used 9:00.",
            "Saved “Call Lee”, due Thu 12 Nov 2026, 16:00.",
            "Saved “Water plants”. I couldn't work out the deadline “someday”, so it has no due date.",
        ]
        .join("\n")
    );
    assert!(saved.state.undo == Undo::Available);
    assert_eq!(saved.reply.parent_message_uuid, Some(chat.path[0]));
    let todos = db.list_todos().unwrap();
    assert_eq!(
        todos
            .iter()
            .map(|t| (t.title.as_str(), t.due_at_ms))
            .collect::<Vec<_>>(),
        [
            ("Call Lee", Some(local_ms("2026-11-12 16:00"))),
            ("Buy apples", Some(local_ms("2026-11-13 09:00"))),
            ("Water plants", None),
        ]
    );

    let listed = chat.send(
        "What's on my list?",
        &[call(LIST_TOOL, &[("filter", text("open"))])],
    );
    assert_eq!(
        listed.reply.text,
        "1. Call Lee — due Thu 12 Nov 2026, 16:00\n2. Buy apples — due Fri 13 Nov 2026, 09:00\n3. Water plants — no due date"
    );
    let done = chat.send(
        "The second one is done",
        &[call(COMPLETE_TOOL, &[("number", ToolValue::Integer(2))])],
    );
    assert_eq!(done.reply.text, "Marked “Buy apples” as done.");
    assert!(!db.get_todo(todos[1].id).unwrap().unwrap().is_open());

    let third = chat.send(
        "Done with 3",
        &[call(COMPLETE_TOOL, &[("number", ToolValue::Integer(3))])],
    );
    assert_eq!(third.reply.text, "Marked “Water plants” as done.");
    let missing = chat.send(
        "And number 7",
        &[call(COMPLETE_TOOL, &[("number", ToolValue::Integer(7))])],
    );
    assert!(
        missing.reply.text.starts_with("There's no task 7"),
        "{}",
        missing.reply.text
    );
    assert!(missing.state.undo == Undo::None);

    db.create_todo("Call Lee about the trip", None).unwrap();
    let ambiguous = chat.send(
        "I called Lee",
        &[call(COMPLETE_TOOL, &[("task", text("Lee"))])],
    );
    assert!(
        ambiguous
            .reply
            .text
            .starts_with("Which one should I mark as done?\n1. Call Lee")
    );
    let chosen = chat.send(
        "the first",
        &[call(COMPLETE_TOOL, &[("number", ToolValue::Integer(1))])],
    );
    assert_eq!(chosen.reply.text, "Marked “Call Lee” as done.");
    let unknown = chat.send(
        "I finished the dentist",
        &[call(COMPLETE_TOOL, &[("task", text("dentist"))])],
    );
    assert_eq!(
        unknown.reply.text,
        "I couldn't find an open task matching “dentist”."
    );
    let off_list = chat.send(
        "I paid the rent",
        &[call(
            COMPLETE_TOOL,
            &[("task", text("Call Lee about the trip"))],
        )],
    );
    assert_eq!(
        off_list.reply.text,
        "I couldn't find that in your open tasks."
    );
    let again = chat.send(
        "Can you try again?",
        &[call(
            COMPLETE_TOOL,
            &[("task", text("Call Lee about the trip"))],
        )],
    );
    assert_eq!(again.reply.text, off_list.reply.text);
    db.create_todo("Pay the rent", None).unwrap();
    let retried = chat.send(
        "Try again please",
        &[call(COMPLETE_TOOL, &[("task", text("Pay the rent"))])],
    );
    assert_eq!(retried.reply.text, "Marked “Pay the rent” as done.");

    db.create_todo("Zed alpha", None).unwrap();
    db.create_todo("Zed beta", None).unwrap();
    chat.send("Show my list", &[call(LIST_TOOL, &[])]);
    let narrowed = chat.send(
        "Show tasks about beta and mark the first one done",
        &[
            call(LIST_TOOL, &[("query", text("beta"))]),
            call(COMPLETE_TOOL, &[("number", ToolValue::Integer(1))]),
        ],
    );
    assert!(
        narrowed.reply.text.ends_with("Marked “Zed beta” as done."),
        "{}",
        narrowed.reply.text
    );
    let thanks = db
        .insert_message(
            chat.session,
            "self",
            "Thanks",
            chat.path.last().copied(),
            vec![],
        )
        .unwrap();
    chat.path.push(thanks.uuid);
    let welcome = tool_turn::finish_reply(
        &db,
        &chat.snapshot(),
        "You're welcome.",
        vec![],
        None,
        &zone(),
    )
    .unwrap();
    chat.path.push(welcome.message.uuid);
    let later = chat.send(
        "Mark the first one done",
        &[call(COMPLETE_TOOL, &[("number", ToolValue::Integer(1))])],
    );
    assert_eq!(later.reply.text, "“Zed beta” is already done.");

    db.create_todo("Zed gamma", None).unwrap();
    let last = chat.send(
        "Show tasks about Zed and mark the last one done",
        &[
            call(LIST_TOOL, &[("query", text("Zed"))]),
            call(COMPLETE_TOOL, &[("number", ToolValue::Integer(1))]),
        ],
    );
    assert!(
        last.reply.text.ends_with("Marked “Zed gamma” as done."),
        "{}",
        last.reply.text
    );
    let again = chat.send("List again", &[call(LIST_TOOL, &[("query", text("Zed"))])]);
    assert!(
        again.reply.text.contains("Zed alpha"),
        "{}",
        again.reply.text
    );
    let it = chat.send(
        "Mark it done",
        &[call(COMPLETE_TOOL, &[("task", text("Zed alpha"))])],
    );
    assert_eq!(it.reply.text, "Mark “Zed alpha” as done?");

    let none = chat.send(
        "Show overdue",
        &[call(LIST_TOOL, &[("filter", text("overdue"))])],
    );
    assert_eq!(none.reply.text, "No tasks match.");
    let gone = chat.send(
        "Mark the first one done",
        &[call(COMPLETE_TOOL, &[("number", ToolValue::Integer(1))])],
    );
    assert!(gone.reply.text.starts_with("There's no task 1"));
    assert!(gone.state.undo == Undo::None);

    let list = [call(LIST_TOOL, &[])];
    assert!(chat.answer(&list, SURE).is_err());
    chat.back();
    let stale = chat.snapshot();
    db.update_message_text(*chat.path.last().unwrap(), "the first one")
        .unwrap();
    assert!(matches!(
        finish(&db, &stale, &list, SURE),
        Err(Error::ConversationChanged)
    ));

    let guarded_db = self::db();
    let mut guarded = Chat::new(&guarded_db);
    guarded_db.create_todo("Buy milk", None).unwrap();
    guarded_db.create_todo("Buy bread", None).unwrap();
    guarded_db.create_todo("Call Mom", None).unwrap();
    let before = guarded_db.list_todos().unwrap();
    for user in [
        "Delete the buy milk task",
        "Please remove milk from my list",
        "Reschedule Buy milk to Friday",
        "Rename the Buy milk task to Buy bread",
        "Move Buy milk to tomorrow",
        "Change the Buy milk task to Buy bread",
        "Edit the Buy milk task",
        "Delete milk and remove bread",
        "Delete the Buy milk task and add Buy eggs",
        "Add Buy eggs and delete Buy milk",
        "Add Buy eggs; please delete 'Buy milk'",
        "Add Buy eggs\nremove Buy milk",
        "Delete 'Buy milk' and add Buy eggs",
        "Add \"Crème brûlée\"; delete “Buy milk”",
    ] {
        for confidence in [SURE, UNSURE] {
            let turn = guarded.send_as(
                user,
                &[
                    call(SAVE_TOOL, &[("title", text("Buy eggs"))]),
                    call(COMPLETE_TOOL, &[("task", text("Buy milk"))]),
                ],
                confidence,
            );
            assert_eq!(guarded_db.list_todos().unwrap(), before, "{user}");
            assert_ne!(turn.state.confirm, Confirm::Offered, "{user}");
            assert!(
                turn.reply
                    .text
                    .lines()
                    .all(|line| line == "I can't edit or delete existing tasks in chat yet.")
            );
        }
    }
    let listed = guarded.send(
        "Delete Buy milk and list tasks",
        &[
            call(COMPLETE_TOOL, &[("task", text("Buy milk"))]),
            call(LIST_TOOL, &[]),
        ],
    );
    assert!(listed.reply.text.contains("1. Buy milk"));
    assert_eq!(guarded_db.list_todos().unwrap(), before);
    for user in [
        "Delete the first one and add Buy eggs to my list",
        "Add Buy eggs to my list and delete the first one",
        "Delete #1 and add Buy eggs to my list",
        "Delete 1 and add Buy eggs to my list",
        "Delete the last one and add Buy eggs to my list",
        "Reschedule #1 to Friday and add Buy eggs to my list",
        "Reschedule the first to Friday and add Buy eggs to my list",
        "Delete the first please and add Buy eggs to my list",
        "Add Buy eggs to my list and reschedule the first to Friday",
        "Move the last to tomorrow and add Buy eggs to my list",
    ] {
        for confidence in [SURE, UNSURE] {
            guarded.send("Show my tasks", &[call(LIST_TOOL, &[])]);
            let turn = guarded.send_as(
                user,
                &[
                    call(COMPLETE_TOOL, &[("number", ToolValue::Integer(1))]),
                    call(SAVE_TOOL, &[("title", text("Buy eggs"))]),
                ],
                confidence,
            );
            assert_eq!(guarded_db.list_todos().unwrap(), before, "{user}");
            assert_eq!(turn.state.confirm, Confirm::None, "{user}");
        }
    }
    for (title, user) in [
        ("Buy bread and milk", "Delete Buy bread and milk"),
        ("Buy bread and milk", "Remove bread and milk from my list"),
        ("Buy bread and milk", "Delete bread and the milk"),
        ("Buy bread and milk", "Delete Buy bread and\nmilk"),
        ("Buy bread and milk", "Delete milk and bread"),
        ("Buy bread and milk", "Delete milk and\nbread"),
        ("Buy bread and milk", "Remove bread and some milk"),
        ("Buy bread and milk", "Delete bread and \"milk\""),
        (
            "Call Mom and Dad",
            "Delete Call Mom and Dad and add Buy eggs",
        ),
        ("Buy bread and save milk", "Delete Buy bread and save milk"),
        ("Buy bread and save milk", "Remove bread and save milk"),
        ("Buy bread and save milk", "Delete milk and save bread"),
        ("Read İ and save notes", "Delete Read İ and save notes"),
    ] {
        let db = self::db();
        let mut chat = Chat::new(&db);
        let task = db.create_todo(title, None).unwrap();
        for confidence in [SURE, UNSURE] {
            let turn = chat.send_as(
                user,
                &[call(COMPLETE_TOOL, &[("task", text(title))])],
                confidence,
            );
            assert_eq!(
                db.list_todos().unwrap().as_slice(),
                std::slice::from_ref(&task),
                "{user}"
            );
            assert_eq!(turn.state.confirm, Confirm::None, "{user}");
            assert_eq!(
                turn.reply.text,
                "I can't edit or delete existing tasks in chat yet."
            );
        }
    }
    for separator in COMMAND_SEPARATORS {
        let db = self::db();
        let mut chat = Chat::new(&db);
        let task = db
            .create_todo("Research and remove old files", None)
            .unwrap();
        for prefix in ["", "please "] {
            let user = format!("List research{separator}{prefix}remove the old files task");
            for confidence in [SURE, UNSURE] {
                let turn = chat.send_as(
                    &user,
                    &[
                        call(LIST_TOOL, &[("query", text("research"))]),
                        call(COMPLETE_TOOL, &[("task", text(&task.title))]),
                    ],
                    confidence,
                );
                assert_eq!(
                    db.list_todos().unwrap().as_slice(),
                    std::slice::from_ref(&task),
                    "{user}"
                );
                assert_eq!(turn.state.confirm, Confirm::None, "{user}");
                assert!(turn.reply.text.contains("1. Research and remove old files"));
                assert!(
                    turn.reply
                        .text
                        .contains("I can't edit or delete existing tasks in chat yet.")
                );
            }
        }
        let user = format!("Reschedule the first to Friday{separator}add Buy eggs to my list");
        for confidence in [SURE, UNSURE] {
            chat.send("Show my tasks", &[call(LIST_TOOL, &[])]);
            let turn = chat.send_as(
                &user,
                &[
                    call(COMPLETE_TOOL, &[("number", ToolValue::Integer(1))]),
                    call(SAVE_TOOL, &[("title", text("Buy eggs"))]),
                ],
                confidence,
            );
            assert_eq!(
                db.list_todos().unwrap().as_slice(),
                std::slice::from_ref(&task),
                "{user}"
            );
            assert_eq!(turn.state.confirm, Confirm::None, "{user}");
        }
        for user in [
            format!("Delete bread wrappers{separator}add Buy milk to my list"),
            format!("Add Buy milk to my list{separator}delete bread wrappers"),
        ] {
            let db = self::db();
            let mut chat = Chat::new(&db);
            let task = db.create_todo("Buy bread and milk", None).unwrap();
            let turn = chat.send(&user, &[call(SAVE_TOOL, &[("title", text("Buy milk"))])]);
            let after = db.list_todos().unwrap();
            assert_eq!(after.len(), 2, "{user}");
            assert_eq!(after[0], task, "{user}");
            assert_eq!(after[1].title, "Buy milk", "{user}");
            assert_eq!(turn.reply.text, "Saved “Buy milk”.", "{user}");
        }
    }
    for user in [
        "Delete bread wrappers and add Buy milk to my list",
        "Delete bread wrappers and call Mom and add Buy milk to my list",
        "Delete bread wrappers and save Buy milk",
    ] {
        let db = self::db();
        let mut chat = Chat::new(&db);
        let task = db.create_todo("Buy bread and milk", None).unwrap();
        let turn = chat.send(user, &[call(SAVE_TOOL, &[("title", text("Buy milk"))])]);
        let after = db.list_todos().unwrap();
        assert_eq!(after.len(), 2, "{user}");
        assert_eq!(after[0], task, "{user}");
        assert_eq!(after[1].title, "Buy milk", "{user}");
        assert_eq!(turn.reply.text, "Saved “Buy milk”.", "{user}");
    }
    for (user, title) in [
        (
            "Delete old files and add Buy tea to my to-do list",
            "Buy tea",
        ),
        (
            "Add Buy yogurt to my to-do list and delete old files",
            "Buy yogurt",
        ),
        ("Delete old files and add Buy bananas", "Buy bananas"),
        ("Add 'Buy jam' then delete old files", "Buy jam"),
        ("Move 1 file and add Buy butter to my list", "Buy butter"),
        (
            "Move the first file and add Buy cheese to my list",
            "Buy cheese",
        ),
        (
            "Move files on the first and add Buy cream to my list",
            "Buy cream",
        ),
        (
            "Delete old files and call Mom and add Buy coffee to my list",
            "Buy coffee",
        ),
        ("Remind me to delete old files", "Delete old files"),
        ("I need to move house", "Move house"),
        ("Add a task to rename the folder", "Rename the folder"),
        (
            "Add 'Research and delete old task files'",
            "Research and delete old task files",
        ),
        ("Add \"Draft and mark complete\"", "Draft and mark complete"),
    ] {
        let before = guarded_db.list_todos().unwrap();
        let turn = guarded.send(user, &[call(SAVE_TOOL, &[("title", text(title))])]);
        assert_eq!(turn.reply.text, format!("Saved “{title}”."));
        let after = guarded_db.list_todos().unwrap();
        assert_eq!(&after[..before.len()], before);
        assert_eq!(after.len(), before.len() + 1);
        assert_eq!(after.last().unwrap().title, title);
    }
}

#[test]
fn prepared_completions_keep_their_original_targets() {
    for change in [
        "none",
        "unrelated",
        "edited",
        "deleted",
        "completed",
        "duplicate",
        "fallback",
        "same-batch",
    ] {
        let db = db();
        let chat = Chat::new(&db);
        let old = db.create_todo("Buy milk", None).unwrap();
        if change == "duplicate" || change == "fallback" {
            db.create_todo(
                if change == "duplicate" {
                    "Buy milk"
                } else {
                    "Buy oat milk"
                },
                None,
            )
            .unwrap();
        }
        let user = db
            .insert_message(
                chat.session,
                "self",
                if change == "same-batch" {
                    "Add Buy milk, list tasks, and mark Buy milk done"
                } else {
                    "Buy bread, list tasks, and I bought the milk"
                },
                None,
                vec![],
            )
            .unwrap();
        let snapshot = db
            .conversation_snapshot(chat.session, &[user.uuid])
            .unwrap();
        let tools = tool_turn::turn_tools(&db, &snapshot, &user.text, &zone())
            .unwrap()
            .tools;
        match change {
            "unrelated" => {
                db.create_todo("Call Lee", None).unwrap();
            }
            "edited" => {
                db.update_todo(
                    old.id,
                    old.version,
                    &old.title,
                    Some(local_ms("2026-11-13 09:00")),
                )
                .unwrap();
            }
            "deleted" | "duplicate" | "fallback" | "same-batch" => {
                db.delete_todo(old.id, old.version).unwrap();
            }
            "completed" => {
                db.set_todo_completed(old.id, old.version, true).unwrap();
            }
            _ => {}
        }
        if change == "deleted" || change == "completed" {
            db.create_todo("Buy milk", Some(local_ms("2026-11-13 09:00")))
                .unwrap();
        }
        assert_eq!(
            tools,
            tool_turn::turn_tools(&db, &snapshot, &user.text, &zone())
                .unwrap()
                .tools
        );
        let before = db.list_todos().unwrap();
        let result = finish(
            &db,
            &snapshot,
            &[
                call(
                    SAVE_TOOL,
                    &[(
                        "title",
                        text(if change == "same-batch" {
                            "Buy milk"
                        } else {
                            "Buy bread"
                        }),
                    )],
                ),
                call(LIST_TOOL, &[]),
                call(COMPLETE_TOOL, &[("task", text("milk"))]),
            ],
            SURE,
        );
        if change == "none" || change == "unrelated" {
            let turn = result.unwrap();
            assert!(!db.get_todo(old.id).unwrap().unwrap().is_open());
            assert_eq!(db.list_todos().unwrap().len(), before.len() + 1);
            if change == "unrelated" {
                assert!(turn.reply.text.contains("Call Lee"));
            }
        } else {
            assert!(
                matches!(result, Err(Error::ConversationChanged)),
                "{change}"
            );
            assert_eq!(db.list_todos().unwrap(), before, "{change}");
            assert!(tool_turn::states(&db, chat.session).unwrap().is_empty());
            tool_turn::finish_reply(&db, &snapshot, "You're welcome.", vec![], None, &zone())
                .unwrap();
        }
    }
    let db = db();
    let mut chat = Chat::new(&db);
    let turn = chat.send(
        "Add Buy milk and mark Buy milk done",
        &[
            call(SAVE_TOOL, &[("title", text("Buy milk"))]),
            call(COMPLETE_TOOL, &[("task", text("Buy milk"))]),
        ],
    );
    assert_eq!(turn.state.undo, Undo::Available);
    let todos = db.list_todos().unwrap();
    assert_eq!(todos.len(), 1);
    assert!(!todos[0].is_open());
}

#[test]
fn follow_up_only_runs_for_a_remaining_action() {
    let db = db();
    let bank = db.create_todo("Call bank", None).unwrap();
    let bread = db.create_todo("Buy bread", None).unwrap();
    let research = db.create_todo("Research and save passwords", None).unwrap();
    let groceries = db.create_todo("Buy milk and bread", None).unwrap();
    let sequenced = db
        .create_todo("Read reports and save files then mark notes done", None)
        .unwrap();
    let user = "List bank tasks and mark the first one done";
    let mut chat = Chat::new(&db);
    chat.user(user);
    let snapshot = chat.snapshot();
    let tools = tool_turn::turn_tools(&db, &snapshot, user, &zone())
        .unwrap()
        .tools
        .unwrap();
    let follow_up = crate::todo::follow_up::FollowUp::new(
        db.list_todos().unwrap(),
        db.now_ms(),
        user.to_owned(),
    );
    let mut request = crate::llm::ChatRequest {
        messages: vec![crate::llm::ChatMessage::new("user", user)],
        tools: Some(tools.clone()),
        ..Default::default()
    };
    let listed = ToolOutcome {
        calls: vec![call(LIST_TOOL, &[("query", text("bank"))])],
        call_probability: SURE,
        ..Default::default()
    };
    let next = |request: &crate::llm::ChatRequest, outcome: &ToolOutcome| {
        follow_up.next(request.clone(), outcome, &zone())
    };
    let second = next(&request, &listed).unwrap();
    assert_eq!(
        db.list_todos().unwrap(),
        [bank, bread, research, groceries, sequenced]
    );
    assert!(
        second
            .messages
            .last()
            .unwrap()
            .content
            .contains("1. Call bank")
    );
    assert!(
        !second
            .messages
            .last()
            .unwrap()
            .content
            .contains("Buy bread")
    );
    assert_eq!(second.tools.as_ref().unwrap().max_calls, 3);
    assert_eq!(second.tools.as_ref().unwrap().tools, tools.tools);
    assert_eq!(
        second.tools.as_ref().unwrap().allowed,
        Some(vec![COMPLETE_TOOL.into()])
    );
    for user in [
        "List tasks",
        "List tasks and don't mark any done",
        "Show tasks about bread and milk",
        "List tasks and check whether the dentist is there",
        "List tasks about 'Research and save passwords'",
        "List tasks about Research and save passwords",
        "List research and save passwords please",
        "List research and save passwords today",
        "List tasks about Research and\nsave passwords",
        "List tasks about RESEARCH AND SAVE PASSWORDS",
        "List tasks about 'Research; save passwords'",
        "List tasks about \"draft and mark complete\"",
    ] {
        request.tools.as_mut().unwrap().quote_source = user.to_owned();
        assert!(next(&request, &listed).is_none());
    }
    for separator in COMMAND_SEPARATORS {
        for user in [
            format!("List research{separator}please save passwords"),
            format!("List tasks about 'Research'{separator}save passwords"),
            format!("List tasks about milk{separator}mark bread done"),
        ] {
            request.tools.as_mut().unwrap().quote_source = user.clone();
            assert!(next(&request, &listed).is_some(), "{user}");
        }
        for (open, close) in [("'", "'"), ("\"", "\""), ("“", "”"), ("‘", "’")] {
            let user = format!("List tasks about {open}Research{separator}save passwords{close}");
            request.tools.as_mut().unwrap().quote_source = user.clone();
            assert!(next(&request, &listed).is_none(), "{user}");
        }
    }
    for user in [
        "List tasks about milk and mark bread done",
        "List tasks about Research; save passwords",
        "List tasks about Research\nsave passwords",
        "List tasks about Research;\nplease save passwords",
        "List tasks about Research\nand save passwords",
        "List research and save passwords for Mom",
    ] {
        request.tools.as_mut().unwrap().quote_source = user.to_owned();
        assert!(next(&request, &listed).is_some(), "{user}");
    }
    request.tools.as_mut().unwrap().quote_source =
        "List Read reports and save files then mark notes done".to_owned();
    assert_eq!(
        next(&request, &listed).unwrap().tools.unwrap().allowed,
        Some(vec![SAVE_TOOL.into(), COMPLETE_TOOL.into()])
    );
    request.tools.as_mut().unwrap().allowed = Some(vec![LIST_TOOL.into(), SAVE_TOOL.into()]);
    assert_eq!(
        next(&request, &listed).unwrap().tools.unwrap().allowed,
        Some(vec![SAVE_TOOL.into()])
    );
    request.tools.as_mut().unwrap().allowed = None;
    request.tools.as_mut().unwrap().quote_source = user.to_owned();
    let complete = call(COMPLETE_TOOL, &[("number", ToolValue::Integer(1))]);
    assert!(
        next(
            &request,
            &ToolOutcome {
                calls: vec![listed.calls[0].clone(), complete],
                call_probability: SURE,
                ..Default::default()
            },
        )
        .is_none()
    );
    request.tools.as_mut().unwrap().max_calls = 1;
    assert!(next(&request, &listed).is_none());
}

#[test]
fn several_calls_in_one_message_each_use_the_list_in_effect() {
    for confidence in [SURE, UNSURE] {
        for (title, subject, target, number) in [
            (
                "Review first item in checklist",
                "\"Review first item in checklist\"",
                "the third one",
                Some(3),
            ),
            (
                "Review first item in checklist",
                "Review first item in checklist",
                "the third one",
                Some(3),
            ),
            (
                "Review first item in checklist",
                "\"Review first item in checklist\"",
                "it",
                Some(3),
            ),
            (
                "Review first item in checklist",
                "\"Review the first item in checklist\"",
                "it",
                Some(3),
            ),
            (
                "Review checklist",
                "\"Review the first item in checklist\"",
                "it",
                Some(3),
            ),
            (
                "Review checklist",
                "\"Review the first item in checklist\"",
                "it",
                None,
            ),
            (
                "Review checklist",
                "\"Review checklist\"",
                "the third one",
                Some(3),
            ),
        ] {
            let db = db();
            let mut chat = Chat::new(&db);
            let milk = db.create_todo("Buy milk", None).unwrap();
            let ana = db.create_todo("Call Ana", None).unwrap();
            let turn = chat.send_as(
                &format!("Add {subject}, show all my tasks, then mark {target} done"),
                &[
                    call(SAVE_TOOL, &[("title", text(title))]),
                    call(LIST_TOOL, &[]),
                    call(
                        COMPLETE_TOOL,
                        &number
                            .map(|number| ("number", ToolValue::Integer(number)))
                            .into_iter()
                            .collect::<Vec<_>>(),
                    ),
                ],
                confidence,
            );
            if confidence == UNSURE || target == "it" && number.is_some() {
                assert_eq!(turn.state.confirm, Confirm::Offered);
                tool_turn::confirm(&db, turn.reply.uuid).unwrap();
            }
            let tasks = db.list_todos().unwrap();
            assert_eq!(
                tasks
                    .iter()
                    .find(|todo| todo.title == title)
                    .unwrap()
                    .completed_at_ms
                    .is_some(),
                number.is_some(),
            );
            if number.is_none() {
                assert!(
                    turn.reply
                        .text
                        .ends_with("Which task should I mark as done?")
                );
            }
            assert!(db.get_todo(milk.id).unwrap().unwrap().is_open());
            assert!(db.get_todo(ana.id).unwrap().unwrap().is_open());
            tool_turn::undo(&db, turn.reply.uuid).unwrap();
            assert_eq!(db.list_todos().unwrap(), [milk, ana]);
        }
    }
    let db = db();
    let mut chat = Chat::new(&db);
    for title in ["Buy milk", "Write first draft", "Call Ana"] {
        db.create_todo(title, None).unwrap();
    }
    let open = |db: &ChatDb<SqliteBackend>| {
        let mut open: Vec<_> = db
            .list_todos()
            .unwrap()
            .into_iter()
            .filter(Todo::is_open)
            .map(|todo| todo.title)
            .collect();
        open.sort();
        open
    };
    let item = |number: i64| call(COMPLETE_TOOL, &[("number", ToolValue::Integer(number))]);
    chat.send("Show my list", &[call(LIST_TOOL, &[])]);
    let mixed = chat.send_as(
        "Mark Buy milk done, show remaining open tasks, and mark the last one done",
        &[
            call(COMPLETE_TOOL, &[("task", text("Buy milk"))]),
            call(LIST_TOOL, &[]),
            item(2),
        ],
        UNSURE,
    );
    assert!(
        mixed.reply.text.ends_with("Mark “Call Ana” as done?"),
        "{}",
        mixed.reply.text
    );
    chat.send("Show my list", &[call(LIST_TOOL, &[])]);
    let ends = [item(1), call(LIST_TOOL, &[]), item(2)];
    let request =
        "Mark the first task done, show remaining open tasks, then mark the last one done";
    let offered = chat.send_as(request, &ends, UNSURE);
    assert!(
        offered.reply.text.starts_with("Mark “Buy milk” as done?")
            && offered.reply.text.ends_with("Mark “Call Ana” as done?"),
        "{}",
        offered.reply.text
    );
    chat.send("Show my list", &[call(LIST_TOOL, &[])]);
    chat.send(
        "Mark Write first draft done, and mark 3 done",
        &[
            call(COMPLETE_TOOL, &[("task", text("Write first draft"))]),
            item(3),
        ],
    );
    assert_eq!(open(&db), ["Buy milk"]);
    for title in ["Write first draft", "Call Ana"] {
        db.create_todo(title, None).unwrap();
    }
    chat.send("Show my list", &[call(LIST_TOOL, &[])]);
    chat.send(request, &ends);
    assert_eq!(open(&db), ["Write first draft"]);

    for title in ["Call client 3", "Buy milk", "Call Ana"] {
        db.create_todo(title, None).unwrap();
    }
    chat.send("Show my list", &[call(LIST_TOOL, &[])]);
    let numbered = chat.send_as(
        "Mark Call client 3 done, show remaining open tasks, then mark the last one done",
        &[
            call(COMPLETE_TOOL, &[("task", text("Call client 3"))]),
            call(LIST_TOOL, &[]),
            item(3),
        ],
        UNSURE,
    );
    assert!(
        numbered.reply.text.ends_with("Mark “Call Ana” as done?"),
        "{}",
        numbered.reply.text
    );
    tool_turn::confirm(&db, numbered.reply.uuid).unwrap();
    assert_eq!(open(&db), ["Buy milk", "Write first draft"]);
    chat.send(
        "Buy milk and the draft are done",
        &[
            call(COMPLETE_TOOL, &[("task", text("Buy milk"))]),
            call(COMPLETE_TOOL, &[("task", text("Write first draft"))]),
        ],
    );

    let chained = chat.send_as(
        "Add Feed cat, show my list, then mark the last one done",
        &[
            call(SAVE_TOOL, &[("title", text("Feed cat"))]),
            call(LIST_TOOL, &[]),
            item(1),
        ],
        UNSURE,
    );
    assert!(state(&db, &chained.reply).unwrap().confirm == Confirm::Offered);
    tool_turn::confirm(&db, chained.reply.uuid).unwrap();
    assert!(open(&db).is_empty());

    db.create_todo("Zed one", None).unwrap();
    chat.send(
        "Show draft and mark number 1 done, then show Zed and mark number 1 done",
        &[
            call(LIST_TOOL, &[("query", text("draft"))]),
            item(1),
            call(LIST_TOOL, &[("query", text("Zed"))]),
            item(1),
        ],
    );
    assert!(open(&db).is_empty());

    for title in ["Call Lee", "Call Lee about the trip", "Buy apples"] {
        db.create_todo(title, None).unwrap();
    }
    chat.send("Show my list", &[call(LIST_TOOL, &[])]);
    let unclear = chat.send(
        "I called Lee, and mark the third one done",
        &[call(COMPLETE_TOOL, &[("task", text("Lee"))]), item(3)],
    );
    assert!(
        unclear.reply.text.starts_with("Which one")
            && unclear.reply.text.ends_with("Marked “Buy apples” as done."),
        "{}",
        unclear.reply.text
    );
    let polite = chat.send(
        "Could you mark it done?",
        &[call(COMPLETE_TOOL, &[("task", text("Call Lee"))])],
    );
    assert_eq!(polite.reply.text, "Mark “Call Lee” as done?");
    let dated = chat.send(
        "I finished it yesterday",
        &[call(COMPLETE_TOOL, &[("task", text("Call Lee"))])],
    );
    assert_eq!(dated.reply.text, polite.reply.text);
}

#[test]
fn messages_can_be_answered_again_until_a_reply_changes_tasks() {
    let db = db();
    let mut chat = Chat::new(&db);
    db.create_todo("Call Vidhi about Aadhar", None).unwrap();
    let missed = chat.send(
        "I talked to Vidhi",
        &[call(
            COMPLETE_TOOL,
            &[("task", text("Vidhi for her Aadhar"))],
        )],
    );
    assert!(missed.state.undo == Undo::None);
    chat.back();
    let offered = chat
        .answer(
            &[call(
                COMPLETE_TOOL,
                &[("task", text("Call Vidhi about Aadhar"))],
            )],
            UNSURE,
        )
        .unwrap();
    assert!(state(&db, &offered.reply).unwrap().confirm == Confirm::Offered);
    let done = chat
        .answer(
            &[call(
                COMPLETE_TOOL,
                &[("task", text("Call Vidhi about Aadhar"))],
            )],
            SURE,
        )
        .unwrap();
    assert_eq!(done.reply.text, "Mark “Call Vidhi about Aadhar” as done?");
    tool_turn::confirm(&db, done.reply.uuid).unwrap();
    assert!(state(&db, &offered.reply).unwrap().confirm != Confirm::Offered);
    assert!(tool_turn::confirm(&db, offered.reply.uuid).is_err());
    let list = [call(LIST_TOOL, &[])];
    assert!(matches!(chat.answer(&list, SURE), Err(Error::Refused(_))));
    tool_turn::undo(&db, done.reply.uuid).unwrap();
    assert!(chat.answer(&list, SURE).is_ok());
}

#[test]
fn unsure_calls_offer_changes_and_make_them_once_confirmed() {
    for (user, task, number, offered, completed) in [
        ("I finished the first draft", None, Some(1), true, None),
        ("Finished chapter 3", None, Some(3), true, None),
        ("I finished the first draft", None, None, false, None),
        (
            "I finished the first draft",
            Some("Write first draft"),
            None,
            false,
            Some("Write first draft"),
        ),
        (
            "Finished chapter 3",
            Some("Read chapter 3"),
            None,
            false,
            Some("Read chapter 3"),
        ),
        (
            "I finished the first one",
            None,
            Some(1),
            false,
            Some("Buy milk"),
        ),
        (
            "Finished item 3",
            None,
            Some(3),
            false,
            Some("Water plants"),
        ),
    ] {
        let db = db();
        let mut chat = Chat::new(&db);
        for title in [
            "Buy milk",
            "Call Ana",
            "Water plants",
            "Write first draft",
            "Read chapter 3",
        ] {
            db.create_todo(title, None).unwrap();
        }
        chat.send("Show my list", &[call(LIST_TOOL, &[])]);
        let mut args = Vec::new();
        args.extend(task.map(|task| ("task", text(task))));
        args.extend(number.map(|number| ("number", ToolValue::Integer(number))));
        let turn = chat.send(user, &[call(COMPLETE_TOOL, &args)]);
        assert_eq!(turn.state.confirm == Confirm::Offered, offered, "{user}");
        let done: Vec<_> = db
            .list_todos()
            .unwrap()
            .into_iter()
            .filter(|todo| !todo.is_open())
            .map(|todo| todo.title)
            .collect();
        assert_eq!(done, completed.into_iter().collect::<Vec<_>>(), "{user}");
    }

    let db = db();
    let mut chat = Chat::new(&db);
    db.create_todo("Pay rent", None).unwrap();
    let turn = chat.send_as(
        "Buy stamps tomorrow, and I paid the rent",
        &[
            call(
                SAVE_TOOL,
                &[("title", text("Buy stamps")), ("when", text("tomorrow"))],
            ),
            call(COMPLETE_TOOL, &[("task", text("rent"))]),
        ],
        UNSURE,
    );
    assert_eq!(
        turn.reply.text,
        "Add “Buy stamps”, due Fri 13 Nov 2026, 09:00 to your To Dos? No time was given, so I used 9:00.\nMark “Pay rent” as done?"
    );
    assert!(turn.state.confirm == Confirm::Offered && turn.state.undo == Undo::None);
    let list = |db: &ChatDb<SqliteBackend>| {
        db.list_todos()
            .unwrap()
            .into_iter()
            .map(|todo| (todo.title.clone(), todo.is_open()))
            .collect::<Vec<_>>()
    };
    assert_eq!(list(&db), [("Pay rent".to_owned(), true)]);
    let offer = state(&db, &turn.reply).unwrap();
    assert!(offer.confirm == Confirm::Offered && offer.undo == Undo::None);

    let history = tool_turn::history(&db, std::slice::from_ref(&turn.reply)).unwrap();
    assert_eq!(history[&turn.reply.uuid].proposal, Some(false));

    let replaced = chat.send_as(
        "Maybe buy tea",
        &[call(SAVE_TOOL, &[("title", text("Buy tea"))])],
        UNSURE,
    );
    chat.back();
    tool_turn::finish_reply(&db, &chat.snapshot(), "Tea is nice.", vec![], None, &zone()).unwrap();
    assert!(tool_turn::confirm(&db, replaced.reply.uuid).is_err());
    chat.back();

    assert!(tool_turn::confirm(&db, turn.reply.uuid).unwrap().undo == Undo::Available);
    assert_eq!(
        list(&db),
        [
            ("Buy stamps".to_owned(), true),
            ("Pay rent".to_owned(), false)
        ]
    );
    let added = db.list_todos().unwrap().remove(0);
    assert_eq!(added.due_at_ms, Some(local_ms("2026-11-13 09:00")));
    let made_state = state(&db, &turn.reply).unwrap();
    assert!(made_state.confirm != Confirm::Offered && made_state.undo == Undo::Available);
    assert_eq!(
        tool_turn::history(&db, std::slice::from_ref(&turn.reply)).unwrap()[&turn.reply.uuid]
            .proposal,
        Some(true)
    );
    assert_eq!(
        tool_turn::confirm(&db, turn.reply.uuid).unwrap(),
        made_state
    );

    tool_turn::undo(&db, turn.reply.uuid).unwrap();
    assert_eq!(list(&db), [("Pay rent".to_owned(), true)]);
}

#[test]
fn offers_conflict_with_edits_made_since() {
    let db = db();
    let mut chat = Chat::new(&db);
    let rent = db.create_todo("Pay rent", None).unwrap();
    let turn = chat.send_as(
        "I paid the rent",
        &[call(COMPLETE_TOOL, &[("task", text("rent"))])],
        UNSURE,
    );
    assert!(state(&db, &turn.reply).unwrap().confirm == Confirm::Offered);
    let renamed = db
        .update_todo(rent.id, rent.version, "Pay the rent", None)
        .unwrap();
    assert!(state(&db, &turn.reply).unwrap().confirm != Confirm::Offered);
    db.update_todo(renamed.id, renamed.version, "Pay rent", None)
        .unwrap();
    assert!(state(&db, &turn.reply).unwrap().confirm == Confirm::Offered);
    let renamed = db.list_todos().unwrap().remove(0);
    db.update_todo(renamed.id, renamed.version, "Pay the rent", None)
        .unwrap();
    assert!(tool_turn::confirm(&db, turn.reply.uuid).is_err());
    assert!(db.list_todos().unwrap()[0].is_open());
    assert!(state(&db, &turn.reply).unwrap().confirm != Confirm::Offered);
    assert!(tool_turn::confirm(&db, turn.reply.uuid).is_err());
}

#[test]
fn saves_only_repeat_when_the_user_requests_it_or_confirms() {
    let db = db();
    let mut chat = Chat::new(&db);
    let save = call(SAVE_TOOL, &[("title", text("Buy milk"))]);
    let saved = chat.send("Add buy milk", &[save.clone(), save.clone()]);
    assert_eq!(saved.reply.text, "Saved “Buy milk”.");
    assert_eq!(db.list_todos().unwrap().len(), 1);

    let duplicate = chat.send("Add buy milk", std::slice::from_ref(&save));
    assert_eq!(
        duplicate.reply.text,
        "“Buy milk” is already on your list. Add it again?"
    );
    assert_eq!(duplicate.state.confirm, Confirm::Offered);
    assert_eq!(db.list_todos().unwrap().len(), 1);
    let retry = chat.send("Try again", std::slice::from_ref(&save));
    assert_eq!(retry.reply.text, duplicate.reply.text);
    tool_turn::confirm(&db, retry.reply.uuid).unwrap();
    assert_eq!(db.list_todos().unwrap().len(), 2);

    let explicit = chat.send("Add another buy milk", std::slice::from_ref(&save));
    assert_eq!(explicit.reply.text, "Saved “Buy milk”.");
    let no_title = chat.send("Add it again", std::slice::from_ref(&save));
    assert_eq!(no_title.reply.text, "Add “Buy milk” to your To Dos?");
    assert_eq!(no_title.state.confirm, Confirm::Offered);
    let explicit_twice = chat.send("Add buy milk twice", &[save.clone(), save]);
    assert_eq!(explicit_twice.state.confirm, Confirm::None);
    assert_eq!(db.list_todos().unwrap().len(), 5);
}

#[test]
fn an_unbacked_repeat_only_reuses_a_save_that_stands() {
    for undone in [false, true] {
        let db = db();
        let mut chat = Chat::new(&db);
        let save = [call(SAVE_TOOL, &[("title", text("Buy milk"))])];
        let prior = chat.send("Add buy milk", &save);
        if undone {
            tool_turn::undo(&db, prior.reply.uuid).unwrap();
        }
        let repeat = chat.send("Nochmal", &save);
        if undone {
            assert_eq!(repeat.reply.text, "Add “Buy milk” to your To Dos?");
            assert_eq!(repeat.state.confirm, Confirm::Offered);
            assert!(db.list_todos().unwrap().is_empty());
        } else {
            assert_eq!(repeat.reply.text, "“Buy milk” is already on your list.");
            assert_eq!(repeat.state.confirm, Confirm::None);
            assert_eq!(db.list_todos().unwrap().len(), 1);
        }
    }
}

#[test]
fn adding_a_duplicate_after_preparation_or_an_offer_makes_it_stale() {
    let db = db();
    let mut chat = Chat::new(&db);
    let save = [call(SAVE_TOOL, &[("title", text("Buy tea"))])];
    let offered = chat.send_as("Add buy tea", &save, UNSURE);
    // Use a separate session to isolate the prepared turn from the offered reply.
    let mut chat = Chat::new(&db);
    chat.user("Add buy tea");
    let prepared = chat.snapshot();
    db.create_todo("Buy tea", None).unwrap();
    assert!(matches!(
        finish(&db, &prepared, &save, SURE),
        Err(Error::ConversationChanged)
    ));
    assert_eq!(state(&db, &offered.reply).unwrap().confirm, Confirm::Stale);

    let db = self::db();
    let mut chat = Chat::new(&db);
    let offered = chat.send_as("Add buy tea", &save, UNSURE);
    db.create_todo("Buy tea", Some(local_ms("2026-11-13 09:00")))
        .unwrap();
    assert_eq!(state(&db, &offered.reply).unwrap().confirm, Confirm::Stale);
}

#[test]
fn sure_changes_apply_while_the_rest_wait_for_confirmation() {
    for confirm_first in [true, false] {
        let db = db();
        let vidhi = db.create_todo("Call Vidhi about Aadhar", None).unwrap();
        let mut chat = Chat::new(&db);
        let reply = chat.send(
            "Add buy bread, and I talked to Vidhi",
            &[
                call(SAVE_TOOL, &[("title", text("Buy bread"))]),
                call(COMPLETE_TOOL, &[("task", text(&vidhi.title))]),
            ],
        );
        assert_eq!(
            reply.reply.text,
            "Saved “Buy bread”.\nMark “Call Vidhi about Aadhar” as done?"
        );
        assert_eq!(reply.state.undo, Undo::Available);
        assert_eq!(reply.state.confirm, Confirm::Offered);
        assert_eq!(db.list_todos().unwrap().len(), 2);
        assert!(db.get_todo(vidhi.id).unwrap().unwrap().is_open());
        if confirm_first {
            let confirmed = tool_turn::confirm(&db, reply.reply.uuid).unwrap();
            assert_eq!(confirmed.confirm, Confirm::None);
            assert!(!db.get_todo(vidhi.id).unwrap().unwrap().is_open());
        }
        assert_eq!(
            tool_turn::undo(&db, reply.reply.uuid).unwrap().undo,
            Undo::Undone
        );
        assert_eq!(db.list_todos().unwrap().len(), 1);
        assert!(db.get_todo(vidhi.id).unwrap().unwrap().is_open());
        if !confirm_first {
            assert!(matches!(
                tool_turn::confirm(&db, reply.reply.uuid),
                Err(Error::Refused(Refusal::OfferStale))
            ));
        }
    }
}

#[test]
fn a_merged_change_is_offered_if_either_step_needs_confirmation() {
    let db = db();
    let reply = Chat::new(&db).send(
        "Add stamps and mark buy stamps done",
        &[
            call(SAVE_TOOL, &[("title", text("Buy stamps"))]),
            call(COMPLETE_TOOL, &[("task", text("Buy stamps"))]),
        ],
    );
    assert_eq!(reply.state.confirm, Confirm::None);
    assert_eq!(reply.state.undo, Undo::Available);
    assert!(!db.list_todos().unwrap()[0].is_open());

    let db = self::db();
    let reply = Chat::new(&db).send(
        "Add stamps and mark it done",
        &[
            call(SAVE_TOOL, &[("title", text("Buy stamps"))]),
            call(COMPLETE_TOOL, &[("task", text("Buy stamps"))]),
        ],
    );
    assert_eq!(
        reply.reply.text,
        "Add “Buy stamps” to your To Dos?\nMark “Buy stamps” as done?"
    );
    assert_eq!(reply.state.confirm, Confirm::Offered);
    assert!(db.list_todos().unwrap().is_empty());
    tool_turn::confirm(&db, reply.reply.uuid).unwrap();
    assert!(!db.list_todos().unwrap()[0].is_open());
}

#[test]
fn an_offer_expires_after_two_distinct_later_users_are_answered() {
    use std::sync::{
        Arc,
        atomic::{AtomicUsize, Ordering},
    };

    let db = db();
    let mut chat = Chat::new(&db);
    let offered = chat.send_as(
        "Add buy tea",
        &[call(SAVE_TOOL, &[("title", text("Buy tea"))])],
        UNSURE,
    );
    let notifications = Arc::new(AtomicUsize::new(0));
    db.observe_tools(Arc::new({
        let notifications = Arc::clone(&notifications);
        move || {
            notifications.fetch_add(1, Ordering::Relaxed);
        }
    }));
    plain_exchange(&db, &mut chat, "You're welcome.");
    assert_eq!(notifications.load(Ordering::Relaxed), 1);
    assert_eq!(
        state(&db, &offered.reply).unwrap().confirm,
        Confirm::Offered
    );
    let first_later_user = chat.path[chat.path.len() - 2];
    db.insert_message(
        chat.session,
        "other",
        "Any time.",
        Some(first_later_user),
        vec![],
    )
    .unwrap();
    assert_eq!(
        state(&db, &offered.reply).unwrap().confirm,
        Confirm::Offered
    );
    let snapshot = chat.snapshot();

    // An answer on another branch counts, but does not alter the captured path.
    let second = db
        .insert_message(
            chat.session,
            "self",
            "Hello",
            Some(offered.reply.uuid),
            vec![],
        )
        .unwrap();
    assert_eq!(
        state(&db, &offered.reply).unwrap().confirm,
        Confirm::Offered
    );
    db.insert_message(chat.session, "other", "Hi.", Some(second.uuid), vec![])
        .unwrap();
    assert_eq!(notifications.load(Ordering::Relaxed), 3);
    assert_eq!(state(&db, &offered.reply).unwrap().confirm, Confirm::Stale);
    assert!(db.conversation_snapshot_matches(&snapshot).unwrap());
    assert!(matches!(
        tool_turn::confirm(&db, offered.reply.uuid),
        Err(Error::Refused(Refusal::OfferStale))
    ));
    assert!(db.list_todos().unwrap().is_empty());
}

#[test]
fn consecutive_offers_can_be_confirmed_in_either_order() {
    for reverse in [false, true] {
        let db = db();
        let mut chat = Chat::new(&db);
        let mut replies =
            [("Add buy tea", "Buy tea"), ("Add buy milk", "Buy milk")].map(|(user, title)| {
                chat.send_as(user, &[call(SAVE_TOOL, &[("title", text(title))])], UNSURE)
                    .reply
            });
        if reverse {
            replies.reverse();
        }
        for reply in replies {
            assert_eq!(state(&db, &reply).unwrap().confirm, Confirm::Offered);
            tool_turn::confirm(&db, reply.uuid).unwrap();
        }
        assert_eq!(db.list_todos().unwrap().len(), 2);
    }
}

#[test]
fn saves_decline_past_reports_and_other_peoples_obligations() {
    for (user, title, wording) in [
        (
            "I bought milk yesterday.",
            "Buy milk",
            "That sounds already done, so I haven't added it.",
        ),
        (
            "Yesterday I bought milk.",
            "Buy milk",
            "That sounds already done, so I haven't added it.",
        ),
        (
            "Yesterday, I bought milk.",
            "Buy milk",
            "That sounds already done, so I haven't added it.",
        ),
        (
            "I picked up the dry cleaning on my way home.",
            "Pick up the dry cleaning",
            "That sounds already done, so I haven't added it.",
        ),
        (
            "My wife needs to renew her passport.",
            "Renew passport",
            "That's on them, so I haven't added it to your list.",
        ),
        (
            "My wife has to call the bank tomorrow.",
            "Call bank",
            "That's on them, so I haven't added it to your list.",
        ),
        (
            "My colleague Ravi has to finish the budget by Thursday.",
            "Finish the budget",
            "That's on them, so I haven't added it to your list.",
        ),
    ] {
        let db = db();
        let reply = Chat::new(&db).send(user, &[call(SAVE_TOOL, &[("title", text(title))])]);
        assert_eq!(reply.reply.text, wording, "{user}");
        assert_eq!(reply.state.confirm, Confirm::None);
        assert!(db.list_todos().unwrap().is_empty());
    }

    for (user, title) in [
        ("I bought bread and add eggs", "Eggs"),
        ("I need to buy milk", "Buy milk"),
        ("I have to call the bank", "Call bank"),
        ("I forgot to buy milk yesterday", "Buy milk"),
        ("I didnt buy milk yesterday", "Buy milk"),
        ("I did not buy milk yesterday", "Buy milk"),
        (
            "I will return the shoes I bought last week",
            "Return the shoes",
        ),
        ("I went to the store, get milk tomorrow", "Get milk"),
        ("I went to the store, get milk", "Get milk"),
        ("I want the last loaf", "Last loaf"),
        (
            "I booked a dentist appointment for tomorrow",
            "Dentist appointment",
        ),
        ("My boss wants to meet tomorrow at 3", "Meet"),
        ("Remind my wife to renew her passport", "Renew passport"),
        (
            "Mi esposa necesita renovar su pasaporte",
            "Renovar pasaporte",
        ),
    ] {
        let db = db();
        let reply = Chat::new(&db).send(user, &[call(SAVE_TOOL, &[("title", text(title))])]);
        assert_eq!(reply.reply.text, format!("Saved “{title}”."), "{user}");
        assert_eq!(reply.state.confirm, Confirm::None);
        assert_eq!(db.list_todos().unwrap().len(), 1);
    }
}

#[test]
fn a_save_without_a_backed_title_requires_confirmation() {
    let db = db();
    let mut chat = Chat::new(&db);
    let offered = chat.send(
        "Add stamps",
        &[call(SAVE_TOOL, &[("title", text("Buy stamps"))])],
    );
    assert_eq!(offered.reply.text, "Add “Buy stamps” to your To Dos?");
    assert_eq!(offered.state.confirm, Confirm::Offered);
    assert!(db.list_todos().unwrap().is_empty());
    tool_turn::confirm(&db, offered.reply.uuid).unwrap();
    assert_eq!(db.list_todos().unwrap()[0].title, "Buy stamps");
}

#[test]
fn calls_without_a_confidence_are_offered_and_lists_always_run() {
    let db = db();
    let mut chat = Chat::new(&db);
    let saved = chat.send(
        "Buy stamps",
        &[call(SAVE_TOOL, &[("title", text("Buy stamps"))])],
    );
    assert!(tool_turn::confirm(&db, saved.reply.uuid).is_err());
    let offered = chat.send_as(
        "Buy milk",
        &[call(SAVE_TOOL, &[("title", text("Buy milk"))])],
        None,
    );
    assert!(offered.state.confirm == Confirm::Offered);
    assert_eq!(db.list_todos().unwrap().len(), 1);
    let listed = chat.send_as(
        "What's on my list?",
        &[call(LIST_TOOL, &[("filter", text("open"))])],
        UNSURE,
    );
    assert_eq!(listed.reply.text, "1. Buy stamps — no due date");
    assert!(listed.state.confirm != Confirm::Offered);
}

#[test]
fn undo_reverts_a_turn_once_and_refuses_after_later_edits() {
    let db = db();
    let mut chat = Chat::new(&db);
    let existing = db.create_todo("Pay rent", None).unwrap();
    let turn = chat.send(
        "Add buy stamps and I paid rent",
        &[
            call(SAVE_TOOL, &[("title", text("Buy stamps"))]),
            call(COMPLETE_TOOL, &[("task", text("rent"))]),
        ],
    );
    assert_eq!(
        state(&db, &turn.reply),
        Some(ToolTurnState {
            undo: Undo::Available,
            confirm: Confirm::None,
            can_retry: false,
        })
    );
    let next = db
        .insert_message(chat.session, "self", "ok", Some(turn.reply.uuid), vec![])
        .unwrap();
    chat.path.push(next.uuid);
    let mut summarised = chat.snapshot();
    let memory = crate::conversation::ConversationState::new(
        chat.session,
        &summarised.messages()[..2],
        "Saved stamps".into(),
    )
    .unwrap();
    assert!(
        db.replace_conversation_state(&mut summarised, Some(memory))
            .unwrap()
    );
    tool_turn::undo(&db, turn.reply.uuid).unwrap();
    assert!(!db.conversation_snapshot_matches(&summarised).unwrap());
    assert!(chat.snapshot().state().is_none());
    chat.back();
    let todos = db.list_todos().unwrap();
    assert_eq!(todos.len(), 1);
    assert!(todos[0].is_open());
    assert_eq!(todos[0].version, existing.version + 2);
    assert_eq!(
        tool_turn::undo(&db, turn.reply.uuid).unwrap().undo,
        Undo::Undone
    );

    let again = chat.send("Add milk", &[call(SAVE_TOOL, &[("title", text("milk"))])]);
    let milk = db
        .list_todos()
        .unwrap()
        .into_iter()
        .find(|todo| todo.title == "Milk")
        .unwrap();
    db.update_todo(milk.id, milk.version, "Oat milk", None)
        .unwrap();
    assert!(tool_turn::undo(&db, again.reply.uuid).is_err());
    assert_eq!(db.list_todos().unwrap().len(), 2);

    let listed = chat.send("List", &[call(LIST_TOOL, &[("filter", text("all"))])]);
    assert!(tool_turn::undo(&db, listed.reply.uuid).is_err());
}

#[test]
fn undo_puts_back_the_tasks_left_alone_and_keeps_the_edited_ones() {
    let db = db();
    let mut chat = Chat::new(&db);
    let save = [
        call(SAVE_TOOL, &[("title", text("Buy stamps"))]),
        call(SAVE_TOOL, &[("title", text("Buy milk"))]),
    ];
    let turn = chat.send("Add buy stamps and buy milk", &save);
    let milk = db
        .list_todos()
        .unwrap()
        .into_iter()
        .find(|todo| todo.title == "Buy milk")
        .unwrap();
    db.update_todo(milk.id, milk.version, "Buy oat milk", None)
        .unwrap();
    assert!(state(&db, &turn.reply).unwrap().undo == Undo::Available);
    chat.back();
    assert!(matches!(chat.answer(&save, SURE), Err(Error::Refused(_))));

    assert_eq!(
        tool_turn::undo(&db, turn.reply.uuid).unwrap().undo,
        Undo::PartlyUndone
    );
    assert_eq!(state(&db, &turn.reply).unwrap().undo, Undo::PartlyUndone);
    let titles: Vec<_> = db
        .list_todos()
        .unwrap()
        .into_iter()
        .map(|todo| todo.title)
        .collect();
    assert_eq!(titles, ["Buy oat milk"]);
    assert!(chat.answer(&save, SURE).is_ok());
}

#[test]
fn history_follows_stored_turns() {
    let db = db();
    let mut chat = Chat::new(&db);
    let calls = [
        call(
            SAVE_TOOL,
            &[("title", text("Late")), ("when", text("Friday at 6 PM"))],
        ),
        call(
            SAVE_TOOL,
            &[("title", text("Soon")), ("when", text("in 20 minutes"))],
        ),
    ];
    let turn = chat.send("Late on Friday at 6 PM, and soon in 20 minutes", &calls);
    let messages = db.get_messages(chat.session).unwrap();
    let history = tool_turn::history(&db, &messages).unwrap();
    assert_eq!(history.len(), 1);
    assert_eq!(history[&turn.reply.uuid].calls, calls);
    assert!(!history[&turn.reply.uuid].undone);

    db.delete_session(chat.session).unwrap();
    assert!(tool_turn::history(&db, &messages).unwrap().is_empty());
    assert_eq!(db.list_todos().unwrap().len(), 2);
}

#[test]
fn an_offer_to_add_goes_stale_once_the_task_is_added_another_way() {
    let db = db();
    let mut chat = Chat::new(&db);
    let save = [call(SAVE_TOOL, &[("title", text("Buy tea"))])];
    let offer = chat.send_as("Maybe buy tea", &save, UNSURE);
    assert_eq!(offer.state.confirm, Confirm::Offered);
    chat.send("Yes, buy tea", &save);
    assert_eq!(state(&db, &offer.reply).unwrap().confirm, Confirm::Stale);
    assert!(matches!(
        tool_turn::confirm(&db, offer.reply.uuid),
        Err(Error::Refused(Refusal::OfferStale))
    ));
    assert_eq!(db.list_todos().unwrap().len(), 1);
}

#[test]
fn task_changes_recheck_the_live_unsupported_edit_guard() {
    for (user, call) in [
        (
            "Delete Buy bread and save milk",
            call(SAVE_TOOL, &[("title", text("milk"))]),
        ),
        (
            "Delete Buy bread and mark Call Alex done",
            call(COMPLETE_TOOL, &[("task", text("Call Alex"))]),
        ),
    ] {
        for confidence in [SURE, UNSURE] {
            for added in ["Buy bread", "Water plants"] {
                let db = db();
                db.create_todo("Call Alex", None).unwrap();
                let mut chat = Chat::new(&db);
                chat.user(user);
                let snapshot = chat.snapshot();
                db.create_todo(added, None).unwrap();
                let before = db.list_todos().unwrap();
                let messages = db.get_messages(chat.session).unwrap();
                let result = finish(&db, &snapshot, std::slice::from_ref(&call), confidence);
                if added == "Buy bread" {
                    assert!(
                        matches!(result, Err(Error::ConversationChanged)),
                        "{user}, {confidence:?}"
                    );
                    assert_eq!(db.list_todos().unwrap(), before);
                    assert_eq!(db.get_messages(chat.session).unwrap(), messages);
                    assert!(tool_turn::states(&db, chat.session).unwrap().is_empty());
                } else {
                    let turn = result.unwrap();
                    if confidence == UNSURE {
                        assert_eq!(turn.state.confirm, Confirm::Offered);
                        assert_eq!(db.list_todos().unwrap(), before);
                    } else {
                        assert_eq!(turn.state.undo, Undo::Available);
                        assert_ne!(db.list_todos().unwrap(), before);
                    }
                }
            }
        }
    }
}

#[test]
fn a_completion_commits_unless_its_target_changed() {
    for change in ["added duplicate", "edited", "completed", "deleted"] {
        let db = db();
        let target = db.create_todo("Buy milk", None).unwrap();
        let mut chat = Chat::new(&db);
        chat.user("Mark Buy milk done");
        let snapshot = chat.snapshot();
        let duplicate = match change {
            "added duplicate" => Some(db.create_todo("Buy milk", None).unwrap()),
            "edited" => {
                db.update_todo(
                    target.id,
                    target.version,
                    "Buy milk",
                    Some(local_ms("2026-11-13 09:00")),
                )
                .unwrap();
                None
            }
            "completed" => {
                db.set_todo_completed(target.id, target.version, true)
                    .unwrap();
                None
            }
            "deleted" => {
                db.delete_todo(target.id, target.version).unwrap();
                None
            }
            _ => unreachable!(),
        };
        let before = db.list_todos().unwrap();
        let result = finish(
            &db,
            &snapshot,
            &[call(COMPLETE_TOOL, &[("task", text("Buy milk"))])],
            SURE,
        );
        if let Some(duplicate) = duplicate {
            assert_eq!(result.unwrap().state.undo, Undo::Available);
            assert!(!db.get_todo(target.id).unwrap().unwrap().is_open());
            assert_eq!(db.get_todo(duplicate.id).unwrap(), Some(duplicate));
        } else {
            assert!(
                matches!(result, Err(Error::ConversationChanged)),
                "{change}"
            );
            assert_eq!(db.list_todos().unwrap(), before);
        }
    }
}

#[test]
fn an_ambiguous_completion_checks_that_its_choices_are_current() {
    for removed in [false, true] {
        let db = db();
        let first = db.create_todo("Call Lee", None).unwrap();
        let second = db.create_todo("Call Lee about the trip", None).unwrap();
        let mut chat = Chat::new(&db);
        chat.user("I called Lee");
        let snapshot = chat.snapshot();
        if removed {
            db.delete_todo(second.id, second.version).unwrap();
        }
        let result = finish(
            &db,
            &snapshot,
            &[call(COMPLETE_TOOL, &[("task", text("Lee"))])],
            SURE,
        );
        if removed {
            assert!(matches!(result, Err(Error::ConversationChanged)));
        } else {
            assert!(result.unwrap().reply.text.starts_with("Which one"));
        }
        assert_eq!(db.get_todo(first.id).unwrap(), Some(first));
    }
}
