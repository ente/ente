use crate::{
    db::{self, Backend, ChatDb, chat::ConversationSnapshot},
    llm::{
        self, ChatMessage, ChatRequest, EventSink, FinishReason, GenerationEvent,
        GenerationSummary, JobId, ToolRequest,
    },
};

use super::{ConversationState, Effects, PrepareError, summary_request};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SummaryProgress {
    Started,
    Prompt,
    Text,
}

#[derive(Debug, Clone, Copy)]
pub enum PreparationDbOperation {
    Validate,
    Checkpoint,
}

pub trait TurnHost {
    fn cancelled(&self) -> bool;
    fn progress(&self, progress: SummaryProgress);

    fn prefer_large_summary_chunks(&self) -> bool {
        false
    }

    fn summary_cancelled(&self, _: SummaryProgress) -> bool {
        self.cancelled()
    }

    fn summary_job(&self, _: JobId) {}

    fn check_current_before_summary_error(&self) -> bool {
        false
    }

    fn database_error(&self, _: PreparationDbOperation, error: db::Error) -> PrepareError {
        PrepareError::Backend(error.to_string())
    }
}

trait SummaryModel {
    fn supports_partial_prompt_reuse(&self) -> bool;
    fn supports_tools(&self) -> bool;
    fn measure(&self, request: &ChatRequest) -> Result<usize, llm::Error>;
    fn generate(
        &self,
        request: ChatRequest,
        sink: &mut dyn EventSink,
    ) -> Result<GenerationSummary, llm::Error>;
}

impl SummaryModel for llm::Context {
    fn supports_partial_prompt_reuse(&self) -> bool {
        self.supports_partial_prompt_reuse()
    }

    fn supports_tools(&self) -> bool {
        self.supports_tools()
    }

    fn measure(&self, request: &ChatRequest) -> Result<usize, llm::Error> {
        self.measure_text_chat_prompt(request)
    }

    fn generate(
        &self,
        request: ChatRequest,
        sink: &mut dyn EventSink,
    ) -> Result<GenerationSummary, llm::Error> {
        self.generate_chat_stream(request, sink)
    }
}

pub struct ContextEffects<'a, B: Backend, H: TurnHost> {
    model: &'a dyn SummaryModel,
    db: &'a ChatDb<B>,
    snapshot: &'a mut ConversationSnapshot,
    host: H,
}

impl<'a, B: Backend, H: TurnHost> ContextEffects<'a, B, H> {
    pub fn new(
        model: &'a llm::Context,
        db: &'a ChatDb<B>,
        snapshot: &'a mut ConversationSnapshot,
        host: H,
    ) -> Self {
        Self {
            model,
            db,
            snapshot,
            host,
        }
    }

    fn summary_event(&self, job_id: JobId, progress: SummaryProgress, report: bool) {
        self.host.summary_job(job_id);
        if job_id > 0 && self.host.summary_cancelled(progress) {
            llm::cancel(job_id);
        }
        if report {
            self.host.progress(progress);
        }
    }
}

impl<B: Backend, H: TurnHost> Effects for ContextEffects<'_, B, H> {
    fn supports_partial_prompt_reuse(&self) -> bool {
        self.model.supports_partial_prompt_reuse()
    }

    fn supports_tools(&self) -> bool {
        self.model.supports_tools()
    }

    fn prefer_large_summary_chunks(&self) -> bool {
        self.host.prefer_large_summary_chunks()
    }

    fn check_current(&mut self) -> Result<(), PrepareError> {
        self.check_cancelled()?;
        if !self
            .db
            .conversation_snapshot_matches(self.snapshot)
            .map_err(|error| {
                self.host
                    .database_error(PreparationDbOperation::Validate, error)
            })?
        {
            return Err(PrepareError::Stale);
        }
        Ok(())
    }

    fn check_cancelled(&mut self) -> Result<(), PrepareError> {
        if self.host.cancelled() {
            return Err(PrepareError::Cancelled);
        }
        Ok(())
    }

    fn measure(
        &mut self,
        messages: &[ChatMessage],
        tools: Option<&ToolRequest>,
    ) -> Result<usize, PrepareError> {
        self.model
            .measure(&ChatRequest {
                messages: messages.to_vec(),
                tools: tools.cloned(),
                ..Default::default()
            })
            .map_err(|error| PrepareError::Backend(error.to_string()))
    }

    fn summarize(
        &mut self,
        messages: Vec<ChatMessage>,
        output: usize,
    ) -> Result<(String, FinishReason), PrepareError> {
        self.check_current()?;
        self.host.progress(SummaryProgress::Started);
        if self.host.summary_cancelled(SummaryProgress::Started) {
            return Err(PrepareError::Cancelled);
        }
        let prompt_tokens = self.measure(&messages, None)?;
        let request = summary_request(messages, output, prompt_tokens)?;
        let mut text = String::new();
        let result = self.model.generate(request, &mut |event| match event {
            GenerationEvent::PromptProgress { job_id, .. } => {
                self.summary_event(job_id, SummaryProgress::Prompt, true);
            }
            GenerationEvent::Text {
                job_id,
                text: delta,
                ..
            } => {
                let progress = SummaryProgress::Text;
                self.summary_event(job_id, progress, !delta.is_empty());
                if !self.host.summary_cancelled(progress) {
                    text.push_str(&delta);
                }
            }
            GenerationEvent::Done { .. } => {}
        });
        self.host.summary_job(0);
        let check_before_error = self.host.check_current_before_summary_error();
        if check_before_error {
            self.check_current()?;
        }
        let summary = result.map_err(|error| match error {
            llm::Error::Cancelled => PrepareError::Cancelled,
            error => PrepareError::Backend(error.to_string()),
        })?;
        if !check_before_error {
            self.check_current()?;
        }
        Ok((text, summary.finish_reason))
    }

    fn checkpoint(&mut self, state: &ConversationState) -> Result<(), PrepareError> {
        self.check_current()?;
        if !self
            .db
            .replace_conversation_state(self.snapshot, Some(state.clone()))
            .map_err(|error| {
                self.host
                    .database_error(PreparationDbOperation::Checkpoint, error)
            })?
        {
            return Err(PrepareError::Stale);
        }
        Ok(())
    }
}

#[cfg(all(test, feature = "sqlite"))]
mod tests {
    use std::cell::{Cell, RefCell};

    use crate::tools::test_support::{Chat, db};

    use super::*;

    struct Model<'a> {
        cancelled: &'a Cell<bool>,
        fail: bool,
    }

    impl SummaryModel for Model<'_> {
        fn supports_partial_prompt_reuse(&self) -> bool {
            false
        }

        fn supports_tools(&self) -> bool {
            true
        }

        fn measure(&self, _: &ChatRequest) -> Result<usize, llm::Error> {
            Ok(32)
        }

        fn generate(
            &self,
            _: ChatRequest,
            sink: &mut dyn EventSink,
        ) -> Result<GenerationSummary, llm::Error> {
            sink.add(GenerationEvent::PromptProgress {
                job_id: 10,
                processed_tokens: 32,
                total_tokens: 32,
            });
            sink.add(GenerationEvent::Text {
                job_id: 10,
                text: "Summary".into(),
                token_id: None,
            });
            if self.fail {
                self.cancelled.set(true);
                return Err(llm::Error::InvalidInput("Summary failed".into()));
            }
            Ok(GenerationSummary {
                job_id: 10,
                prompt_tokens: Some(32),
                generated_tokens: Some(1),
                total_time_ms: None,
                finish_reason: FinishReason::Eog,
                tools: None,
            })
        }
    }

    struct Host<'a> {
        cancelled: &'a Cell<bool>,
        mobile: bool,
        progress: RefCell<Vec<SummaryProgress>>,
        jobs: RefCell<Vec<JobId>>,
    }

    impl TurnHost for Host<'_> {
        fn cancelled(&self) -> bool {
            self.cancelled.get()
        }

        fn progress(&self, progress: SummaryProgress) {
            if self.mobile || progress == SummaryProgress::Started {
                self.progress.borrow_mut().push(progress);
            }
        }

        fn summary_job(&self, job_id: JobId) {
            if self.mobile {
                self.jobs.borrow_mut().push(job_id);
            }
        }

        fn check_current_before_summary_error(&self) -> bool {
            self.mobile
        }
    }

    #[test]
    fn summary_keeps_each_shells_progress_and_error_precedence() {
        for mobile in [false, true] {
            for fail in [false, true] {
                let db = db();
                let mut chat = Chat::new(&db);
                chat.user("Please summarize.");
                let mut snapshot = chat.snapshot();
                let cancelled = Cell::new(false);
                let mut effects = ContextEffects {
                    model: &Model {
                        cancelled: &cancelled,
                        fail,
                    },
                    db: &db,
                    snapshot: &mut snapshot,
                    host: Host {
                        cancelled: &cancelled,
                        mobile,
                        progress: RefCell::default(),
                        jobs: RefCell::default(),
                    },
                };

                let result =
                    effects.summarize(vec![ChatMessage::new("user", "Earlier turns")], 128);
                match (mobile, fail) {
                    (true, true) => assert!(matches!(result, Err(PrepareError::Cancelled))),
                    (false, true) => assert!(matches!(
                        result, Err(PrepareError::Backend(detail)) if detail == "Summary failed"
                    )),
                    (_, false) => {
                        assert_eq!(result.unwrap(), ("Summary".into(), FinishReason::Eog))
                    }
                }
                let progress = effects.host.progress.into_inner();
                let jobs = effects.host.jobs.into_inner();
                if mobile {
                    assert_eq!(
                        progress,
                        [
                            SummaryProgress::Started,
                            SummaryProgress::Prompt,
                            SummaryProgress::Text
                        ]
                    );
                    assert_eq!(jobs, [10, 10, 0]);
                } else {
                    assert_eq!(progress, [SummaryProgress::Started]);
                    assert!(jobs.is_empty());
                }
            }
        }
    }
}
