use std::path::Path;

use ente_assets::{AssetStore, download::Error as DownloadError};
use ente_ml::{
    assets::{self, ModelFormat},
    error::MlError,
    indexing, types,
};
use ente_photos::ml_commit::{Indexed, IndexedFace};
use flutter_rust_bridge::{frb, spawn_blocking_with};

#[cfg(any(feature = "flutter", frb_expand))]
use crate::frb_generated::StreamSink;

#[derive(Clone, Debug)]
pub struct AnalyzeImageRequest {
    pub file_id: i64,
    pub image_path: String,
    pub run_faces: bool,
    pub run_clip: bool,
    pub run_pets: bool,
    pub assets_dir: String,
    pub use_litert: bool,
}

#[derive(Clone, Debug)]
pub enum RustMlError {
    InvalidImage { message: String },
    CorruptModel { message: String },
    ModelDownloadNetwork { message: String },
    Other { message: String },
}

#[derive(Clone, Debug)]
pub struct RustDetection {
    pub score: f32,
    pub box_xyxy: Vec<f32>,
    pub all_keypoints: Vec<Vec<f32>>,
}

#[derive(Clone, Debug)]
pub struct RustFaceResult {
    pub detection: RustDetection,
    pub blur_value: f32,
    pub embedding: Vec<f32>,
    pub face_id: String,
}

#[derive(Clone, Debug)]
pub struct RustPetFaceDetectionResult {
    pub score: f64,
    pub box_xyxy: Vec<f64>,
    // [left eye, right eye, nose], each as [x, y].
    pub keypoints: Vec<Vec<f64>>,
}

#[derive(Clone, Debug)]
pub struct RustPetAlignmentResult {
    pub center: Vec<f64>,
    pub angle: f64,
    pub crop_size: f64,
}

#[derive(Clone, Debug)]
pub struct RustPetFaceResult {
    pub detection: RustPetFaceDetectionResult,
    pub alignment: RustPetAlignmentResult,
    // 0 = dog, 1 = cat.
    pub species: u8,
    pub face_embedding: Vec<f64>,
    pub pet_face_id: String,
}

#[derive(Clone, Debug)]
pub struct RustPetBodyResult {
    pub box_xyxy: Vec<f64>,
    pub score: f64,
    // COCO class: 15 = cat, 16 = dog.
    pub coco_class: u8,
    pub pet_body_id: String,
    pub body_embedding: Vec<f64>,
}

#[frb(opaque)]
pub struct MlAnalysis {
    pub(crate) indexed: Indexed,
    pet_faces: Option<Vec<RustPetFaceResult>>,
    pet_bodies: Option<Vec<RustPetBodyResult>>,
    used_coreml: bool,
    used_webgpu: bool,
    used_litert: bool,
}

impl MlAnalysis {
    #[frb(sync)]
    pub fn faces_ran(&self) -> bool {
        self.indexed.faces.is_some()
    }

    #[frb(sync)]
    pub fn clip_ran(&self) -> bool {
        self.indexed.clip.is_some()
    }

    #[frb(sync)]
    pub fn used_coreml(&self) -> bool {
        self.used_coreml
    }

    #[frb(sync)]
    pub fn used_webgpu(&self) -> bool {
        self.used_webgpu
    }

    #[frb(sync)]
    pub fn used_litert(&self) -> bool {
        self.used_litert
    }

    #[frb(sync)]
    pub fn pet_faces(&self) -> Option<Vec<RustPetFaceResult>> {
        self.pet_faces.clone()
    }

    #[frb(sync)]
    pub fn pet_bodies(&self) -> Option<Vec<RustPetBodyResult>> {
        self.pet_bodies.clone()
    }

    #[frb(sync)]
    pub fn faces(&self) -> Option<Vec<RustFaceResult>> {
        self.indexed.faces.as_ref().map(|faces| {
            faces
                .iter()
                .map(|face| RustFaceResult {
                    detection: RustDetection {
                        score: face.score,
                        box_xyxy: face.box_xyxy.to_vec(),
                        all_keypoints: face.landmarks.iter().map(|point| point.to_vec()).collect(),
                    },
                    blur_value: face.blur,
                    embedding: face.embedding.clone(),
                    face_id: face.face_id.clone(),
                })
                .collect()
        })
    }

    #[frb(sync)]
    pub fn clip(&self) -> Option<Vec<f32>> {
        self.indexed.clip.clone()
    }
}

#[derive(Clone, Debug)]
pub struct RunClipTextRequest {
    pub text: String,
    pub assets_dir: String,
}

#[derive(Clone, Debug)]
pub enum ModelDownloadEvent {
    Progress {
        model: String,
        downloaded_bytes: u64,
        total_bytes: Option<u64>,
    },
    Failed {
        error: RustMlError,
    },
}

#[derive(Clone, Debug)]
pub struct RunClipTextResult {
    pub embedding: Vec<f64>,
}

// This setting is process-wide. WebGPU is off by default and only used on
// Android 12+. Enable it before creating the first session.
pub fn set_ml_execution_config(enable_webgpu: bool) {
    indexing::set_ml_execution_config(enable_webgpu);
}

pub async fn init_ml_runtime(
    assets_dir: String,
    run_faces: bool,
    run_clip: bool,
    run_pets: bool,
    use_litert: bool,
) -> Result<(), RustMlError> {
    configure_litert_cache(&assets_dir, use_litert);
    let store = AssetStore::new(&assets_dir);
    let paths = assets::ensure_indexing_models(
        &store,
        Path::new(&assets_dir),
        run_faces,
        run_clip,
        run_pets,
        model_format(use_litert),
    )
    .await?;
    spawn_blocking_with(move || indexing::init_ml_runtime(paths), ())
        .await
        .map_err(task_error)
}

pub fn release_ml_runtime() {
    indexing::release_ml_runtime();
}

pub fn release_clip_text_model() {
    indexing::release_clip_text_model();
}

pub async fn analyze_image_rust(req: AnalyzeImageRequest) -> Result<MlAnalysis, RustMlError> {
    configure_litert_cache(&req.assets_dir, req.use_litert);
    let store = AssetStore::new(&req.assets_dir);
    let model_paths = assets::ensure_indexing_models(
        &store,
        Path::new(&req.assets_dir),
        req.run_faces,
        req.run_clip,
        req.run_pets,
        model_format(req.use_litert),
    )
    .await?;
    let shared_req = indexing::AnalyzeImageRequest {
        file_id: req.file_id,
        source: indexing::ImageSource::Path(req.image_path),
        run_faces: req.run_faces,
        run_clip: req.run_clip,
        run_pets: req.run_pets,
        generate_face_crops: false,
        model_paths,
    };

    spawn_blocking_with(move || indexing::analyze_image(shared_req), ())
        .await
        .map_err(task_error)?
        .map(to_api_analyze_image_result)
        .map_err(RustMlError::from)
}

pub async fn run_clip_text_rust(req: RunClipTextRequest) -> Result<RunClipTextResult, RustMlError> {
    let store = AssetStore::new(&req.assets_dir);
    let paths = assets::ensure_clip_text(&store, Path::new(&req.assets_dir)).await?;
    let shared_req = indexing::RunClipTextRequest {
        text: req.text,
        model_path: paths.model.to_string_lossy().into_owned(),
        vocab_path: paths.vocab.to_string_lossy().into_owned(),
    };

    spawn_blocking_with(move || indexing::run_clip_text(shared_req), ())
        .await
        .map_err(task_error)?
        .map(|result| RunClipTextResult {
            embedding: result
                .embedding
                .into_iter()
                .map(|value| value as f64)
                .collect(),
        })
        .map_err(RustMlError::from)
}

pub fn tokenize_clip_text_rust(text: String, vocab_path: String) -> Result<Vec<i32>, String> {
    indexing::tokenize_clip_text(&text, &vocab_path).map_err(|e| e.to_string())
}

#[cfg(any(feature = "flutter", frb_expand))]
pub async fn preload_ml_models(
    assets_dir: String,
    indexing: bool,
    clip_text: bool,
    run_pets: bool,
    use_litert: bool,
    progress: StreamSink<ModelDownloadEvent>,
) {
    if let Err(error) = assets::download_mobile_models(
        &AssetStore::new(&assets_dir),
        Path::new(&assets_dir),
        indexing,
        clip_text,
        run_pets,
        model_format(use_litert),
        |update| {
            let _ = progress.add(ModelDownloadEvent::Progress {
                model: update.model.to_string(),
                downloaded_bytes: update.downloaded_bytes,
                total_bytes: update.total_bytes,
            });
        },
    )
    .await
    {
        let _ = progress.add(ModelDownloadEvent::Failed {
            error: error.into(),
        });
    }
}

#[derive(Clone, Copy, Debug)]
pub struct MlModelReadiness {
    pub indexing: bool,
    pub clip_text: bool,
}

pub fn ml_model_readiness(
    assets_dir: String,
    run_pets: bool,
    use_litert: bool,
) -> MlModelReadiness {
    let readiness = assets::mobile_model_readiness(
        &AssetStore::new(&assets_dir),
        run_pets,
        model_format(use_litert),
    );
    MlModelReadiness {
        indexing: readiness.indexing,
        clip_text: readiness.clip_text,
    }
}

pub fn is_clip_text_downloaded(assets_dir: String, include_vocab: bool) -> bool {
    assets::is_clip_text_available(
        &AssetStore::new(&assets_dir),
        Path::new(&assets_dir),
        include_vocab,
    )
}

fn model_format(use_litert: bool) -> ModelFormat {
    if use_litert {
        ModelFormat::LiteRt
    } else {
        ModelFormat::Onnx
    }
}

fn configure_litert_cache(assets_dir: &str, use_litert: bool) {
    if use_litert {
        indexing::set_litert_gpu_cache_dir(Path::new(assets_dir).join("litert-gpu-cache"));
    }
}

fn task_error(error: impl std::fmt::Display) -> RustMlError {
    RustMlError::Other {
        message: error.to_string(),
    }
}

impl From<MlError> for RustMlError {
    fn from(value: MlError) -> Self {
        match value {
            MlError::Decode(message)
            | MlError::UnsupportedImage(message)
            | MlError::ImageTooLarge(message)
            | MlError::Image(message) => Self::InvalidImage { message },
            MlError::CorruptModel(message) => Self::CorruptModel { message },
            MlError::InvalidRequest(message)
            | MlError::Preprocess(message)
            | MlError::Ort(message)
            | MlError::Postprocess(message)
            | MlError::Runtime(message) => Self::Other { message },
        }
    }
}

impl From<DownloadError> for RustMlError {
    fn from(error: DownloadError) -> Self {
        let message = format!("model download failed: {error}");
        if is_expected_download_error(&error) {
            Self::ModelDownloadNetwork { message }
        } else {
            Self::Other { message }
        }
    }
}

fn is_expected_download_error(error: &DownloadError) -> bool {
    match error {
        DownloadError::Network(_) | DownloadError::Http(_) => true,
        DownloadError::Target { source, .. } => is_expected_download_error(source),
        DownloadError::Fallback { single, ranged } => {
            is_expected_download_error(single) && is_expected_download_error(ranged)
        }
        _ => false,
    }
}

fn to_api_analyze_image_result(result: indexing::AnalyzeImageResult) -> MlAnalysis {
    MlAnalysis {
        indexed: Indexed {
            file_id: result.file_id,
            width: i64::from(result.decoded_image_size.width),
            height: i64::from(result.decoded_image_size.height),
            faces: result
                .faces
                .map(|faces| faces.into_iter().map(indexed_face).collect()),
            clip: result.clip.map(|clip| clip.embedding),
        },
        pet_faces: result
            .pet_faces
            .map(|faces| faces.into_iter().map(to_api_pet_face_result).collect()),
        pet_bodies: result
            .pet_bodies
            .map(|bodies| bodies.into_iter().map(to_api_pet_body_result).collect()),
        used_coreml: result.used_coreml,
        used_webgpu: result.used_webgpu,
        used_litert: result.used_litert,
    }
}

fn indexed_face(result: types::FaceResult) -> IndexedFace {
    IndexedFace {
        face_id: result.face_id,
        box_xyxy: result.detection.box_xyxy,
        landmarks: result.detection.keypoints.to_vec(),
        score: result.detection.score,
        blur: result.blur_value,
        embedding: result.embedding,
    }
}

fn to_api_pet_face_result(result: types::PetFaceResult) -> RustPetFaceResult {
    RustPetFaceResult {
        detection: RustPetFaceDetectionResult {
            score: result.detection.score as f64,
            box_xyxy: result
                .detection
                .box_xyxy
                .into_iter()
                .map(|v| v as f64)
                .collect(),
            keypoints: result
                .detection
                .keypoints
                .into_iter()
                .map(|point| point.into_iter().map(|v| v as f64).collect())
                .collect(),
        },
        alignment: RustPetAlignmentResult {
            center: result
                .alignment
                .center
                .into_iter()
                .map(|v| v as f64)
                .collect(),
            angle: result.alignment.angle as f64,
            crop_size: result.alignment.crop_size as f64,
        },
        species: result.species,
        face_embedding: result
            .face_embedding
            .into_iter()
            .map(|v| v as f64)
            .collect(),
        pet_face_id: result.pet_face_id,
    }
}

fn to_api_pet_body_result(result: types::PetBodyResult) -> RustPetBodyResult {
    RustPetBodyResult {
        box_xyxy: result
            .detection
            .box_xyxy
            .into_iter()
            .map(|v| v as f64)
            .collect(),
        score: result.detection.score as f64,
        coco_class: result.detection.coco_class,
        pet_body_id: result.pet_body_id,
        body_embedding: result
            .body_embedding
            .into_iter()
            .map(|v| v as f64)
            .collect(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn network_and_http_download_failures_keep_their_classification() {
        for error in [
            DownloadError::Network("timed out".into()),
            DownloadError::Http(503),
            DownloadError::Target {
                label: "CLIP".into(),
                source: Box::new(DownloadError::Fallback {
                    single: Box::new(DownloadError::Network("connection closed".into())),
                    ranged: Box::new(DownloadError::Http(503)),
                }),
            },
        ] {
            let expected_message = format!("model download failed: {error}");
            let RustMlError::ModelDownloadNetwork { message } = RustMlError::from(error) else {
                panic!("expected a network download failure");
            };
            assert_eq!(message, expected_message);
        }
    }

    #[test]
    fn non_network_download_failures_remain_reportable() {
        for error in [
            DownloadError::Validation("checksum mismatch".into()),
            DownloadError::StorageFull,
            DownloadError::Io(std::io::Error::other("cannot import model")),
            DownloadError::Protocol("invalid range".into()),
            DownloadError::SizeMismatch {
                expected: 10,
                actual: 5,
            },
            DownloadError::InvalidTarget("invalid asset".into()),
            DownloadError::Cancelled,
        ] {
            let error = DownloadError::Target {
                label: "CLIP".into(),
                source: Box::new(error),
            };
            assert!(matches!(
                RustMlError::from(error),
                RustMlError::Other { .. }
            ));
        }
    }

    #[test]
    fn mixed_fallback_failures_remain_reportable() {
        for (single, ranged) in [
            (
                DownloadError::Validation("checksum mismatch".into()),
                DownloadError::Network("timed out".into()),
            ),
            (
                DownloadError::Network("timed out".into()),
                DownloadError::Protocol("invalid range".into()),
            ),
        ] {
            let error = DownloadError::Fallback {
                single: Box::new(single),
                ranged: Box::new(ranged),
            };
            assert!(matches!(
                RustMlError::from(error),
                RustMlError::Other { .. }
            ));
        }
    }

    #[test]
    fn native_runtime_and_inference_errors_remain_reportable() {
        for error in [
            MlError::Runtime("worker failed".into()),
            MlError::Ort("inference failed".into()),
        ] {
            assert!(matches!(
                RustMlError::from(error),
                RustMlError::Other { .. }
            ));
        }
        assert!(matches!(
            task_error("worker panicked"),
            RustMlError::Other { .. }
        ));
    }
}
