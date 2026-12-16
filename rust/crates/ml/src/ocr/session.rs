use crate::error::MlResult;
use crate::inference::{
    ActiveSession, ExecutionMode, GpuOptions, InferenceSession, ProviderUsage, SessionRunResult,
};

#[derive(Clone, Copy)]
pub(super) enum OcrModel {
    Detection,
    Classification,
    Recognition,
}

pub(super) struct OcrSession {
    session: InferenceSession,
}

impl OcrSession {
    pub(super) fn new(model_path: &str, model: OcrModel) -> Self {
        let namespace = match model {
            OcrModel::Detection => "ocr-detection-fixed-v1",
            OcrModel::Classification => "ocr-classification-fixed-v1",
            OcrModel::Recognition => "ocr-recognition-fixed-v1",
        };
        let options = GpuOptions {
            subgraphs: !matches!(model, OcrModel::Classification),
            #[cfg(any(target_os = "android", target_os = "linux", target_os = "windows"))]
            prefer_nhwc: matches!(model, OcrModel::Detection),
            ..GpuOptions::default()
        };
        let execution = if cfg!(target_os = "android") {
            ExecutionMode::CpuOnly
        } else {
            ExecutionMode::GpuPreferred
        };
        Self {
            session: InferenceSession::new(model_path, namespace, execution)
                .with_gpu_options(options)
                .with_unvalidated_acceleration(),
        }
    }

    pub(super) fn load(&mut self) -> MlResult<()> {
        self.session.load()
    }

    pub(super) fn unload(&mut self) {
        self.session.unload();
    }

    pub(super) fn run<T>(
        &mut self,
        operation: impl FnMut(&mut ActiveSession<'_>) -> SessionRunResult<T>,
    ) -> MlResult<(T, ProviderUsage)> {
        self.session.run(operation)
    }
}
