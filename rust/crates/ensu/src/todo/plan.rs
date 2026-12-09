use chrono::{NaiveDateTime, TimeZone};
use uuid::Uuid;

use super::intent::{Intent, PositionEvidence, Target};
use super::{
    COMPLETE_TOOL, LIST_LIMIT, LIST_TOOL, MAX_TITLE_CHARS, SAVE_TOOL, Todo, TodoChange, matching,
    refine, timing, wording,
};
use crate::llm::ToolCall;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SavedDeadline {
    NotGiven,
    Given,
    DefaultTime(NaiveDateTime),
    Unreadable(String),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Outcome {
    Saved { todo: Todo, deadline: SavedDeadline },
    Duplicate { title: String },
    AlreadySaved { title: String },
    PastReport,
    OtherPersonsTask,
    Untitled,
    Listed { tasks: Vec<Todo>, total: usize },
    NothingListed,
    NotInList { number: i64 },
    NamesAnother,
    NotFound { task: String },
    Unspecified,
    UnsupportedChange,
    AlreadyDone { title: String },
    Completed { title: String },
    Ambiguous { tasks: Vec<Todo> },
}

impl Outcome {
    pub fn shown(&self) -> Vec<Uuid> {
        match self {
            Self::Listed { tasks, .. } | Self::Ambiguous { tasks } => {
                tasks.iter().map(|todo| todo.id).collect()
            }
            _ => Vec::new(),
        }
    }
}

pub struct Plan {
    pub calls: Vec<ToolCall>,
    pub changes: Vec<TodoChange>,
    pub shown: Option<Vec<Uuid>>,
    pub outcomes: Vec<Outcome>,
    pub asks: Vec<bool>,
    pub offered: Vec<bool>,
}

impl Plan {
    pub fn text(&self, zone: &impl TimeZone) -> String {
        wording::reply(&self.outcomes, &self.asks, zone)
    }

    pub fn responses(&self, zone: &impl TimeZone) -> Vec<String> {
        self.outcomes
            .iter()
            .zip(&self.asks)
            .map(|(outcome, &asks)| wording::sentence(outcome, asks, zone))
            .collect()
    }
}

struct Step {
    outcome: Outcome,
    change: Option<TodoChange>,
    unsure: bool,
}

impl From<Outcome> for Step {
    fn from(outcome: Outcome) -> Self {
        Self {
            outcome,
            change: None,
            unsure: false,
        }
    }
}

pub struct PlanInput<'a, Z> {
    pub calls: &'a [ToolCall],
    pub user_text: &'a str,
    pub typed_text: &'a str,
    pub standing_saves: &'a [ToolCall],
    pub shown: &'a [Uuid],
    pub shown_sure: bool,
    pub shown_at_ms: Option<i64>,
    pub now_ms: i64,
    pub zone: &'a Z,
    pub call_probability: Option<f32>,
}

pub fn plan(
    input: &PlanInput<'_, impl TimeZone>,
    mut todos: Vec<Todo>,
    new_id: &mut dyn FnMut() -> Uuid,
) -> Result<Plan, String> {
    let mut unique: Vec<&ToolCall> = Vec::with_capacity(input.calls.len());
    let mut since_list = 0;
    let repeat = matching::asks_for_repeat(input.typed_text);
    for call in input.calls {
        if call.name == LIST_TOOL {
            since_list = unique.len() + 1;
        } else if call.name == COMPLETE_TOOL && unique[since_list..].contains(&call)
            || call.name == SAVE_TOOL && !repeat && unique.contains(&call)
        {
            continue;
        }
        unique.push(call);
    }
    let places = refine::places(&unique);
    let unsupported = matching::unsupported_task_change(input.user_text, &todos);
    let now = timing::local_time(input.now_ms, input.zone);
    let references = refine::references(
        &unique,
        input.user_text,
        todos
            .iter()
            .filter(|todo| todo.is_open())
            .map(|todo| todo.title.as_str()),
    );
    let mut plan = Plan {
        calls: Vec::with_capacity(unique.len()),
        changes: Vec::new(),
        shown: None,
        outcomes: Vec::with_capacity(unique.len()),
        asks: Vec::with_capacity(unique.len()),
        offered: Vec::new(),
    };
    let mut outcome_changes = Vec::with_capacity(unique.len());
    let mut listed: Option<Vec<Uuid>> = None;
    let initial_todo_count = todos.len();
    for (call, place) in unique.into_iter().zip(places) {
        let current = listed.as_deref().unwrap_or(input.shown);
        let numbered_title = call
            .integer("number")
            .and_then(|number| usize::try_from(number).ok()?.checked_sub(1))
            .and_then(|index| current.get(index))
            .and_then(|id| todos.iter().find(|todo| todo.id == *id))
            .map(|todo| todo.title.as_str());
        let intent =
            refine::interpret(call, &references, current.len(), numbered_title, now, place)?;
        let step = if unsupported && !matches!(intent, Intent::List { .. }) {
            Outcome::UnsupportedChange.into()
        } else {
            let mut step = step(
                &intent,
                input,
                &mut todos,
                (current, listed.is_some() || input.shown_sure),
                (&references, initial_todo_count, repeat),
                new_id,
            );
            step.unsure |= step.change.is_some() && super::needs_backing(input.call_probability);
            step
        };
        let shown = step.outcome.shown();
        let change_index = step.change.map(|change| {
            let id = change.before.as_ref().map(|before| before.id);
            let earlier = plan.changes.iter().position(|earlier| {
                id.is_some() && earlier.after.as_ref().map(|after| after.id) == id
            });
            if let Some(index) = earlier {
                plan.changes[index].after = change.after;
                plan.offered[index] |= step.unsure;
                index
            } else {
                let index = plan.changes.len();
                plan.changes.push(change);
                plan.offered.push(step.unsure);
                index
            }
        });
        outcome_changes.push(change_index);
        let lists = matches!(intent, Intent::List { .. });
        if lists || !shown.is_empty() {
            plan.shown = Some(shown.clone());
        }
        if lists {
            listed = Some(shown);
        }
        plan.calls.push(intent.to_call());
        plan.outcomes.push(step.outcome);
    }
    plan.asks.extend(
        outcome_changes
            .into_iter()
            .map(|change| change.is_some_and(|index| plan.offered[index])),
    );
    Ok(plan)
}

fn step(
    intent: &Intent,
    input: &PlanInput<'_, impl TimeZone>,
    todos: &mut Vec<Todo>,
    (shown, shown_sure): (&[Uuid], bool),
    (references, initial_todo_count, repeat): (&refine::References<'_>, usize, bool),
    new_id: &mut dyn FnMut() -> Uuid,
) -> Step {
    let PlanInput {
        user_text,
        now_ms,
        zone,
        ..
    } = *input;
    match intent {
        Intent::Save { title, when } => {
            if let Some(veto) = matching::save_veto(user_text) {
                return match veto {
                    matching::SaveVeto::PastReport => Outcome::PastReport,
                    matching::SaveVeto::OtherPersonsTask => Outcome::OtherPersonsTask,
                }
                .into();
            }
            let Some(title) = save_title(title.as_deref()) else {
                return Outcome::Untitled.into();
            };
            let (due, deadline) = match when {
                None => (None, SavedDeadline::NotGiven),
                Some(when) => {
                    let resolved = when
                        .deadline
                        .and_then(|deadline| Some((deadline.millis(now_ms, zone)?, deadline)));
                    match resolved {
                        Some((due, deadline)) if deadline.default_time => {
                            (Some(due), SavedDeadline::DefaultTime(deadline.at))
                        }
                        Some((due, _)) => (Some(due), SavedDeadline::Given),
                        None => (None, SavedDeadline::Unreadable(when.quote.clone())),
                    }
                }
            };
            let backed = matching::backs_title(&title, &[user_text]);
            if !repeat && !backed && input.standing_saves.contains(&intent.to_call()) {
                return Outcome::AlreadySaved { title }.into();
            }
            let key = matching::save_key(&title, due);
            let duplicate = (!repeat)
                .then(|| {
                    todos.iter().rposition(|todo| {
                        todo.is_open() && matching::save_key(&todo.title, todo.due_at_ms) == key
                    })
                })
                .flatten();
            if duplicate.is_some_and(|index| index >= initial_todo_count) {
                return Outcome::AlreadySaved { title }.into();
            }
            let unsure = duplicate.is_some()
                || !backed
                || matching::fragment_of_named_task(
                    &title,
                    user_text,
                    &todos[..initial_todo_count],
                );
            let todo = Todo::new(new_id(), title, due, now_ms);
            todos.push(todo.clone());
            let outcome = if duplicate.is_some() {
                Outcome::Duplicate {
                    title: todo.title.clone(),
                }
            } else {
                Outcome::Saved {
                    todo: todo.clone(),
                    deadline,
                }
            };
            Step {
                change: Some(TodoChange {
                    before: None,
                    after: Some(todo),
                }),
                outcome,
                unsure,
            }
        }
        Intent::List { filter, query } => {
            let filter = filter.unwrap_or(super::ListFilter::Open);
            let selected = super::select_tasks(todos, filter, query.as_deref(), now_ms, zone);
            if selected.is_empty() {
                return Outcome::NothingListed.into();
            }
            Outcome::Listed {
                total: selected.len(),
                tasks: selected.into_iter().take(LIST_LIMIT).cloned().collect(),
            }
            .into()
        }
        Intent::Complete {
            target,
            sure,
            position,
        } => {
            let found = if let Target::Position(number) = *target {
                let id = usize::try_from(number)
                    .ok()
                    .and_then(|n| n.checked_sub(1))
                    .and_then(|i| shown.get(i));
                match id.and_then(|id| todos.iter().find(|todo| todo.id == *id)) {
                    Some(todo) => vec![todo.clone()],
                    None => return Outcome::NotInList { number }.into(),
                }
            } else if let Target::Named(task) = target {
                if matching::names_another(task, user_text) {
                    return Outcome::NamesAnother.into();
                }
                let open: Vec<_> = todos.iter().filter(|todo| todo.is_open()).collect();
                let found: Vec<_> = super::find_tasks(&open, task)
                    .into_iter()
                    .cloned()
                    .collect();
                if found.is_empty() {
                    return Outcome::NotFound { task: task.clone() }.into();
                }
                found
            } else {
                return Outcome::Unspecified.into();
            };
            match found.as_slice() {
                [todo] if !todo.is_open() => Outcome::AlreadyDone {
                    title: todo.title.clone(),
                }
                .into(),
                [todo] => {
                    let unsure = if matches!(target, Target::Position(_)) {
                        !sure || !shown_sure
                    } else if matches!(position, PositionEvidence::Supported(number) if shown.get(number - 1) == Some(&todo.id))
                        || (shown_sure
                            && matching::names_shown_task(
                                todo,
                                todos,
                                initial_todo_count,
                                shown,
                                user_text,
                            ))
                    {
                        !shown_sure || *position == PositionEvidence::Conflicting
                    } else {
                        let (sure, mut rivals) = matching::completion_rivals(
                            todo,
                            &todos[..initial_todo_count],
                            user_text,
                            references.without_save_titles(),
                        );
                        if !rivals.is_empty() {
                            rivals.push(todo.clone());
                            super::sort_for_display(&mut rivals);
                            rivals.truncate(LIST_LIMIT);
                            return Outcome::Ambiguous { tasks: rivals }.into();
                        }
                        !sure || *position == PositionEvidence::Conflicting
                    };
                    let after = todo.changed(now_ms, |todo| todo.completed_at_ms = Some(now_ms));
                    if let Some(stored) = todos.iter_mut().find(|stored| stored.id == todo.id) {
                        *stored = after.clone();
                    }
                    Step {
                        outcome: Outcome::Completed {
                            title: todo.title.clone(),
                        },
                        change: Some(TodoChange {
                            before: Some(todo.clone()),
                            after: Some(after),
                        }),
                        unsure,
                    }
                }
                many => Outcome::Ambiguous {
                    tasks: many.iter().take(LIST_LIMIT).cloned().collect(),
                }
                .into(),
            }
        }
    }
}

pub(super) fn save_title(raw: Option<&str>) -> Option<String> {
    raw.and_then(super::clean_title)
        .map(|title| title.chars().take(MAX_TITLE_CHARS).collect())
}
