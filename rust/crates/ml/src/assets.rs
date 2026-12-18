use std::fs;
use std::path::{Path, PathBuf};

use ente_assets::{
    Asset, AssetDownloadProgress, AssetFile, AssetStore, AssetStoreError,
    download::{CancellationToken, Error as DownloadError, sha256_file},
};

use super::models::{self, Model, ModelPaths};

const MODELS: &str = "models";
const DESKTOP_VERIFICATION_RECEIPT: &str = ".photos-model-sha256";
const PRODUCTION_MODEL_HOST: &str = "https://models.ente.com";
const INTERNAL_MODEL_HOST: &str = "https://models-internal.ente.com";

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum ModelFormat {
    #[default]
    Onnx,
    LiteRt,
}

const CLIP_TEXT_MODEL_FILE: ModelAssetFile = ModelAssetFile {
    name: "mobileclip_s2_text_opset18_quant.onnx",
    size: 67_144_712,
    sha256: "d92f33dfcff83077fc2e0d3414250710efbb51795dfd89767bdbefb5fdc47322",
};
const CLIP_TEXT_VOCAB_FILE: ModelAssetFile = ModelAssetFile {
    name: "bpe_simple_vocab_16e6.txt",
    size: 3_194_984,
    sha256: "67603cfda2e032ad77b5f8808af37789d590db664b26df8705d2bf8b3c553fc8",
};

const RETIRED_MODEL_KEYS: &[&str] = &[];

const RETIRED_LEGACY_MODEL_FILES: &[&str] = &[
    "clip-image-vit-32-float32.onnx",
    "clip-text-vit-32-uint8.onnx",
    "mobileclip_s2_image.onnx",
    "mobileclip_s2_image_opset18_rgba_sim.onnx",
    "mobileclip_s2_image_opset18_rgba_opt.onnx",
    "mobileclip_s2_text_int32.onnx",
    "yolov5s_face_640_640_dynamic.onnx",
    "yolov5s_face_opset18_rgba_opt.onnx",
    "yolov5s_face_opset18_rgba_opt_nosplits.onnx",
    "mobilefacenet_opset15.onnx",
];

pub struct ClipTextPaths {
    pub model: PathBuf,
    pub vocab: PathBuf,
}

#[derive(Debug, thiserror::Error)]
#[error("Failed to remove invalid cached model at {}: {source}", .path.display())]
pub struct DesktopModelMigrationError {
    pub path: PathBuf,
    #[source]
    pub source: AssetStoreError,
    pub warnings: Vec<String>,
}

fn model_asset(model: Model, format: ModelFormat) -> Asset {
    let spec = model_asset_spec(model, format);
    #[expect(
        clippy::expect_used,
        reason = "The built-in model catalog has valid asset keys and checksums"
    )]
    Asset::files(
        model_key(spec.key),
        spec.files
            .iter()
            .map(|file| AssetFile {
                name: file.name.to_string(),
                url: format!("{}/{}", spec.host, file.name),
                size: file.size,
                sha256: file.sha256.to_string(),
            })
            .collect(),
    )
    .expect("valid Photos model catalog")
}

pub fn indexing_assets(
    run_faces: bool,
    run_clip: bool,
    run_pets: bool,
    format: ModelFormat,
) -> Vec<Asset> {
    models::selected_indexing_models(run_faces, run_clip, run_pets)
        .map(|model| model_asset(model, format))
        .collect()
}

pub fn indexing_model_paths(
    store: &AssetStore,
    run_faces: bool,
    run_clip: bool,
    run_pets: bool,
    format: ModelFormat,
) -> ModelPaths {
    let mut model_paths = ModelPaths::default();
    for model in models::selected_indexing_models(run_faces, run_clip, run_pets) {
        *model_paths.get_mut(model) = model_path(store, model, format);
    }
    model_paths
}

pub fn clip_text_paths(store: &AssetStore) -> ClipTextPaths {
    let asset = clip_text_asset();
    ClipTextPaths {
        #[expect(
            clippy::expect_used,
            reason = "The filename and asset come from the same CLIP catalog entry"
        )]
        model: store
            .file_path(&asset, CLIP_TEXT_MODEL_FILE.name)
            .expect("CLIP text model file"),
        #[expect(
            clippy::expect_used,
            reason = "The filename and asset come from the same CLIP catalog entry"
        )]
        vocab: store
            .file_path(&asset, CLIP_TEXT_VOCAB_FILE.name)
            .expect("CLIP text vocabulary file"),
    }
}

pub fn clip_text_asset() -> Asset {
    model_asset(Model::ClipText, ModelFormat::Onnx)
}

pub async fn ensure_indexing_models(
    store: &AssetStore,
    legacy_dir: &Path,
    run_faces: bool,
    run_clip: bool,
    run_pets: bool,
    format: ModelFormat,
) -> Result<ModelPaths, DownloadError> {
    ensure_mobile_models(
        store,
        legacy_dir,
        &indexing_assets(run_faces, run_clip, run_pets, format),
        |_| {},
    )
    .await?;
    Ok(indexing_model_paths(
        store, run_faces, run_clip, run_pets, format,
    ))
}

pub async fn ensure_clip_text(
    store: &AssetStore,
    legacy_dir: &Path,
) -> Result<ClipTextPaths, DownloadError> {
    ensure_mobile_models(store, legacy_dir, &[clip_text_asset()], |_| {}).await?;
    Ok(clip_text_paths(store))
}

async fn ensure_mobile_models(
    store: &AssetStore,
    legacy_dir: &Path,
    assets: &[Asset],
    on_progress: impl FnMut(AssetDownloadProgress) + Send,
) -> Result<(), DownloadError> {
    store
        .download_with_staged_import(
            assets,
            on_progress,
            CancellationToken::default(),
            |asset, staging| {
                for model in Model::ALL {
                    if model_asset(model, ModelFormat::Onnx) == *asset {
                        import_mobile_model(
                            legacy_dir,
                            staging,
                            model_asset_spec(model, ModelFormat::Onnx).files,
                        )?;
                        break;
                    }
                }
                Ok(())
            },
        )
        .await
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct MobileModelReadiness {
    pub indexing: bool,
    pub clip_text: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct MobileModelProgress {
    pub model: &'static str,
    pub downloaded_bytes: u64,
    pub total_bytes: Option<u64>,
}

fn mobile_models(indexing: bool, clip_text: bool, run_pets: bool) -> Vec<Model> {
    models::selected_indexing_models(indexing, indexing, indexing && run_pets)
        .chain(clip_text.then_some(Model::ClipText))
        .collect()
}

pub fn mobile_model_readiness(
    store: &AssetStore,
    run_pets: bool,
    format: ModelFormat,
) -> MobileModelReadiness {
    let is_downloaded = |model| store.is_downloaded(&model_asset(model, format));
    MobileModelReadiness {
        indexing: mobile_models(true, false, run_pets)
            .into_iter()
            .all(is_downloaded),
        clip_text: is_downloaded(Model::ClipText),
    }
}

pub async fn download_mobile_models(
    store: &AssetStore,
    legacy_dir: &Path,
    indexing: bool,
    clip_text: bool,
    run_pets: bool,
    format: ModelFormat,
    mut on_progress: impl FnMut(MobileModelProgress) + Send,
) -> Result<(), DownloadError> {
    let models = mobile_models(indexing, clip_text, run_pets);
    let assets: Vec<Asset> = models
        .iter()
        .map(|&model| model_asset(model, format))
        .collect();
    ensure_mobile_models(store, legacy_dir, &assets, |update| {
        on_progress(MobileModelProgress {
            model: models[update.asset_index].namespace(),
            downloaded_bytes: update.asset_progress.downloaded_bytes,
            total_bytes: update.asset_progress.total_bytes,
        });
    })
    .await
}

pub fn is_clip_text_available(store: &AssetStore, legacy_dir: &Path, include_vocab: bool) -> bool {
    let files = if include_vocab {
        model_asset_spec(Model::ClipText, ModelFormat::Onnx).files
    } else {
        std::slice::from_ref(&CLIP_TEXT_MODEL_FILE)
    };
    files.iter().all(|file| {
        store
            .file_path(&clip_text_asset(), file.name)
            .is_some_and(|path| path.is_file())
            || store
                .staged_file_path(&clip_text_asset(), file.name)
                .is_some_and(|path| path.is_file())
            || legacy_mobile_paths(legacy_dir, file.name)
                .iter()
                .any(|path| path.is_file())
    })
}

fn import_mobile_model(
    legacy_dir: &Path,
    staging: &Path,
    files: &[ModelAssetFile],
) -> Result<(), ente_assets::download::Error> {
    for name in RETIRED_LEGACY_MODEL_FILES {
        for path in legacy_mobile_paths(legacy_dir, name) {
            remove_file_if_exists(&path)?;
            remove_file_if_exists(&path.with_extension("temp"))?;
            remove_file_if_exists(&path.with_extension("temp.resume.json"))?;
        }
    }
    for file in files {
        let destination = staging.join(file.name);
        for source in legacy_mobile_paths(legacy_dir, file.name) {
            remove_file_if_exists(&source.with_extension("temp"))?;
            remove_file_if_exists(&source.with_extension("temp.resume.json"))?;
            if !source.is_file() {
                continue;
            }
            if destination.exists() {
                remove_file_if_exists(&source)?;
            } else {
                fs::create_dir_all(staging)?;
                fs::rename(source, &destination)?;
            }
        }
    }
    Ok(())
}

fn legacy_mobile_paths(legacy_dir: &Path, name: &str) -> [PathBuf; 2] {
    ["com", "io"].map(|domain| {
        let name = format!("models.ente.{domain}/{name}")
            .chars()
            .map(|character| {
                if character.is_ascii_alphanumeric() {
                    character
                } else {
                    '_'
                }
            })
            .collect::<String>();
        legacy_dir.join(name)
    })
}

pub fn migrate_desktop_models(
    store: &AssetStore,
    legacy_dir: &Path,
) -> Result<Vec<String>, DesktopModelMigrationError> {
    let mut warnings = Vec::new();
    for model in Model::ALL {
        verify_desktop_asset(
            store,
            &model_asset(model, ModelFormat::Onnx),
            model_asset_spec(model, ModelFormat::Onnx).files,
            &mut warnings,
        )?;
    }
    if legacy_dir.exists() {
        for model in Model::ALL {
            let spec = model_asset_spec(model, ModelFormat::Onnx);
            if let Err(error) = migrate_desktop_asset(
                store,
                legacy_dir,
                &model_asset(model, ModelFormat::Onnx),
                spec.files,
                &mut warnings,
            ) {
                warnings.push(format!("Failed to migrate {}: {error}", spec.key));
            }
        }
        for name in RETIRED_LEGACY_MODEL_FILES {
            if let Err(error) = remove_file_if_exists(&legacy_dir.join(name)) {
                warnings.push(format!("Failed to remove retired model {name}: {error}"));
            }
        }
        let _ = fs::remove_dir(legacy_dir);
    }

    let retired_keys = RETIRED_MODEL_KEYS
        .iter()
        .map(|key| model_key(key))
        .collect::<Vec<_>>();
    if let Err(error) = store.remove_keys(&retired_keys) {
        warnings.push(format!("Failed to remove retired model assets: {error}"));
    }
    Ok(warnings)
}

fn model_asset_spec(model: Model, format: ModelFormat) -> ModelAssetSpec {
    match (format, model) {
        (ModelFormat::LiteRt, Model::FaceDetection) => ModelAssetSpec {
            key: "yolov5s_face_640_640_rawhead",
            host: INTERNAL_MODEL_HOST,
            files: &[ModelAssetFile {
                name: "yolov5s_face_640_640_rawhead.tflite",
                size: 28_311_208,
                sha256: "25d6a169001ff55401cd94a2f375bf2f01ec2a0a1f8cc25dc81d8f9231262e98",
            }],
        },
        (ModelFormat::LiteRt, Model::FaceEmbedding) => ModelAssetSpec {
            key: "mobilefacenet_prelu_fp16w",
            host: INTERNAL_MODEL_HOST,
            files: &[ModelAssetFile {
                name: "mobilefacenet_prelu_fp16w.tflite",
                size: 2_665_304,
                sha256: "4d5150c8f14ddab046b3e3e27fc4963f496ee599324246e860c867a5504fa090",
            }],
        },
        (ModelFormat::LiteRt, Model::ClipImage) => ModelAssetSpec {
            key: "mobileclip_s2_image_static_fp16w",
            host: INTERNAL_MODEL_HOST,
            files: &[ModelAssetFile {
                name: "mobileclip_s2_image_static_fp16w.tflite",
                size: 71_739_320,
                sha256: "2d90081000819fa7086b0d966914caf8e0f51f9f178785380d764766d60a0ec0",
            }],
        },
        _ => onnx_model_asset_spec(model),
    }
}

fn onnx_model_asset_spec(model: Model) -> ModelAssetSpec {
    match model {
        Model::FaceDetection => ModelAssetSpec {
            host: PRODUCTION_MODEL_HOST,
            key: "yolov5s_face_640_640_static_b1",
            files: &[ModelAssetFile {
                name: "yolov5s_face_640_640_static_b1.onnx",
                size: 32_355_091,
                sha256: "e047647409403d52696035ecd445792173e50d7fbdcccac97b958a585db9aa3d",
            }],
        },
        Model::FaceEmbedding => ModelAssetSpec {
            host: PRODUCTION_MODEL_HOST,
            key: "mobilefacenet_portable_static_b1",
            files: &[ModelAssetFile {
                name: "mobilefacenet_portable_static_b1.onnx",
                size: 5_278_803,
                sha256: "0763fc33f54e138476194da95987e133b3e976075a6b1d3e1b2caedb251b1a36",
            }],
        },
        Model::ClipImage => ModelAssetSpec {
            host: PRODUCTION_MODEL_HOST,
            key: "mobileclip_s2_image_gelu_opset20",
            files: &[ModelAssetFile {
                name: "mobileclip_s2_image_gelu_opset20.onnx",
                size: 143_057_352,
                sha256: "205a430af825e501c5138e5bb9abea942482a7a4fd4a680e98e47cf0830dce7e",
            }],
        },
        Model::ClipText => ModelAssetSpec {
            host: PRODUCTION_MODEL_HOST,
            key: "mobileclip_s2_text_opset18_quant",
            files: &[CLIP_TEXT_MODEL_FILE, CLIP_TEXT_VOCAB_FILE],
        },
        Model::PetFaceDetection => ModelAssetSpec {
            host: PRODUCTION_MODEL_HOST,
            key: "yolov5s_pet_face_fp16_V2",
            files: &[ModelAssetFile {
                name: "yolov5s_pet_face_fp16_V2.onnx",
                size: 14_758_020,
                sha256: "7876d97992eeb5f3a9f3b35eff5e0e133012928172a8b005093108d8c3ad2d1c",
            }],
        },
        Model::PetFaceEmbeddingDog => ModelAssetSpec {
            host: PRODUCTION_MODEL_HOST,
            key: "dog_face_embedding128",
            files: &[ModelAssetFile {
                name: "dog_face_embedding128.onnx",
                size: 4_141_071,
                sha256: "fb04d781eb1f7adf6ce3432dc0c5873f16cc051b5c98c14c754afb39e2b92462",
            }],
        },
        Model::PetFaceEmbeddingCat => ModelAssetSpec {
            host: PRODUCTION_MODEL_HOST,
            key: "cat_face_embedding128",
            files: &[ModelAssetFile {
                name: "cat_face_embedding128.onnx",
                size: 4_141_071,
                sha256: "32b10694a27f6404d2beaddbd64f07ad555f72dccb12ee60a7afe5dcf6aad6cd",
            }],
        },
        Model::PetBodyDetection => ModelAssetSpec {
            host: PRODUCTION_MODEL_HOST,
            key: "yolov5s_object_fp16",
            files: &[ModelAssetFile {
                name: "yolov5s_object_fp16.onnx",
                size: 14_987_107,
                sha256: "113f0c18632eb2c4f6deebcd40eb01c676492e9b43923c2d336e1b4012fce9ef",
            }],
        },
        Model::PetBodyEmbeddingDog => ModelAssetSpec {
            host: PRODUCTION_MODEL_HOST,
            key: "dog_body_embedding192",
            files: &[ModelAssetFile {
                name: "dog_body_embedding192.onnx",
                size: 4_569_361,
                sha256: "1d85aa20358137e30f11c2d0baa9a2248b9997928d501fe15365d1fc57522770",
            }],
        },
        Model::PetBodyEmbeddingCat => ModelAssetSpec {
            host: PRODUCTION_MODEL_HOST,
            key: "cat_body_embedding192",
            files: &[ModelAssetFile {
                name: "cat_body_embedding192.onnx",
                size: 4_569_361,
                sha256: "62fb5891e61be69a96510d8ec56e7525a9541b0283e54574d27c86c9b4a26ddf",
            }],
        },
    }
}

struct ModelAssetSpec {
    key: &'static str,
    host: &'static str,
    files: &'static [ModelAssetFile],
}

struct ModelAssetFile {
    name: &'static str,
    size: u64,
    sha256: &'static str,
}

fn model_path(store: &AssetStore, model: Model, format: ModelFormat) -> String {
    let asset = model_asset(model, format);
    #[expect(
        clippy::expect_used,
        reason = "The filename and asset come from the same model catalog entry"
    )]
    store
        .file_path(&asset, model_asset_spec(model, format).files[0].name)
        .expect("model file")
        .to_string_lossy()
        .into_owned()
}

fn model_key(key: &str) -> Vec<String> {
    vec![MODELS.to_string(), key.to_string()]
}

fn desktop_verification_receipt(files: &[ModelAssetFile]) -> String {
    let mut receipt = "ente-photos-model-sha256-v1\n".to_string();
    for file in files {
        receipt.push_str(&format!("{} {} {}\n", file.name, file.size, file.sha256));
    }
    receipt
}

fn record_desktop_verification_receipt(
    directory: &Path,
    files: &[ModelAssetFile],
    warnings: &mut Vec<String>,
) {
    let receipt = directory.join(DESKTOP_VERIFICATION_RECEIPT);
    let temporary = directory.join(format!("{DESKTOP_VERIFICATION_RECEIPT}.tmp"));
    let result = fs::write(&temporary, desktop_verification_receipt(files))
        .and_then(|()| fs::rename(temporary, receipt));
    if let Err(error) = result {
        warnings.push(format!(
            "Failed to record model verification for {}: {error}",
            directory.display()
        ));
    }
}

fn verify_desktop_asset(
    store: &AssetStore,
    asset: &Asset,
    files: &[ModelAssetFile],
    warnings: &mut Vec<String>,
) -> Result<(), DesktopModelMigrationError> {
    if !store.is_downloaded(asset) {
        return Ok(());
    }
    let directory = store.asset_dir(asset);
    if fs::read(directory.join(DESKTOP_VERIFICATION_RECEIPT))
        .is_ok_and(|receipt| receipt == desktop_verification_receipt(files).as_bytes())
    {
        return Ok(());
    }
    let valid = files.iter().all(|file| {
        let path = directory.join(file.name);
        fs::metadata(&path).is_ok_and(|metadata| metadata.len() == file.size)
            && sha256_file(&path).is_ok_and(|actual| actual.eq_ignore_ascii_case(file.sha256))
    });
    if !valid {
        store
            .remove(asset)
            .map_err(|source| DesktopModelMigrationError {
                path: directory.clone(),
                source,
                warnings: std::mem::take(warnings),
            })?;
        warnings.push(format!(
            "Removed invalid cached model at {}",
            directory.display()
        ));
        return Ok(());
    }
    record_desktop_verification_receipt(&directory, files, warnings);
    Ok(())
}

fn migrate_desktop_asset(
    store: &AssetStore,
    legacy_dir: &Path,
    asset: &Asset,
    files: &[ModelAssetFile],
    warnings: &mut Vec<String>,
) -> Result<(), String> {
    let legacy_files = files
        .iter()
        .map(|file| (file, legacy_dir.join(file.name)))
        .collect::<Vec<_>>();
    let states = legacy_files
        .iter()
        .map(|(file, path)| match fs::symlink_metadata(path) {
            Ok(metadata) => Ok(Some(
                metadata.file_type().is_file() && metadata.len() == file.size,
            )),
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(None),
            Err(error) => Err(error),
        })
        .collect::<Result<Vec<_>, _>>()
        .map_err(|error| error.to_string())?;

    if states.iter().all(Option::is_none) {
        return Ok(());
    }
    let can_adopt = !store.is_downloaded(asset) && states.iter().all(|state| *state == Some(true));
    let verified = can_adopt
        && legacy_files
            .iter()
            .try_fold(true, |matches, (file, path)| {
                sha256_file(path).map(|actual| matches && actual.eq_ignore_ascii_case(file.sha256))
            })
            .map_err(|error| error.to_string())?;
    if !verified {
        return legacy_files
            .iter()
            .try_for_each(|(_, path)| remove_file_if_exists(path))
            .map_err(|error| error.to_string());
    }

    store.remove(asset).map_err(|error| error.to_string())?;
    let destination = store.asset_dir(asset);
    fs::create_dir_all(&destination).map_err(|error| error.to_string())?;
    legacy_files
        .iter()
        .try_for_each(|(file, source)| fs::rename(source, destination.join(file.name)))
        .map_err(|error| error.to_string())?;
    record_desktop_verification_receipt(&destination, files, warnings);
    Ok(())
}

fn remove_file_if_exists(path: &Path) -> std::io::Result<()> {
    match fs::remove_file(path) {
        Ok(()) => Ok(()),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(()),
        Err(error) => Err(error),
    }
}

#[cfg(test)]
mod tests {
    use tempfile::TempDir;

    use super::*;

    const MOBILE_TEST_FILES: &[ModelAssetFile] = &[
        ModelAssetFile {
            name: "mobileclip_s2_text_opset18_quant.onnx",
            size: 5,
            sha256: "9372c470eeadd5ecd9c3c74c2b3cb633f8e2f2fad799250a0f70d652b6b825e4",
        },
        ModelAssetFile {
            name: "bpe_simple_vocab_16e6.txt",
            size: 5,
            sha256: "273e2549599ddf859b4c24385dfb4dcc23e8e66994c2c176b90c602f77a795c0",
        },
    ];

    fn mobile_test_asset() -> Asset {
        Asset::files(
            model_key("mobileclip_s2_text_opset18_quant"),
            MOBILE_TEST_FILES
                .iter()
                .map(|file| AssetFile {
                    name: file.name.to_string(),
                    url: ":".to_string(),
                    size: file.size,
                    sha256: file.sha256.to_string(),
                })
                .collect(),
        )
        .unwrap()
    }

    async fn acquire_mobile_test_pair(
        store: &AssetStore,
        root: &Path,
    ) -> Result<(), ente_assets::download::Error> {
        store
            .download_with_staged_import(
                &[mobile_test_asset()],
                |_| {},
                CancellationToken::default(),
                |_, staging| import_mobile_model(root, staging, MOBILE_TEST_FILES),
            )
            .await
    }

    #[tokio::test]
    async fn mobile_legacy_pair_is_renamed_and_validated_without_network() {
        let root = TempDir::new().unwrap();
        let store = AssetStore::new(root.path());
        let bytes = [b"model", b"vocab"];
        #[cfg(unix)]
        let mut inodes = Vec::new();
        for (file, bytes) in MOBILE_TEST_FILES.iter().zip(bytes) {
            let path = &legacy_mobile_paths(root.path(), file.name)[0];
            fs::write(path, bytes).unwrap();
            fs::write(path.with_extension("temp"), b"partial").unwrap();
            fs::write(path.with_extension("temp.resume.json"), b"metadata").unwrap();
            #[cfg(unix)]
            {
                use std::os::unix::fs::MetadataExt;
                inodes.push(fs::metadata(path).unwrap().ino());
            }
        }
        fs::write(root.path().join("unrelated.temp"), b"unrelated").unwrap();
        let retired = root
            .path()
            .join("models_ente_io_mobilefacenet_opset15_onnx");
        fs::write(&retired, b"retired").unwrap();
        acquire_mobile_test_pair(&store, root.path()).await.unwrap();
        assert!(!retired.exists());
        for (index, file) in MOBILE_TEST_FILES.iter().enumerate() {
            let path = store.file_path(&mobile_test_asset(), file.name).unwrap();
            assert_eq!(fs::read(&path).unwrap(), bytes[index]);
            #[cfg(unix)]
            {
                use std::os::unix::fs::MetadataExt;
                assert_eq!(fs::metadata(path).unwrap().ino(), inodes[index]);
            }
            for source in legacy_mobile_paths(root.path(), file.name) {
                assert!(!source.exists());
                assert!(!source.with_extension("temp").exists());
                assert!(!source.with_extension("temp.resume.json").exists());
            }
        }
        assert_eq!(
            fs::read(root.path().join("unrelated.temp")).unwrap(),
            b"unrelated"
        );
        fs::write(
            store
                .file_path(&mobile_test_asset(), MOBILE_TEST_FILES[0].name)
                .unwrap(),
            b"trusted",
        )
        .unwrap();
        acquire_mobile_test_pair(&AssetStore::new(root.path()), root.path())
            .await
            .unwrap();
        assert_eq!(
            fs::read(
                store
                    .file_path(&mobile_test_asset(), MOBILE_TEST_FILES[0].name)
                    .unwrap()
            )
            .unwrap(),
            b"trusted"
        );
    }

    #[tokio::test]
    async fn mobile_cleanup_handles_retired_artifacts_without_current_legacy_models() {
        let root = TempDir::new().unwrap();
        let store = AssetStore::new(root.path());
        let retired = RETIRED_LEGACY_MODEL_FILES
            .iter()
            .flat_map(|name| legacy_mobile_paths(root.path(), name))
            .flat_map(|path| {
                [
                    path.with_extension("temp"),
                    path.with_extension("temp.resume.json"),
                    path,
                ]
            })
            .collect::<Vec<_>>();
        for path in &retired {
            fs::write(path, b"retired").unwrap();
        }
        let preserved = [
            root.path().join("models_ente_com_memory_music_mp3"),
            legacy_mobile_paths(root.path(), "mobilefacenet_portable_static_b1.onnx")[0].clone(),
            root.path().join("models/det_fixed_v1/det_fixed_v1.onnx"),
        ];
        fs::create_dir_all(preserved[2].parent().unwrap()).unwrap();
        for path in &preserved {
            fs::write(path, b"preserved").unwrap();
        }

        for _ in 0..2 {
            assert!(acquire_mobile_test_pair(&store, root.path()).await.is_err());
            assert!(retired.iter().all(|path| !path.exists()));
            for path in &preserved {
                assert_eq!(fs::read(path).unwrap(), b"preserved");
            }
        }
    }

    #[tokio::test]
    async fn either_lone_mobile_member_survives_failure_and_is_reused() {
        for first in [0, 1] {
            let root = TempDir::new().unwrap();
            let store = AssetStore::new(root.path());
            let bytes = [b"model", b"vocab"];
            let source = &legacy_mobile_paths(root.path(), MOBILE_TEST_FILES[first].name)[0];
            fs::write(source, bytes[first]).unwrap();
            assert!(acquire_mobile_test_pair(&store, root.path()).await.is_err());
            assert!(!source.exists());
            assert!(!store.is_downloaded(&mobile_test_asset()));
            let remaining = 1 - first;
            fs::write(
                &legacy_mobile_paths(root.path(), MOBILE_TEST_FILES[remaining].name)[0],
                bytes[remaining],
            )
            .unwrap();
            acquire_mobile_test_pair(&AssetStore::new(root.path()), root.path())
                .await
                .unwrap();
            for (file, bytes) in MOBILE_TEST_FILES.iter().zip(bytes) {
                assert_eq!(
                    fs::read(store.file_path(&mobile_test_asset(), file.name).unwrap()).unwrap(),
                    bytes
                );
            }
        }
    }

    #[tokio::test]
    async fn mobile_import_uses_the_staged_checksum_before_publication() {
        let root = TempDir::new().unwrap();
        let store = AssetStore::new(root.path());
        for (file, bytes) in MOBILE_TEST_FILES.iter().zip([b"wrong", b"vocab"]) {
            fs::write(&legacy_mobile_paths(root.path(), file.name)[0], bytes).unwrap();
        }
        assert!(acquire_mobile_test_pair(&store, root.path()).await.is_err());
        assert!(!store.is_downloaded(&mobile_test_asset()));
        assert!(!store.asset_dir(&mobile_test_asset()).exists());
    }

    #[tokio::test]
    async fn mobile_legacy_file_beats_rust_resume_data() {
        let root = TempDir::new().unwrap();
        let store = AssetStore::new(root.path());
        let asset = mobile_test_asset();
        let staged = store
            .staged_file_path(&asset, MOBILE_TEST_FILES[0].name)
            .unwrap();
        let partial = PathBuf::from(format!("{}.tmp", staged.display()));
        let metadata = PathBuf::from(format!("{}.tmp.partial.json", staged.display()));
        fs::create_dir_all(staged.parent().unwrap()).unwrap();
        fs::write(&partial, b"rust partial").unwrap();
        fs::write(&metadata, b"rust metadata").unwrap();
        for (file, bytes) in MOBILE_TEST_FILES.iter().zip([b"model", b"vocab"]) {
            fs::write(&legacy_mobile_paths(root.path(), file.name)[0], bytes).unwrap();
        }
        acquire_mobile_test_pair(&store, root.path()).await.unwrap();
        assert_eq!(
            fs::read(store.file_path(&asset, MOBILE_TEST_FILES[0].name).unwrap()).unwrap(),
            b"model"
        );
        assert!(!partial.exists());
        assert!(!metadata.exists());
    }

    #[tokio::test]
    async fn mobile_import_removes_duplicate_legacy_domains() {
        let root = TempDir::new().unwrap();
        let store = AssetStore::new(root.path());
        for (file, bytes) in MOBILE_TEST_FILES.iter().zip([b"model", b"vocab"]) {
            for path in legacy_mobile_paths(root.path(), file.name) {
                fs::write(path, bytes).unwrap();
            }
        }
        acquire_mobile_test_pair(&store, root.path()).await.unwrap();
        for file in MOBILE_TEST_FILES {
            for path in legacy_mobile_paths(root.path(), file.name) {
                assert!(!path.exists());
            }
        }
    }

    fn publish_mobile_models(store: &AssetStore, models: impl IntoIterator<Item = Model>) {
        for model in models {
            let asset = model_asset(model, ModelFormat::Onnx);
            fs::create_dir_all(store.asset_dir(&asset)).unwrap();
            for file in model_asset_spec(model, ModelFormat::Onnx).files {
                fs::write(store.file_path(&asset, file.name).unwrap(), b"published").unwrap();
            }
        }
    }

    #[test]
    fn mobile_model_readiness_requires_every_file_of_each_group() {
        let root = TempDir::new().unwrap();
        let store = AssetStore::new(root.path());
        let not_ready = MobileModelReadiness {
            indexing: false,
            clip_text: false,
        };
        assert_eq!(
            mobile_model_readiness(&store, false, ModelFormat::Onnx),
            not_ready
        );

        publish_mobile_models(&store, models::selected_indexing_models(true, true, false));
        let indexing_only = MobileModelReadiness {
            indexing: true,
            clip_text: false,
        };
        assert_eq!(
            mobile_model_readiness(&store, false, ModelFormat::Onnx),
            indexing_only
        );
        assert_eq!(
            mobile_model_readiness(&store, true, ModelFormat::Onnx),
            not_ready
        );

        let clip_text = clip_text_paths(&store);
        fs::create_dir_all(clip_text.model.parent().unwrap()).unwrap();
        fs::write(&clip_text.model, b"published").unwrap();
        assert_eq!(
            mobile_model_readiness(&store, false, ModelFormat::Onnx),
            indexing_only
        );
        fs::write(&clip_text.vocab, b"published").unwrap();
        let all_ready = MobileModelReadiness {
            indexing: true,
            clip_text: true,
        };
        assert_eq!(
            mobile_model_readiness(&store, false, ModelFormat::Onnx),
            all_ready
        );
        assert_eq!(
            mobile_model_readiness(&store, true, ModelFormat::Onnx),
            MobileModelReadiness {
                indexing: false,
                clip_text: true,
            }
        );

        publish_mobile_models(&store, models::selected_indexing_models(false, false, true));
        assert_eq!(
            mobile_model_readiness(&store, true, ModelFormat::Onnx),
            all_ready
        );
    }

    #[tokio::test]
    async fn mobile_download_reports_progress_for_each_selected_model() {
        let root = TempDir::new().unwrap();
        let store = AssetStore::new(root.path());
        publish_mobile_models(&store, Model::ALL);
        let downloaded = |indexing, clip_text, run_pets| {
            let store = &store;
            let legacy_dir = root.path();
            async move {
                let mut models = Vec::new();
                download_mobile_models(
                    store,
                    legacy_dir,
                    indexing,
                    clip_text,
                    run_pets,
                    ModelFormat::Onnx,
                    |update| {
                        if !models.contains(&update.model) {
                            models.push(update.model);
                        }
                    },
                )
                .await
                .unwrap();
                models
            }
        };

        assert_eq!(
            downloaded(true, false, false).await,
            ["face-detection", "face-embedding", "clip-image"]
        );
        assert_eq!(downloaded(false, true, true).await, ["clip-text"]);
        assert_eq!(
            downloaded(true, true, true).await,
            [
                "face-detection",
                "face-embedding",
                "clip-image",
                "pet-face-detection",
                "pet-body-detection",
                "pet-face-embedding-dog",
                "pet-face-embedding-cat",
                "pet-body-embedding-dog",
                "pet-body-embedding-cat",
                "clip-text",
            ]
        );
    }

    #[tokio::test]
    async fn mobile_ensure_returns_only_the_requested_published_paths() {
        let root = TempDir::new().unwrap();
        let store = AssetStore::new(root.path());
        let retired = root
            .path()
            .join("models_ente_io_mobilefacenet_opset15_onnx");
        fs::write(&retired, b"retired").unwrap();
        for model in models::selected_indexing_models(true, false, false) {
            fs::create_dir_all(store.asset_dir(&model_asset(model, ModelFormat::Onnx))).unwrap();
            fs::write(
                model_path(&store, model, ModelFormat::Onnx),
                b"trusted published bytes",
            )
            .unwrap();
        }
        let paths =
            ensure_indexing_models(&store, root.path(), true, false, false, ModelFormat::Onnx)
                .await
                .unwrap();
        assert_eq!(
            fs::read(paths.face_detection).unwrap(),
            b"trusted published bytes"
        );
        assert_eq!(
            fs::read(paths.face_embedding).unwrap(),
            b"trusted published bytes"
        );
        assert!(paths.clip_image.is_empty());
        assert!(paths.pet_face_detection.is_empty());
        assert!(!store.asset_dir(&clip_text_asset()).exists());
        assert_eq!(fs::read(retired).unwrap(), b"retired");
    }

    #[test]
    fn mobile_clip_readiness_keeps_model_only_admission() {
        let root = TempDir::new().unwrap();
        let store = AssetStore::new(root.path());
        let files = model_asset_spec(Model::ClipText, ModelFormat::Onnx).files;
        fs::write(
            &legacy_mobile_paths(root.path(), files[0].name)[0],
            b"model",
        )
        .unwrap();
        assert!(is_clip_text_available(&store, root.path(), false));
        assert!(!is_clip_text_available(&store, root.path(), true));
        fs::write(
            &legacy_mobile_paths(root.path(), files[1].name)[0],
            b"vocab",
        )
        .unwrap();
        assert!(is_clip_text_available(&store, root.path(), true));
    }

    #[test]
    fn catalog_keys_are_unique_and_prefix_free() {
        let root = Path::new("assets");
        let store = AssetStore::new(root);
        let paths = Model::ALL
            .map(|model| store.asset_dir(&model_asset(model, ModelFormat::Onnx)))
            .to_vec();
        for (index, path) in paths.iter().enumerate() {
            assert!(path.starts_with(root));
            for other in &paths[index + 1..] {
                assert_ne!(path, other);
                assert!(!path.starts_with(other));
                assert!(!other.starts_with(path));
            }
        }
    }

    #[test]
    fn test_model_pins_match_the_catalog() {
        let path = Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../../infra/ml/test/ml_indexing/assets.json");
        let contents = fs::read_to_string(&path).unwrap();
        let lock: serde_json::Value = serde_json::from_str(&contents).unwrap();
        for model in lock["models"].as_object().unwrap().values() {
            let name = model["file_name"].as_str().unwrap();
            let size = model["size"].as_u64().unwrap();
            let sha256 = model["sha256"].as_str().unwrap();
            let url = model["url"].as_str().unwrap();
            let (host, catalog_file) = [ModelFormat::Onnx, ModelFormat::LiteRt]
                .into_iter()
                .flat_map(|format| Model::ALL.map(|model| model_asset_spec(model, format)))
                .find_map(|spec| {
                    spec.files
                        .iter()
                        .find(|file| file.name == name)
                        .map(|file| (spec.host, file))
                })
                .unwrap_or_else(|| panic!("{name} is missing from the Photos model catalog"));
            assert_eq!(catalog_file.size, size, "{name}");
            assert_eq!(catalog_file.sha256, sha256, "{name}");
            assert_eq!(format!("{host}/{name}"), url, "{name}");
        }
    }

    #[test]
    fn litert_catalog_replaces_only_the_gpu_indexing_models_from_the_internal_host() {
        for model in Model::ALL {
            let onnx = model_asset_spec(model, ModelFormat::Onnx);
            let litert = model_asset_spec(model, ModelFormat::LiteRt);
            assert_eq!(onnx.host, PRODUCTION_MODEL_HOST);
            let litert_key = match model {
                Model::FaceDetection => "yolov5s_face_640_640_rawhead",
                Model::FaceEmbedding => "mobilefacenet_prelu_fp16w",
                Model::ClipImage => "mobileclip_s2_image_static_fp16w",
                _ => {
                    assert_eq!(litert.host, PRODUCTION_MODEL_HOST);
                    assert_eq!(litert.key, onnx.key);
                    continue;
                }
            };
            assert_eq!(litert.host, INTERNAL_MODEL_HOST);
            assert_eq!(litert.key, litert_key);
            assert_eq!(litert.files.len(), 1);
            assert_eq!(litert.files[0].name, format!("{litert_key}.tflite"));
        }
    }

    #[tokio::test]
    async fn desktop_migration_only_reuses_complete_verified_legacy_pairs() {
        for bytes in [
            [Some(b"model".as_slice()), Some(b"vocab".as_slice())],
            [None, None],
            [Some(b"model".as_slice()), None],
            [None, Some(b"vocab".as_slice())],
            [Some(b"shorter".as_slice()), Some(b"vocab".as_slice())],
            [Some(b"wrong".as_slice()), Some(b"vocab".as_slice())],
            [Some(b"model".as_slice()), Some(b"wrong".as_slice())],
        ] {
            let temp = TempDir::new().unwrap();
            let legacy = temp.path().join("models");
            fs::create_dir(&legacy).unwrap();
            let store = AssetStore::new(temp.path().join("assets"));
            let asset = mobile_test_asset();
            for (file, bytes) in MOBILE_TEST_FILES.iter().zip(bytes) {
                if let Some(bytes) = bytes {
                    fs::write(legacy.join(file.name), bytes).unwrap();
                }
            }

            let mut warnings = Vec::new();
            migrate_desktop_asset(&store, &legacy, &asset, MOBILE_TEST_FILES, &mut warnings)
                .unwrap();

            assert!(warnings.is_empty());
            let valid = bytes == [Some(b"model".as_slice()), Some(b"vocab".as_slice())];
            assert_eq!(store.is_downloaded(&asset), valid);
            if valid {
                store
                    .download(
                        std::slice::from_ref(&asset),
                        |_| {},
                        CancellationToken::default(),
                    )
                    .await
                    .unwrap();
                assert_desktop_test_pair(&store, &asset);
            } else {
                assert!(!store.asset_dir(&asset).exists());
            }
            for file in MOBILE_TEST_FILES {
                assert!(!legacy.join(file.name).exists());
            }
        }
    }

    #[test]
    fn desktop_catalog_migration_rejects_same_size_corruption_and_prunes_retired_files() {
        let temp = TempDir::new().unwrap();
        let legacy = temp.path().join("models");
        fs::create_dir(&legacy).unwrap();
        for model in [Model::FaceEmbedding, Model::ClipText] {
            for file in model_asset_spec(model, ModelFormat::Onnx).files {
                create_legacy_file(&legacy, file);
            }
        }
        fs::write(legacy.join(RETIRED_LEGACY_MODEL_FILES[0]), b"retired").unwrap();
        let store = AssetStore::new(temp.path().join("assets"));

        assert!(migrate_desktop_models(&store, &legacy).unwrap().is_empty());

        assert!(!store.is_downloaded(&model_asset(Model::ClipText, ModelFormat::Onnx)));
        assert!(!store.is_downloaded(&model_asset(Model::FaceEmbedding, ModelFormat::Onnx)));
        assert!(!legacy.exists());
    }

    #[test]
    fn desktop_valid_historical_cache_gets_a_catalogue_receipt_and_is_not_rehashed() {
        let temp = TempDir::new().unwrap();
        let store = AssetStore::new(temp.path());
        let asset = mobile_test_asset();
        write_desktop_test_pair(&store, &asset);
        let mut warnings = Vec::new();

        verify_desktop_asset(&store, &asset, MOBILE_TEST_FILES, &mut warnings).unwrap();

        let receipt = store.asset_dir(&asset).join(DESKTOP_VERIFICATION_RECEIPT);
        assert_eq!(
            fs::read_to_string(&receipt).unwrap(),
            desktop_verification_receipt(MOBILE_TEST_FILES)
        );
        fs::write(
            store.file_path(&asset, MOBILE_TEST_FILES[0].name).unwrap(),
            b"wrong",
        )
        .unwrap();
        verify_desktop_asset(&store, &asset, MOBILE_TEST_FILES, &mut warnings).unwrap();
        assert!(warnings.is_empty());
        assert!(store.is_downloaded(&asset));
        fs::remove_file(receipt).unwrap();
        verify_desktop_asset(&store, &asset, MOBILE_TEST_FILES, &mut warnings).unwrap();
        assert!(!store.is_downloaded(&asset));
        assert_eq!(
            warnings,
            [format!(
                "Removed invalid cached model at {}",
                store.asset_dir(&asset).display()
            )]
        );
        verify_desktop_asset(&store, &asset, MOBILE_TEST_FILES, &mut warnings).unwrap();
        assert_eq!(warnings.len(), 1);
    }

    #[test]
    fn desktop_receipt_write_failure_keeps_verified_bytes_and_retries() {
        let temp = TempDir::new().unwrap();
        let store = AssetStore::new(temp.path());
        let asset = mobile_test_asset();
        write_desktop_test_pair(&store, &asset);
        let receipt = store.asset_dir(&asset).join(DESKTOP_VERIFICATION_RECEIPT);
        fs::create_dir(&receipt).unwrap();
        let mut warnings = Vec::new();

        verify_desktop_asset(&store, &asset, MOBILE_TEST_FILES, &mut warnings).unwrap();

        assert_eq!(warnings.len(), 1);
        assert!(warnings[0].starts_with("Failed to record model verification for "));
        assert!(warnings[0].contains(&store.asset_dir(&asset).to_string_lossy().into_owned()));
        assert_desktop_test_pair(&store, &asset);
        fs::remove_dir(&receipt).unwrap();
        verify_desktop_asset(&store, &asset, MOBILE_TEST_FILES, &mut warnings).unwrap();
        assert_eq!(warnings.len(), 1);
        assert_eq!(
            fs::read_to_string(receipt).unwrap(),
            desktop_verification_receipt(MOBILE_TEST_FILES)
        );
    }

    #[tokio::test]
    async fn desktop_fatal_migration_error_preserves_warnings_from_earlier_model_removals() {
        let temp = TempDir::new().unwrap();
        let store = AssetStore::new(temp.path().join("assets"));
        let earlier = model_asset(Model::FaceDetection, ModelFormat::Onnx);
        let earlier_files = model_asset_spec(Model::FaceDetection, ModelFormat::Onnx).files;
        fs::create_dir_all(store.asset_dir(&earlier)).unwrap();
        create_legacy_file(&store.asset_dir(&earlier), &earlier_files[0]);
        let asset = model_asset(Model::FaceEmbedding, ModelFormat::Onnx);
        let files = model_asset_spec(Model::FaceEmbedding, ModelFormat::Onnx).files;
        let legacy = temp.path().join("missing-legacy");

        let error = store
            .download_with_staged_import(
                std::slice::from_ref(&asset),
                |_| {},
                CancellationToken::default(),
                |_, _| {
                    fs::create_dir_all(store.asset_dir(&asset)).unwrap();
                    create_legacy_file(&store.asset_dir(&asset), &files[0]);
                    let error = migrate_desktop_models(&store, &legacy).unwrap_err();
                    assert!(!store.is_downloaded(&earlier));
                    assert!(!store.asset_dir(&earlier).exists());
                    assert_eq!(
                        error.warnings,
                        [format!(
                            "Removed invalid cached model at {}",
                            store.asset_dir(&earlier).display()
                        )]
                    );
                    assert_eq!(error.path, store.asset_dir(&asset));
                    assert!(matches!(&error.source, AssetStoreError::Busy));
                    Err(DownloadError::Cancelled)
                },
            )
            .await
            .unwrap_err();
        assert!(matches!(error, DownloadError::Cancelled));

        assert_eq!(
            migrate_desktop_models(&store, &legacy).unwrap(),
            [format!(
                "Removed invalid cached model at {}",
                store.asset_dir(&asset).display()
            )]
        );
        assert!(!store.is_downloaded(&asset));
        assert!(migrate_desktop_models(&store, &legacy).unwrap().is_empty());
    }

    #[cfg(unix)]
    #[test]
    fn desktop_published_models_cleanup_legacy_duplicates_with_restricted_permissions() {
        use std::os::unix::fs::PermissionsExt;

        let temp = TempDir::new().unwrap();
        let store = AssetStore::new(temp.path().join("assets"));
        let asset = mobile_test_asset();
        let mut warnings = Vec::new();
        let legacy = temp.path().join("models");
        fs::create_dir(&legacy).unwrap();
        for (file, bytes) in MOBILE_TEST_FILES.iter().zip([b"model", b"vocab"]) {
            fs::write(legacy.join(file.name), bytes).unwrap();
        }
        let duplicate = legacy.join(MOBILE_TEST_FILES[0].name);
        fs::set_permissions(&duplicate, fs::Permissions::from_mode(0o000)).unwrap();
        write_desktop_test_pair(&store, &asset);
        verify_desktop_asset(&store, &asset, MOBILE_TEST_FILES, &mut warnings).unwrap();

        migrate_desktop_asset(&store, &legacy, &asset, MOBILE_TEST_FILES, &mut warnings).unwrap();

        assert!(
            MOBILE_TEST_FILES
                .iter()
                .all(|file| !legacy.join(file.name).exists())
        );
        assert!(warnings.is_empty());
        assert_desktop_test_pair(&store, &asset);
    }

    fn write_desktop_test_pair(store: &AssetStore, asset: &Asset) {
        fs::create_dir_all(store.asset_dir(asset)).unwrap();
        for (file, bytes) in MOBILE_TEST_FILES.iter().zip([b"model", b"vocab"]) {
            fs::write(store.file_path(asset, file.name).unwrap(), bytes).unwrap();
        }
    }

    fn assert_desktop_test_pair(store: &AssetStore, asset: &Asset) {
        assert!(store.is_downloaded(asset));
        for (file, bytes) in MOBILE_TEST_FILES.iter().zip([b"model", b"vocab"]) {
            assert_eq!(
                fs::read(store.file_path(asset, file.name).unwrap()).unwrap(),
                bytes
            );
        }
    }

    fn create_legacy_file(directory: &Path, file: &ModelAssetFile) {
        let handle = fs::File::create(directory.join(file.name)).unwrap();
        handle.set_len(file.size).unwrap();
    }
}
