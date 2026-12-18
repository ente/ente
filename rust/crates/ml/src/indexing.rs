use std::{
    path::PathBuf,
    sync::{Mutex, MutexGuard, PoisonError},
};

use crate::{
    background_priority::{BackgroundPool, run_at_background_priority},
    clip::{
        ClipImageInput, prepare_clip_image_input, run_clip_image, run_clip_text_query,
        tokenize_clip_text as tokenize_clip_text_impl,
    },
    decode::{self, decode_image_reusing},
    diagnostics::{AnalysisContext, AnalysisOperation, AnalysisStage, log_public_ml_error},
    error::{MlError, MlResult},
    face::{
        run_face_alignment, run_face_alignment_in_parallel, run_face_detection, run_face_embedding,
        thumbnail::{FaceBox, generate_face_thumbnails},
    },
    inference::{self, EngineKind},
    models::{self, Model, ModelPaths},
    pet::{
        run_pet_body_detection, run_pet_body_embedding, run_pet_face_alignment,
        run_pet_face_detection, run_pet_face_embedding,
    },
    preprocess::{self, TensorLayout, YoloInput},
    runtime::{self, MlRuntimeView},
    types::{
        self, ClipResult, DecodedImage, Dimensions, FaceDetection, FaceResult, PetBodyResult,
        PetFaceResult,
    },
};
use ente_image::{BoundedDecodeOptions, BoundedDecodedImage};

static DECODE_STAGE: Mutex<()> = Mutex::new(());
static INFERENCE_STAGE: Mutex<()> = Mutex::new(());
const FACE_EMBEDDING_GROUP_SIZE: usize = 4;

#[derive(Clone, Debug)]
pub enum ImageSource {
    Path(String),
    Bytes(Vec<u8>),
}

#[derive(Clone, Debug)]
pub struct AnalyzeImageRequest {
    pub file_id: i64,
    pub source: ImageSource,
    pub run_faces: bool,
    pub run_clip: bool,
    pub run_pets: bool,
    pub generate_face_crops: bool,
    pub model_paths: ModelPaths,
}

#[derive(Clone, Debug)]
pub struct AnalyzeImageResult {
    pub file_id: i64,
    pub decoded_image_size: Dimensions,
    pub faces: Option<Vec<FaceResult>>,
    pub face_crops: Option<Vec<Option<Vec<u8>>>>,
    pub clip: Option<ClipResult>,
    pub pet_faces: Option<Vec<PetFaceResult>>,
    pub pet_bodies: Option<Vec<PetBodyResult>>,
    pub used_coreml: bool,
    pub used_webgpu: bool,
    pub used_litert: bool,
}

struct PreparedImage {
    decoded: DecodedImage,
    original_dimensions: Dimensions,
    face_detector_input: Option<YoloInput>,
    pet_detector_input: Option<YoloInput>,
    clip_input: Option<ClipImageInput>,
}

#[derive(Clone, Debug)]
pub struct RunClipTextRequest {
    pub text: String,
    pub model_path: String,
    pub vocab_path: String,
}

#[derive(Clone, Debug)]
pub struct RunClipTextResult {
    pub embedding: Vec<f32>,
}

// Call before creating sessions; existing sessions keep their configuration.
pub fn set_ml_execution_config(enable_webgpu: bool) {
    inference::set_webgpu_enabled(enable_webgpu);
}

pub fn set_kleidiai_enabled(enabled: bool) {
    inference::set_kleidiai_enabled(enabled);
}

pub fn set_litert_gpu_cache_dir(dir: PathBuf) {
    inference::set_gpu_program_cache_dir(dir);
}

pub fn set_litert_library_path(path: PathBuf) {
    inference::set_litert_library_path(path);
}

pub fn init_ml_runtime(model_paths: ModelPaths) {
    runtime::prepare_runtime(&model_paths);
}

pub fn release_ml_runtime() {
    runtime::release_runtime();
    decode::release_reusable_rgb();
}

pub fn release_clip_text_model() {
    runtime::release_clip_text();
}

pub fn analyze_image(req: AnalyzeImageRequest) -> MlResult<AnalyzeImageResult> {
    let context = AnalysisContext {
        file_id: req.file_id,
        run_faces: req.run_faces,
        run_clip: req.run_clip,
        run_pets: req.run_pets,
    };
    let mut operation = AnalysisOperation::start(context);
    let (result, rgb) = analyze_image_in_stages(req, &mut operation, decode::take_reusable_rgb());
    decode::keep_for_reuse(rgb);
    operation.finish(&result);
    result
}

fn analyze_image_in_stages(
    req: AnalyzeImageRequest,
    operation: &mut AnalysisOperation,
    reusable: Vec<u8>,
) -> (MlResult<AnalyzeImageResult>, Vec<u8>) {
    if let Err(error) = validate_request_model_paths(&req) {
        return (Err(error), reusable);
    }

    operation.set_stage(AnalysisStage::QueuedForDecode);
    let decode_stage = lock_stage(&DECODE_STAGE);
    let prepared = match run_at_background_priority(BackgroundPool::Decode, || {
        prepare_image(&req, operation, reusable)
    }) {
        Ok(prepared) => prepared,
        Err(error) => return (Err(error), Vec::new()),
    };

    operation.set_stage(AnalysisStage::QueuedForInference);
    let _inference_stage = lock_stage(&INFERENCE_STAGE);
    drop(decode_stage);
    run_at_background_priority(BackgroundPool::Inference, || {
        analyze_prepared_image(req, prepared, operation)
    })
}

fn embed_faces_in_groups(
    runtime: &MlRuntimeView<'_>,
    file_id: i64,
    decoded: &DecodedImage,
    detections: Vec<FaceDetection>,
) -> MlResult<Vec<FaceResult>> {
    let mut pending = detections.into_iter();
    let mut embedded = Vec::with_capacity(pending.len());
    let (mut inputs, mut faces) = run_face_alignment_in_parallel(
        file_id,
        decoded,
        pending.by_ref().take(FACE_EMBEDDING_GROUP_SIZE).collect(),
    )?;
    loop {
        let next_group: Vec<_> = pending.by_ref().take(FACE_EMBEDDING_GROUP_SIZE).collect();
        if next_group.is_empty() {
            run_face_embedding(runtime, inputs, &mut faces)?;
            embedded.append(&mut faces);
            return Ok(embedded);
        }
        let current_inputs = std::mem::take(&mut inputs);
        let (next, current) = rayon::join(
            || run_face_alignment_in_parallel(file_id, decoded, next_group),
            || run_face_embedding(runtime, current_inputs, &mut faces),
        );
        current?;
        embedded.append(&mut faces);
        (inputs, faces) = next?;
    }
}

fn lock_stage(stage: &Mutex<()>) -> MutexGuard<'_, ()> {
    stage.lock().unwrap_or_else(PoisonError::into_inner)
}

fn prepare_image(
    req: &AnalyzeImageRequest,
    operation: &mut AnalysisOperation,
    reusable: Vec<u8>,
) -> MlResult<PreparedImage> {
    operation.set_stage(AnalysisStage::DecodeImage);
    let BoundedDecodedImage {
        image: decoded,
        original_dimensions,
    } = decode_image_reusing(
        &req.source,
        BoundedDecodeOptions::default(),
        &format!("file_id={}", req.file_id),
        reusable,
    )?;

    let face_layout = TensorLayout::for_model_path(&req.model_paths.face_detection);
    let face_detector_input = if req.run_faces {
        operation.set_stage(AnalysisStage::YoloPreprocess);
        Some(preprocess::preprocess_yolo(&decoded, face_layout)?)
    } else {
        None
    };
    let pet_detector_input =
        if req.run_pets && (face_detector_input.is_none() || face_layout != TensorLayout::Nchw) {
            operation.set_stage(AnalysisStage::YoloPreprocess);
            Some(preprocess::preprocess_yolo(&decoded, TensorLayout::Nchw)?)
        } else {
            None
        };

    let clip_input = if req.run_clip {
        operation.set_stage(AnalysisStage::ClipPreprocess);
        Some(prepare_clip_image_input(
            &decoded,
            TensorLayout::for_model_path(&req.model_paths.clip_image),
        )?)
    } else {
        None
    };

    Ok(PreparedImage {
        decoded,
        original_dimensions,
        face_detector_input,
        pet_detector_input,
        clip_input,
    })
}

fn analyze_prepared_image(
    req: AnalyzeImageRequest,
    prepared: PreparedImage,
    operation: &mut AnalysisOperation,
) -> (MlResult<AnalyzeImageResult>, Vec<u8>) {
    let AnalyzeImageRequest {
        file_id,
        run_faces,
        run_pets,
        generate_face_crops,
        model_paths,
        ..
    } = req;
    let PreparedImage {
        decoded,
        original_dimensions,
        face_detector_input,
        pet_detector_input,
        clip_input,
    } = prepared;
    let pet_input = pet_detector_input
        .as_ref()
        .or(face_detector_input.as_ref())
        .filter(|_| run_pets);
    let overlap_models = run_faces
        && clip_input.is_some()
        && [Model::FaceDetection, Model::FaceEmbedding, Model::ClipImage]
            .into_iter()
            .all(|model| EngineKind::for_model_path(model_paths.get(model)) == EngineKind::LiteRt);

    operation.set_stage(AnalysisStage::RuntimeSetup);
    let result = runtime::with_runtime(&model_paths, |runtime| {
        let (faces, clip) = if overlap_models {
            operation.set_stage(AnalysisStage::FaceDetection);
            let detections = match &face_detector_input {
                Some(input) => run_face_detection(runtime, input)?,
                None => Vec::new(),
            };
            operation.set_stage(AnalysisStage::FaceAndClipEmbedding);
            let (clip, faces) = rayon::join(
                move || {
                    clip_input
                        .map(|input| run_clip_image(runtime, &input))
                        .transpose()
                },
                || embed_faces_in_groups(runtime, file_id, &decoded, detections),
            );
            (Some(faces?), clip?)
        } else {
            let faces = match &face_detector_input {
                Some(detector_input) if run_faces => {
                    operation.set_stage(AnalysisStage::FaceDetection);
                    let detections = run_face_detection(runtime, detector_input)?;
                    if detections.is_empty() {
                        Some(Vec::new())
                    } else {
                        operation.set_stage(AnalysisStage::FaceAlignment);
                        let (aligned, mut face_results) =
                            run_face_alignment(file_id, &decoded, detections)?;
                        operation.set_stage(AnalysisStage::FaceEmbedding);
                        run_face_embedding(runtime, aligned, &mut face_results)?;
                        Some(face_results)
                    }
                }
                _ => None,
            };
            let clip = match &clip_input {
                Some(clip_input) => {
                    operation.set_stage(AnalysisStage::ClipEmbedding);
                    Some(run_clip_image(runtime, clip_input)?)
                }
                None => None,
            };
            (faces, clip)
        };

        let face_crops = if generate_face_crops {
            operation.set_stage(AnalysisStage::FaceCrops);
            faces.as_ref().map(|face_results| {
                face_results
                    .iter()
                    .map(|face| {
                        let [x_min, y_min, x_max, y_max] = face.detection.box_xyxy;
                        let face_box = FaceBox {
                            x: x_min,
                            y: y_min,
                            width: x_max - x_min,
                            height: y_max - y_min,
                        };
                        match generate_face_thumbnails(&decoded, std::slice::from_ref(&face_box)) {
                            Ok(mut crops) => crops.pop(),
                            Err(error) => {
                                log::warn!("skipping face crop for face {}: {error}", face.face_id);
                                None
                            }
                        }
                    })
                    .collect::<Vec<_>>()
            })
        } else {
            None
        };

        let (pet_faces, pet_bodies) = if let Some(detector_input) = pet_input {
            operation.set_stage(AnalysisStage::PetFaceDetection);
            let pet_face_detections = run_pet_face_detection(runtime, detector_input)?;
            operation.set_stage(AnalysisStage::PetBodyDetection);
            let body_detections = run_pet_body_detection(runtime, detector_input)?;

            let pet_face_results = if !pet_face_detections.is_empty() {
                operation.set_stage(AnalysisStage::PetFaceAlignment);
                let (aligned, mut pet_results) =
                    run_pet_face_alignment(file_id, &decoded, pet_face_detections)?;
                operation.set_stage(AnalysisStage::PetFaceEmbedding);
                run_pet_face_embedding(runtime, aligned, &mut pet_results)?;
                pet_results
            } else {
                Vec::new()
            };

            let mut body_results: Vec<PetBodyResult> = body_detections
                .into_iter()
                .map(|det| {
                    let base_id = types::to_face_id(file_id, det.box_xyxy);
                    let pet_body_id = format!("{base_id}_c{}", det.coco_class);
                    PetBodyResult {
                        pet_body_id,
                        detection: det,
                        body_embedding: Vec::new(),
                    }
                })
                .collect();

            if !body_results.is_empty() {
                operation.set_stage(AnalysisStage::PetBodyEmbedding);
                run_pet_body_embedding(runtime, file_id, &decoded, &mut body_results)?;
            }

            (Some(pet_face_results), Some(body_results))
        } else {
            (None, None)
        };

        operation.set_stage(AnalysisStage::Finalize);
        let provider_usage = runtime.provider_usage();
        Ok(AnalyzeImageResult {
            file_id,
            decoded_image_size: original_dimensions,
            faces,
            face_crops,
            clip,
            pet_faces,
            pet_bodies,
            used_coreml: provider_usage.coreml,
            used_webgpu: provider_usage.webgpu,
            used_litert: provider_usage.litert,
        })
    });
    (result, decoded.rgb)
}

pub fn run_clip_text(req: RunClipTextRequest) -> MlResult<RunClipTextResult> {
    let result = (|| {
        let RunClipTextRequest {
            text,
            model_path,
            vocab_path,
        } = req;

        if model_path.trim().is_empty() {
            return Err(MlError::InvalidRequest(format!(
                "missing model path: {}",
                Model::ClipText.path_label()
            )));
        }
        if vocab_path.trim().is_empty() {
            return Err(MlError::InvalidRequest(
                "missing model path: clipTextVocabPath".to_string(),
            ));
        }

        let mut model_paths = ModelPaths::default();
        *model_paths.get_mut(Model::ClipText) = model_path;

        runtime::with_runtime(&model_paths, |runtime| {
            let clip = run_clip_text_query(runtime, &text, &vocab_path)?;
            Ok(RunClipTextResult {
                embedding: clip.embedding,
            })
        })
    })();
    if let Err(error) = &result {
        log_public_ml_error("run_clip_text", error);
    }
    result
}

pub fn tokenize_clip_text(text: &str, vocab_path: &str) -> MlResult<Vec<i32>> {
    let result = if vocab_path.trim().is_empty() {
        Err(MlError::InvalidRequest(
            "missing model path: clipTextVocabPath".to_string(),
        ))
    } else {
        tokenize_clip_text_impl(text, vocab_path)
    };
    if let Err(error) = &result {
        log_public_ml_error("tokenize_clip_text", error);
    }
    result
}

fn validate_request_model_paths(req: &AnalyzeImageRequest) -> MlResult<()> {
    let missing = models::selected_indexing_models(req.run_faces, req.run_clip, req.run_pets)
        .filter(|&model| req.model_paths.get(model).trim().is_empty())
        .map(Model::path_label)
        .collect::<Vec<_>>();
    if missing.is_empty() {
        return Ok(());
    }

    Err(MlError::InvalidRequest(format!(
        "missing required model paths: {}",
        missing.join(", ")
    )))
}

#[cfg(test)]
mod tests {
    use ente_image::decode::decode_image_from_bytes;

    use super::*;
    use crate::decode::decode_image;

    fn request_with_models(run_faces: bool, run_clip: bool, run_pets: bool) -> AnalyzeImageRequest {
        AnalyzeImageRequest {
            file_id: 1,
            source: ImageSource::Bytes(Vec::new()),
            run_faces,
            run_clip,
            run_pets,
            generate_face_crops: false,
            model_paths: ModelPaths::default(),
        }
    }

    fn validation_error(req: &AnalyzeImageRequest) -> String {
        match validate_request_model_paths(req) {
            Err(MlError::InvalidRequest(message)) => message,
            other => panic!("expected an invalid request, got {other:?}"),
        }
    }

    fn encoded_image(width: u32, height: u32, format: image::ImageFormat) -> Vec<u8> {
        let img =
            image::RgbImage::from_fn(width, height, |x, y| image::Rgb([x as u8, y as u8, 128]));
        let mut bytes = std::io::Cursor::new(Vec::new());
        image::DynamicImage::ImageRgb8(img)
            .write_to(&mut bytes, format)
            .expect("image encoding succeeds");
        bytes.into_inner()
    }

    fn dimensions(width: u32, height: u32) -> Dimensions {
        Dimensions { width, height }
    }

    #[test]
    fn large_images_are_downsampled_and_keep_their_original_size() {
        let source = ImageSource::Bytes(encoded_image(6400, 8, image::ImageFormat::Png));
        let BoundedDecodedImage {
            image,
            original_dimensions,
        } = decode_image(&source, BoundedDecodeOptions::default(), "file_id=1").unwrap();
        assert_eq!(image.dimensions, dimensions(6000, 7));
        assert_eq!(image.rgb.len(), 6000 * 7 * 3);
        assert_eq!(original_dimensions, dimensions(6400, 8));

        let req = AnalyzeImageRequest {
            source,
            ..request_with_models(false, false, false)
        };
        let result = analyze_image(req).unwrap();
        assert_eq!(result.decoded_image_size, dimensions(6400, 8));
    }

    #[test]
    fn formats_without_bounded_decoding_use_the_full_decoder() {
        let source = ImageSource::Bytes(encoded_image(6400, 8, image::ImageFormat::WebP));
        let BoundedDecodedImage {
            image,
            original_dimensions,
        } = decode_image(&source, BoundedDecodeOptions::default(), "file_id=1").unwrap();
        assert_eq!(image.dimensions, dimensions(6400, 8));
        assert_eq!(original_dimensions, dimensions(6400, 8));
    }

    #[test]
    fn only_decode_failures_fall_back_to_the_full_decoder() {
        let bytes = encoded_image(512, 512, image::ImageFormat::Png);
        assert!(decode_image_from_bytes(&bytes).is_ok());
        let source = ImageSource::Bytes(bytes);
        let too_large = BoundedDecodeOptions {
            max_memory_bytes: 64 * 1024,
            ..BoundedDecodeOptions::default()
        };
        assert!(matches!(
            decode_image(&source, too_large, "file_id=1"),
            Err(MlError::ImageTooLarge(_))
        ));
        let invalid = BoundedDecodeOptions {
            max_side: 0,
            ..BoundedDecodeOptions::default()
        };
        assert!(matches!(
            decode_image(&source, invalid, "file_id=1"),
            Err(MlError::Image(_))
        ));
    }

    fn decode_only_request(bytes: &[u8]) -> AnalyzeImageRequest {
        AnalyzeImageRequest {
            source: ImageSource::Bytes(bytes.to_vec()),
            ..request_with_models(false, false, false)
        }
    }

    #[cfg(not(all(feature = "apple-decoder", target_vendor = "apple")))]
    #[test]
    fn consecutive_analyses_decode_into_the_previous_image_buffer() {
        let bytes = encoded_image(64, 48, image::ImageFormat::Jpeg);
        let context = AnalysisContext {
            file_id: 1,
            run_faces: false,
            run_clip: false,
            run_pets: false,
        };
        let analyze = |reusable| {
            let mut operation = AnalysisOperation::start(context);
            analyze_image_in_stages(decode_only_request(&bytes), &mut operation, reusable)
        };
        let (first, buffer) = analyze(Vec::new());
        assert_eq!(first.unwrap().decoded_image_size, dimensions(64, 48));
        let allocation = buffer.as_ptr();
        let (second, buffer) = analyze(buffer);
        assert_eq!(second.unwrap().decoded_image_size, dimensions(64, 48));
        assert_eq!(buffer.as_ptr(), allocation);
    }

    #[test]
    fn analyses_keep_working_across_buffer_reuse_and_runtime_release() {
        let bytes = encoded_image(64, 48, image::ImageFormat::Jpeg);
        for _ in 0..2 {
            assert_eq!(
                analyze_image(decode_only_request(&bytes))
                    .unwrap()
                    .decoded_image_size,
                dimensions(64, 48)
            );
        }
        release_ml_runtime();
        assert_eq!(
            analyze_image(decode_only_request(&bytes))
                .unwrap()
                .decoded_image_size,
            dimensions(64, 48)
        );
    }

    #[test]
    fn analyze_image_decodes_from_bytes() {
        let req = AnalyzeImageRequest {
            file_id: 1,
            source: ImageSource::Bytes(encoded_image(64, 48, image::ImageFormat::Png)),
            run_faces: false,
            run_clip: false,
            run_pets: false,
            generate_face_crops: false,
            model_paths: ModelPaths::default(),
        };

        let result = analyze_image(req).expect("analysis without models succeeds");
        assert_eq!(result.decoded_image_size.width, 64);
        assert_eq!(result.decoded_image_size.height, 48);
        assert!(result.faces.is_none());
        assert!(result.face_crops.is_none());
        assert!(result.clip.is_none());
    }

    #[test]
    fn concurrent_analyses_each_return_their_own_result() {
        let request = |file_id: i64| AnalyzeImageRequest {
            file_id,
            source: ImageSource::Bytes(encoded_image(
                64 + file_id as u32,
                48,
                image::ImageFormat::Png,
            )),
            ..request_with_models(false, false, false)
        };

        let results = std::thread::scope(|scope| {
            let handles: [_; 4] = std::array::from_fn(|index| {
                let req = request(index as i64 + 1);
                scope.spawn(move || analyze_image(req))
            });
            handles.map(|handle| handle.join().unwrap())
        });

        for (index, result) in results.into_iter().enumerate() {
            let file_id = index as i64 + 1;
            let result = result.expect("analysis without models succeeds");
            assert_eq!(result.file_id, file_id);
            assert_eq!(
                result.decoded_image_size,
                dimensions(64 + file_id as u32, 48)
            );
        }
    }

    #[test]
    fn analyze_image_rejects_undecodable_bytes() {
        let req = AnalyzeImageRequest {
            file_id: 1,
            source: ImageSource::Bytes(vec![0u8; 16]),
            run_faces: false,
            run_clip: false,
            run_pets: false,
            generate_face_crops: false,
            model_paths: ModelPaths::default(),
        };

        match analyze_image(req) {
            Err(MlError::UnsupportedImage(_)) => {}
            other => panic!("expected an unsupported image error, got {other:?}"),
        }
    }

    #[test]
    fn request_validation_reports_required_models_in_catalog_order() {
        let req = request_with_models(true, true, true);

        assert_eq!(
            validation_error(&req),
            "missing required model paths: faceDetectionModelPath, faceEmbeddingModelPath, \
             clipImageModelPath, petFaceDetectionModelPath, petBodyDetectionModelPath, \
             petFaceEmbeddingDogModelPath, petFaceEmbeddingCatModelPath, \
             petBodyEmbeddingDogModelPath, petBodyEmbeddingCatModelPath"
        );
    }

    #[test]
    fn request_validation_uses_only_enabled_model_groups() {
        assert_eq!(
            validation_error(&request_with_models(true, false, false)),
            "missing required model paths: faceDetectionModelPath, faceEmbeddingModelPath"
        );
        assert_eq!(
            validation_error(&request_with_models(false, true, false)),
            "missing required model paths: clipImageModelPath"
        );
        assert_eq!(
            validation_error(&request_with_models(false, false, true)),
            "missing required model paths: petFaceDetectionModelPath, petBodyDetectionModelPath, \
             petFaceEmbeddingDogModelPath, petFaceEmbeddingCatModelPath, \
             petBodyEmbeddingDogModelPath, petBodyEmbeddingCatModelPath"
        );
    }

    #[test]
    fn request_validation_accepts_all_required_model_paths() {
        let mut req = request_with_models(true, true, true);
        for model in Model::INDEXING {
            *req.model_paths.get_mut(model) = format!("{}.onnx", model.namespace());
        }

        validate_request_model_paths(&req).unwrap();
    }
}
