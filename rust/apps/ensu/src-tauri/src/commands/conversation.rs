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
        self, ContextEffects, Effects, FinishedTurn, GroundingCache, LocalTimeZone,
        PreparationDbOperation, PrepareError, SummaryProgress, TimeZone, Turn, TurnHost,
        TurnRequest,
    },
    db::{ChatDb, SqliteBackend, chat::ConversationSnapshot},
    llm,
};
use serde::{Deserialize, Serialize};
use tauri::{AppHandle, Emitter, Manager, State as TauriState, WebviewWindow, async_runtime};
use uuid::Uuid;

type Database = ChatDb<SqliteBackend>;

#[derive(Default)]
pub struct State {
    slots: Mutex<Slots>,
}

#[derive(Default)]
struct Slots {
    by_window: HashMap<String, Slot>,
}

struct Slot {
    token: String,
    snapshot: Arc<ConversationSnapshot>,
    db: Arc<Database>,
    turn: Arc<Turn>,
    model_epoch: u64,
    cancel_epoch: u64,
}

pub(crate) struct Answer {
    pub(crate) snapshot: Arc<ConversationSnapshot>,
    pub(crate) turn: Arc<Turn>,
    db: Arc<Database>,
}

impl Slots {
    fn get(&self, window: &str, token: &str) -> Option<&Slot> {
        self.by_window
            .get(window)
            .filter(|slot| slot.token == token)
    }

    fn insert(&mut self, window: &str, slot: Slot) -> Result<(), ApiError> {
        if self.by_window.len() >= 8 && !self.by_window.contains_key(window) {
            return Err(error("Too many active chat windows"));
        }
        self.by_window.insert(window.to_owned(), slot);
        Ok(())
    }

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
    ) -> Result<Answer, ApiError> {
        let slot = self
            .get(window, token)
            .ok_or_else(|| error("Conversation preparation has expired; retry the reply"))?;
        slot.check_database(&active?)?;
        Ok(Answer {
            snapshot: slot.snapshot.clone(),
            turn: slot.turn.clone(),
            db: slot.db.clone(),
        })
    }

    fn complete<T>(
        &mut self,
        window: &str,
        token: &str,
        finished: Result<T, ApiError>,
    ) -> Result<T, ApiError> {
        let finished = finished?;
        if self.get(window, token).is_some() {
            self.by_window.remove(window);
        }
        Ok(finished)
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

    pub(crate) fn validate_answer(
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

    pub(crate) fn take_answer(
        &self,
        app: &AppHandle,
        window: &str,
        token: &str,
    ) -> Result<Answer, ApiError> {
        let mut slots = self.slots()?;
        let answer = slots.answer(window, token, app.state::<ChatDbState>().database());
        slots.complete(window, token, answer)
    }

    fn stop(&self, window: &str, token: &str) -> Result<(), ApiError> {
        let turn = self
            .slots()?
            .get(window, token)
            .map(|slot| slot.turn.clone());
        if let Some(turn) = turn {
            turn.stop();
        }
        Ok(())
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
    #[serde(default)]
    max_tokens: Option<usize>,
    preparation_token: String,
    cancellation_epoch: u64,
    resolution_token: Option<String>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Response {
    preparation_token: String,
    messages: Vec<llm::ChatMessage>,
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
    let token = input.preparation_token.clone();
    let (response, slot) = async_runtime::spawn_blocking(move || -> Result<_, ApiError> {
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
            output: input.max_tokens,
            candidates,
        };
        let turn = prepare_work(
            &db,
            &mut snapshot,
            request,
            grounding_cache,
            &LocalTimeZone,
            |snapshot| {
                let host = DesktopHost {
                    app: &app,
                    window: &work_window,
                    token: &token,
                    db: &db,
                    epoch: &epoch,
                    expected_epoch,
                };
                ContextEffects::new(&context, &db, snapshot, host)
            },
        )?;
        let budget = turn.budget();
        let grounding = turn.grounding();
        crate::logging::log("Conversation", format!(
            "generation budget context={} output={} input={} source_repacked={} evidence_tokens={}",
            budget.context, budget.output, budget.input, grounding.repacked, grounding.evidence_tokens,
        ));
        Ok((
            Response {
                preparation_token: token.clone(),
                messages: turn.messages(),
            },
            Slot {
                token,
                snapshot: Arc::new(snapshot),
                db,
                turn,
                model_epoch,
                cancel_epoch: expected_epoch,
            },
        ))
    })
    .await
    .map_err(|_| error("Conversation preparation failed"))??;
    state.slots()?.insert(window.label(), slot)?;
    Ok(response)
}

fn prepare_work<'a, E: Effects>(
    db: &'a Database,
    snapshot: &'a mut ConversationSnapshot,
    request: TurnRequest,
    grounding: Arc<GroundingCache>,
    zone: &impl TimeZone,
    effects: impl FnOnce(&'a mut ConversationSnapshot) -> E,
) -> Result<Arc<Turn>, ApiError> {
    let draft = Turn::begin(db, snapshot, request, zone).map_err(ApiError::from)?;
    Ok(Arc::new(
        draft
            .prepare(Some(grounding), &mut effects(snapshot))
            .map_err(preparation_error)?,
    ))
}

fn finish_work(
    answer: Answer,
    stopped: bool,
    zone: &impl TimeZone,
) -> Result<Option<FinishedTurn>, ApiError> {
    answer
        .turn
        .finish(&answer.db, &answer.snapshot, stopped, zone)
        .map_err(ApiError::from)
}

#[tauri::command]
pub fn conversation_stop(
    window: WebviewWindow,
    state: TauriState<'_, State>,
    preparation_token: String,
) -> Result<(), ApiError> {
    state.stop(window.label(), &preparation_token)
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
    let finished =
        async_runtime::spawn_blocking(move || finish_work(answer, stopped, &LocalTimeZone))
            .await
            .map_err(|_| error("Conversation finish failed"))?;
    state
        .slots()?
        .complete(window.label(), &preparation_token, finished)
        .map(|finished| finished.map(FinishedReplyDto::from))
}

#[cfg(test)]
mod tests {
    use ente_ensu::testing::{Golden, Script, ScriptedEffects, ScriptedRunner, scripts, zone};

    use super::*;
    use crate::commands::llm::generate_work;

    fn prepared_slot(script: &Script) -> Slot {
        let (db, mut snapshot) = script.set_up().unwrap();
        let request = script.request(&snapshot);
        let turn = prepare_work(
            &db,
            &mut snapshot,
            request,
            Arc::default(),
            &zone().unwrap(),
            |_| ScriptedEffects,
        )
        .unwrap();
        Slot {
            token: "current".into(),
            snapshot: Arc::new(snapshot),
            db: Arc::new(db),
            turn,
            model_epoch: 1,
            cancel_epoch: 2,
        }
    }

    fn generate_script(
        slot: &Slot,
        script: &mut Script,
    ) -> Result<llm::GenerationSummary, llm::Error> {
        let mut runner = ScriptedRunner::new(std::mem::take(&mut script.passes));
        runner.stop = script.stop.map(|point| (slot.turn.as_ref(), point));
        let result = generate_work(
            &slot.turn,
            &mut runner,
            llm::Sampling::default(),
            &mut |_| {},
            &zone().unwrap(),
        );
        assert!(runner.is_done(), "{}", script.name);
        result
    }

    #[test]
    fn desktop_turn_contract_matches_shared_scripts() {
        for mut script in scripts() {
            let slot = prepared_slot(&script);
            let result = generate_script(&slot, &mut script);
            if script.stop.is_some() {
                assert!(
                    matches!(result, Err(llm::Error::Cancelled)),
                    "{}",
                    script.name
                );
            } else {
                result.unwrap();
            }
            let db = slot.db.clone();
            let mut slots = Slots::default();
            slots.insert("chat", slot).unwrap();
            let answer = slots.answer("chat", "current", Ok(db.clone())).unwrap();
            let finished = slots
                .complete(
                    "chat",
                    "current",
                    finish_work(answer, false, &zone().unwrap()),
                )
                .unwrap();
            assert_eq!(
                Golden::read(&db, finished.as_ref()).unwrap(),
                script.golden,
                "{}",
                script.name
            );
            assert!(slots.get("chat", "current").is_none());
        }
    }

    #[test]
    fn a_failed_finish_leaves_the_slot_available() {
        let mut script = scripts().remove(0);
        let slot = prepared_slot(&script);
        generate_script(&slot, &mut script).unwrap();
        let db = slot.db.clone();
        let session = slot.snapshot.session_uuid();
        let mut slots = Slots::default();
        slots.insert("chat", slot).unwrap();
        let answer = slots.answer("chat", "current", Ok(db.clone())).unwrap();
        db.delete_session(session).unwrap();
        let result = finish_work(answer, false, &zone().unwrap());
        assert!(slots.complete("chat", "current", result).is_err());
        assert!(slots.get("chat", "current").is_some());
    }

    #[test]
    fn a_stale_token_cannot_stop_or_remove_the_current_turn() {
        let mut script = scripts().remove(0);
        let state = State::default();
        state
            .slots()
            .unwrap()
            .insert("chat", prepared_slot(&script))
            .unwrap();
        state.stop("chat", "stale").unwrap();
        let mut slots = state.slots().unwrap();
        slots.complete("chat", "stale", Ok(())).unwrap();
        generate_script(slots.get("chat", "current").unwrap(), &mut script).unwrap();
    }
}
