use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::db::{Backend, BackendTx, ChatDb, Error, Result};
use crate::llm::{ToolCall, ToolRequest};
use crate::todo::{self, ListFilter, PlanInput, Todo, TodoChange, matching};

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(default)]
pub(crate) struct TodoTurnData {
    pub(crate) responses: Vec<String>,
    pub(crate) changes: Vec<TodoChange>,
    pub(crate) proposed: Vec<TodoChange>,
    pub(crate) shown: Vec<Uuid>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub(crate) asked: Vec<usize>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(crate) shown_at_ms: Option<i64>,
}

fn same_task(current: &Todo, left: &Todo) -> bool {
    current.title == left.title
        && current.due_at_ms == left.due_at_ms
        && current.completed_at_ms == left.completed_at_ms
}

pub(crate) fn request<B: Backend>(
    db: &ChatDb<B>,
    todos: &[Todo],
    user_text: &str,
    zone: &impl chrono::TimeZone,
) -> ToolRequest {
    let open = todo::select_tasks(todos, ListFilter::Open, None, db.now_ms(), zone);
    let titles: Vec<&str> = open.iter().map(|todo| todo.title.as_str()).collect();
    todo::chat_tools(user_text, &titles)
}

pub(crate) fn apply<B: Backend, T: BackendTx>(
    db: &ChatDb<B>,
    tx: &T,
    input: &PlanInput<'_, impl chrono::TimeZone>,
    captured: &[Todo],
) -> Result<(Vec<ToolCall>, String, TodoTurnData)> {
    let mut new_ids = Vec::new();
    let mut plan_for = |todos| {
        let mut next = 0;
        todo::plan(input, todos, &mut || {
            if next == new_ids.len() {
                new_ids.push(db.new_uuid());
            }
            let id = new_ids[next];
            next += 1;
            id
        })
        .map_err(|name| Error::UnsupportedOperation(format!("Unknown To Do call {name}")))
    };
    let prepared = plan_for(captured.to_vec())?;
    let lists = input.calls.iter().any(|call| call.name == todo::LIST_TOOL);
    let unresolved_completion =
        prepared
            .calls
            .iter()
            .zip(&prepared.outcomes)
            .any(|(call, outcome)| {
                call.name == todo::COMPLETE_TOOL
                    && !matches!(outcome, todo::Outcome::Completed { .. })
            });
    let live_todos = if lists || unresolved_completion || !prepared.changes.is_empty() {
        db.todos(tx)?
    } else {
        Vec::new()
    };
    for after in prepared
        .changes
        .iter()
        .filter(|change| change.before.is_none())
        .filter_map(|change| change.after.as_ref())
    {
        let key = matching::save_key(&after.title, after.due_at_ms);
        let has_key =
            |todo: &Todo| todo.is_open() && matching::save_key(&todo.title, todo.due_at_ms) == key;
        if live_todos.iter().any(|todo| {
            has_key(todo) && !captured.iter().any(|old| old.id == todo.id && has_key(old))
        }) {
            return Err(Error::ConversationChanged);
        }
    }
    let plan = if lists || unresolved_completion {
        let live = plan_for(live_todos)?;
        if live.changes != prepared.changes
            || live.asks != prepared.asks
            || unresolved_completion && live.outcomes != prepared.outcomes
        {
            return Err(Error::ConversationChanged);
        }
        live
    } else {
        if !prepared.changes.is_empty()
            && matching::unsupported_task_change(input.user_text, &live_todos)
        {
            return Err(Error::ConversationChanged);
        }
        for before in prepared
            .changes
            .iter()
            .filter_map(|change| change.before.as_ref())
        {
            if db
                .todo(tx, before.id)?
                .is_none_or(|current| current.version != before.version)
            {
                return Err(Error::ConversationChanged);
            }
        }
        prepared
    };
    let text = plan.text(input.zone);
    let responses = plan.responses(input.zone);
    let (shown, shown_at_ms) = match plan.shown {
        Some(shown) => {
            let at = (!shown.is_empty()).then_some(input.now_ms);
            (shown, at)
        }
        None if input.shown_sure => (input.shown.to_vec(), input.shown_at_ms),
        None => (Vec::new(), None),
    };
    let mut data = TodoTurnData {
        responses,
        shown,
        shown_at_ms,
        ..Default::default()
    };
    for (change, offered) in plan.changes.into_iter().zip(plan.offered) {
        if offered {
            data.proposed.push(change);
        } else {
            if let Some(after) = &change.after {
                db.put_todo(tx, after)?;
            }
            data.changes.push(change);
        }
    }
    if !data.proposed.is_empty() && !data.changes.is_empty() {
        data.asked = plan
            .asks
            .iter()
            .enumerate()
            .filter_map(|(index, asks)| asks.then_some(index))
            .collect();
    }
    Ok((plan.calls, text, data))
}

pub(crate) fn confirm<B: Backend, T: BackendTx>(
    db: &ChatDb<B>,
    tx: &T,
    data: &mut TodoTurnData,
    now: i64,
) -> Result<bool> {
    if !offer_stands(db, tx, data)? {
        return Ok(false);
    }
    for after in data
        .proposed
        .iter()
        .filter_map(|change| change.after.as_ref())
    {
        let current = db.todo(tx, after.id)?;
        let mut todo = after.clone();
        todo.updated_at_ms = now;
        match &current {
            None => todo.created_at_ms = now,
            Some(current) => todo.version = current.version + 1,
        }
        if todo.completed_at_ms.is_some() {
            todo.completed_at_ms = Some(now);
        }
        db.put_todo(tx, &todo)?;
        data.changes.push(TodoChange {
            before: current,
            after: Some(todo),
        });
    }
    Ok(true)
}

pub(crate) fn undo<B: Backend, T: BackendTx>(
    db: &ChatDb<B>,
    tx: &T,
    data: &TodoTurnData,
    now: i64,
) -> Result<usize> {
    let mut reverted = 0;
    for change in data.changes.iter().rev() {
        let Some(current) = standing(db, tx, change)? else {
            continue;
        };
        match &change.before {
            None => db.delete_todo_row(tx, current.id)?,
            Some(before) => {
                let mut restored = before.clone();
                restored.version = current.version + 1;
                restored.updated_at_ms = now;
                db.put_todo(tx, &restored)?;
            }
        }
        reverted += 1;
    }
    Ok(reverted)
}

fn standing<B: Backend, T: BackendTx>(
    db: &ChatDb<B>,
    tx: &T,
    change: &TodoChange,
) -> Result<Option<Todo>> {
    let Some(after) = &change.after else {
        return Ok(None);
    };
    Ok(db
        .todo(tx, after.id)?
        .filter(|current| same_task(current, after)))
}

pub(crate) fn needs_save_history(calls: &[ToolCall], user_text: &str, typed_text: &str) -> bool {
    calls
        .iter()
        .filter(|call| call.name == todo::SAVE_TOOL)
        .filter_map(|call| super::plan::save_title(call.text("title")))
        .any(|title| !matching::backs_title(&title, &[user_text]))
        && !matching::asks_for_repeat(typed_text)
}

pub(crate) fn standing_saves<B: Backend, T: BackendTx>(
    db: &ChatDb<B>,
    tx: &T,
    (calls, data, at_ms): (&[ToolCall], &TodoTurnData, i64),
    zone: &impl chrono::TimeZone,
) -> Result<Vec<ToolCall>> {
    let mut saved = Vec::new();
    for change in data.changes.iter().filter(|change| change.before.is_none()) {
        if let Some(todo) = standing(db, tx, change)? {
            saved.push(matching::save_key(&todo.title, todo.due_at_ms));
        }
    }
    let now = todo::timing::local_time(at_ms, zone);
    Ok(calls
        .iter()
        .filter(|call| {
            if call.name != todo::SAVE_TOOL {
                return false;
            }
            let Some(title) = super::plan::save_title(call.text("title")) else {
                return false;
            };
            let due = call
                .text("when")
                .and_then(|when| todo::timing::parse_deadline(when, now?)?.millis(at_ms, zone));
            saved.contains(&matching::save_key(&title, due))
        })
        .cloned()
        .collect())
}

pub(crate) fn offer_stands<B: Backend, T: BackendTx>(
    db: &ChatDb<B>,
    tx: &T,
    data: &TodoTurnData,
) -> Result<bool> {
    let mut todos = None;
    for proposed in &data.proposed {
        let Some(after) = &proposed.after else {
            continue;
        };
        let unchanged = match (db.todo(tx, after.id)?, &proposed.before) {
            (None, None) => {
                let todos = match &todos {
                    Some(todos) => todos,
                    None => todos.insert(db.todos(tx)?),
                };
                !todos.iter().any(|todo| {
                    todo.created_at_ms > after.created_at_ms
                        && todo.title.eq_ignore_ascii_case(&after.title)
                })
            }
            (Some(current), Some(before)) => same_task(&current, before),
            _ => false,
        };
        if !unchanged {
            return Ok(false);
        }
    }
    Ok(true)
}

pub(crate) fn changes_stand<B: Backend, T: BackendTx>(
    db: &ChatDb<B>,
    tx: &T,
    data: &TodoTurnData,
) -> Result<bool> {
    for change in &data.changes {
        if standing(db, tx, change)?.is_some() {
            return Ok(true);
        }
    }
    Ok(false)
}
