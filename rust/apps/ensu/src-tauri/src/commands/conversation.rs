use std::collections::HashMap;
use std::sync::{
    Arc, Mutex, MutexGuard,
    atomic::{AtomicU64, Ordering},
};

use super::{
    chat_db::{ChatDbState, FinishedReplyDto},
    common::ApiError,
};
use ente_ensu::{
    conversation::{
        self, ContextEffects, LocalTimeZone, PreparationDbOperation, PrepareError, SummaryProgress,
        Turn, TurnHost, TurnRequest,
    },
    db::{ChatDb, SqliteBackend, chat::ConversationSnapshot},
};
use serde::{Deserialize, Serialize};
use tauri::{AppHandle, Emitter, Manager, State as TauriState, WebviewWindow, async_runtime};
use uuid::Uuid;

type Database = ChatDb<SqliteBackend>;

#[derive(Default)]
pub struct State {
    slots: Mutex<Slots>,
}

struct Slots<T = Arc<Slot>> {
    by_window: HashMap<String, (String, T)>,
}

impl<T> Default for Slots<T> {
    fn default() -> Self {
        Self {
            by_window: HashMap::new(),
        }
    }
}

struct Slot {
    snapshot: ConversationSnapshot,
    db: Arc<Database>,
    turn: Arc<Turn>,
    model_epoch: u64,
    cancel_epoch: u64,
}

impl<T> Slots<T> {
    fn get(&self, window: &str, token: &str) -> Option<&T> {
        let (current, slot) = self.by_window.get(window)?;
        (current == token).then_some(slot)
    }

    fn insert(&mut self, window: &str, token: String, slot: T) -> Result<(), ApiError> {
        if self.by_window.len() >= 8 && !self.by_window.contains_key(window) {
            return Err(error("Too many active chat windows"));
        }
        self.by_window.insert(window.to_owned(), (token, slot));
        Ok(())
    }

    fn complete<R>(
        &mut self,
        window: &str,
        token: &str,
        finished: Result<R, ApiError>,
    ) -> Result<R, ApiError> {
        let finished = finished?;
        if self.get(window, token).is_some() {
            self.by_window.remove(window);
        }
        Ok(finished)
    }
}

impl Slots {
    fn validate(
        &self,
        window: &str,
        token: &str,
        model_epoch: u64,
        cancel_epoch: u64,
        active: Result<Arc<Database>, ApiError>,
    ) -> Result<Arc<Turn>, ApiError> {
        let slot = self
            .get(window, token)
            .filter(|slot| slot.model_epoch == model_epoch && slot.cancel_epoch == cancel_epoch)
            .ok_or_else(|| error("Conversation or model changed; retry the reply"))?;
        if !slot
            .db
            .conversation_snapshot_matches(&slot.snapshot)
            .map_err(ApiError::from)?
        {
            return Err(error("Conversation changed; retry the reply"));
        }
        slot.check_database(&active?)?;
        Ok(slot.turn.clone())
    }

    fn answer(
        &self,
        window: &str,
        token: &str,
        active: Result<Arc<Database>, ApiError>,
    ) -> Result<Arc<Slot>, ApiError> {
        let slot = self
            .get(window, token)
            .ok_or_else(|| error("Conversation preparation has expired; retry the reply"))?;
        slot.check_database(&active?)?;
        Ok(slot.clone())
    }
}

impl Slot {
    fn check_database(&self, active: &Arc<Database>) -> Result<(), ApiError> {
        if !Arc::ptr_eq(&self.db, active) {
            return Err(error("Conversation database changed; retry the reply"));
        }
        Ok(())
    }
}

impl State {
    fn slots(&self) -> Result<MutexGuard<'_, Slots>, ApiError> {
        self.slots
            .lock()
            .map_err(|_| error("Preparation state is unavailable"))
    }

    pub(crate) fn validate_turn(
        &self,
        app: &AppHandle,
        window: &str,
        token: &str,
        model_epoch: u64,
        cancel_epoch: u64,
    ) -> Result<Arc<Turn>, ApiError> {
        self.slots()?.validate(
            window,
            token,
            model_epoch,
            cancel_epoch,
            app.state::<ChatDbState>().database(),
        )
    }
}

pub(crate) fn clear_for_window(app: &AppHandle, window: &str) {
    if let Some(state) = app.try_state::<State>()
        && let Ok(mut slots) = state.slots()
    {
        slots.by_window.remove(window);
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Request {
    session_uuid: Uuid,
    path: Vec<Uuid>,
    system: String,
    current: String,
    expected_user_text: String,
    history_query: Option<String>,
    grounding_candidates: Option<conversation::GroundingCandidates>,
    preparation_token: String,
    cancellation_epoch: u64,
    resolution_token: Option<String>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Response {
    preparation_token: String,
}

fn error(message: impl Into<String>) -> ApiError {
    ApiError::new("conversation", message)
}
fn preparation_error(cause: PrepareError) -> ApiError {
    match cause {
        PrepareError::Cancelled => ApiError::new("cancelled", cause.to_string()),
        _ => error(cause.to_string()),
    }
}

struct DesktopHost<'a> {
    app: &'a AppHandle,
    window: &'a WebviewWindow,
    token: &'a str,
    db: &'a Arc<ChatDb<SqliteBackend>>,
    epoch: &'a AtomicU64,
    expected_epoch: u64,
}

impl DesktopHost<'_> {
    fn epoch_cancelled(&self) -> bool {
        self.epoch.load(Ordering::Relaxed) != self.expected_epoch
    }
}

impl TurnHost for DesktopHost<'_> {
    fn cancelled(&self) -> bool {
        self.epoch_cancelled()
            || !self
                .app
                .state::<ChatDbState>()
                .database()
                .is_ok_and(|active| Arc::ptr_eq(&active, self.db))
    }

    fn progress(&self, progress: SummaryProgress) {
        if progress == SummaryProgress::Started {
            let _ = self.window.emit(
                "conversation-progress",
                serde_json::json!({"preparationToken": self.token}),
            );
        }
    }

    fn summary_cancelled(&self, progress: SummaryProgress) -> bool {
        progress == SummaryProgress::Text && self.epoch_cancelled()
    }

    fn database_error(
        &self,
        operation: PreparationDbOperation,
        _: ente_ensu::db::Error,
    ) -> PrepareError {
        PrepareError::Backend(
            match operation {
                PreparationDbOperation::Validate => "History validation failed",
                PreparationDbOperation::Checkpoint => {
                    "Unable to save conversation memory; retry after checking available storage"
                }
            }
            .into(),
        )
    }
}

#[tauri::command]
pub async fn conversation_prepare(
    app: AppHandle,
    window: WebviewWindow,
    state: TauriState<'_, State>,
    llm_state: TauriState<'_, super::llm::State>,
    db_state: TauriState<'_, ChatDbState>,
    mut input: Request,
) -> Result<Response, ApiError> {
    if Uuid::parse_str(&input.preparation_token).is_err()
        || input.path.is_empty()
        || input.path.len() > conversation::MAX_HISTORY_MESSAGES
    {
        return Err(error("Invalid preparation request"));
    }
    let _lifecycle = llm_state.lifecycle().lock().await;
    let (context, grounding_cache) = llm_state.conversation_context()?;
    let db = db_state.database()?;
    let epoch = llm_state.retrieval_epoch();
    let expected_epoch = epoch.load(Ordering::Relaxed);
    if input.cancellation_epoch != expected_epoch {
        return Err(ApiError::new(
            "cancelled",
            "Conversation preparation was cancelled",
        ));
    }
    let model_epoch = llm_state.model_state_epoch();
    state.slots()?.by_window.remove(window.label());
    let work_window = window.clone();
    let (token, slot) = async_runtime::spawn_blocking(move || -> Result<_, ApiError> {
        let mut snapshot = db
            .conversation_snapshot(input.session_uuid, &input.path)
            .map_err(ApiError::from)?;
        if let Some(token) = &input.resolution_token {
            let selection = app.state::<super::followup::State>().take_selection(
                work_window.label(),
                token,
                &db,
                &snapshot,
            )?;
            input.history_query = Some(selection.question);
            input.grounding_candidates = Some(selection.candidates);
        }
        let candidates = match input.grounding_candidates.take() {
            Some(candidates) => candidates,
            None => conversation::GroundingCandidates::new(vec![], vec![], conversation::MAX_GROUNDING_BYTES)
                .map_err(preparation_error)?,
        };
        candidates.validate().map_err(|e| error(e.to_string()))?;
        let request = TurnRequest {
            session: input.session_uuid,
            expected_user_text: input.expected_user_text,
            system: input.system,
            current: input.current,
            history_query: input.history_query,
            context: context.context_size() as usize,
            output: None,
            candidates,
        };
        let draft = Turn::begin(&db, &snapshot, request, &LocalTimeZone).map_err(ApiError::from)?;
        let host = DesktopHost {
            app: &app,
            window: &work_window,
            token: &input.preparation_token,
            db: &db,
            epoch: &epoch,
            expected_epoch,
        };
        let mut effects = ContextEffects::new(&context, &db, &mut snapshot, host);
        let turn = draft.prepare(Some(grounding_cache), &mut effects).map_err(preparation_error)?;
        let budget = turn.budget();
        let grounding = turn.grounding();
        crate::logging::log("Conversation", format!(
            "generation budget context={} output={} input={} source_repacked={} evidence_tokens={}",
            budget.context, budget.output, budget.input, grounding.repacked, grounding.evidence_tokens,
        ));
        Ok((
            input.preparation_token,
            Slot {
                snapshot,
                db,
                turn: Arc::new(turn),
                model_epoch,
                cancel_epoch: expected_epoch,
            },
        ))
    })
    .await
    .map_err(|_| error("Conversation preparation failed"))??;
    state
        .slots()?
        .insert(window.label(), token.clone(), Arc::new(slot))?;
    Ok(Response {
        preparation_token: token,
    })
}

#[tauri::command]
pub fn conversation_stop(
    window: WebviewWindow,
    state: TauriState<'_, State>,
    preparation_token: String,
) -> Result<(), ApiError> {
    let slot = state
        .slots()?
        .get(window.label(), &preparation_token)
        .cloned();
    if let Some(slot) = slot {
        slot.turn.stop();
    }
    Ok(())
}

#[tauri::command]
pub async fn conversation_finish(
    window: WebviewWindow,
    state: TauriState<'_, State>,
    db_state: TauriState<'_, ChatDbState>,
    preparation_token: String,
    stopped: bool,
) -> Result<Option<FinishedReplyDto>, ApiError> {
    let answer = state
        .slots()?
        .answer(window.label(), &preparation_token, db_state.database())?;
    let finished = async_runtime::spawn_blocking(move || {
        answer
            .turn
            .finish(&answer.db, &answer.snapshot, stopped, &LocalTimeZone)
            .map_err(ApiError::from)
    })
    .await
    .map_err(|_| error("Conversation finish failed"))?;
    state
        .slots()?
        .complete(window.label(), &preparation_token, finished)
        .map(|finished| finished.map(FinishedReplyDto::from))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn stale_tokens_cannot_select_or_remove_a_replacement_turn() {
        let mut slots = Slots::default();
        slots.insert("chat", "old".into(), 1).unwrap();
        slots.insert("chat", "current".into(), 2).unwrap();
        assert!(slots.get("chat", "old").is_none());
        assert!(slots.get("other window", "current").is_none());
        slots.complete("chat", "old", Ok(())).unwrap();
        assert_eq!(slots.get("chat", "current"), Some(&2));
    }

    #[test]
    fn a_failed_finish_leaves_the_slot_available_for_retry() {
        let mut slots = Slots::default();
        slots.insert("chat", "current".into(), ()).unwrap();
        let failed = slots.complete("chat", "current", Err::<(), _>(error("save failed")));
        assert_eq!(failed.unwrap_err().message, "save failed");
        assert!(slots.get("chat", "current").is_some());
        slots.complete("chat", "current", Ok(())).unwrap();
        assert!(slots.get("chat", "current").is_none());
    }
}
