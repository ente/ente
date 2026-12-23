use std::{
    collections::{BTreeSet, HashMap, HashSet},
    fs,
    path::{Component, Path, PathBuf},
    sync::{Mutex, PoisonError},
};

use anyhow::{Context, Result, bail};
use ente_assets::{Asset, AssetFile, AssetStore, download};
use ente_ml::{
    ModelPaths,
    error::MlError,
    indexing::{
        AnalyzeImageRequest, AnalyzeImageResult, ImageSource, analyze_image, init_ml_runtime,
        release_ml_runtime, set_litert_library_path,
    },
    types::FaceResult as RustFaceResult,
};
use flate2::read::GzDecoder;
use serde::Deserialize;
use url::Url;

const ASSET_LOCK_PATH: &str = "infra/ml/test/ml_indexing/assets.json";
const CLIP_EMBEDDING_DIM: usize = 512;
const FACE_EMBEDDING_DIM: usize = 192;
const FLOAT_TOLERANCE: f64 = 1e-8;
const PRINT_STATS_ENV: &str = "ENTE_ML_INDEXING_PRINT_STATS";
const TEST_THREAD_STACK_SIZE: usize = 64 * 1024 * 1024;
const CONCURRENT_CALLERS: usize = 2;

pub(crate) fn run_with_large_stack(
    name: &str,
    test: impl FnOnce() -> Result<()> + Send + 'static,
) -> Result<()> {
    let result = std::thread::Builder::new()
        .name(name.to_string())
        .stack_size(TEST_THREAD_STACK_SIZE)
        .spawn(test)
        .with_context(|| format!("spawn {name} thread"))?
        .join();

    match result {
        Ok(result) => result,
        Err(panic) => std::panic::resume_unwind(panic),
    }
}

pub(crate) fn fail_if_any(mut failures: Vec<String>, stats: &ComparisonStats) -> Result<()> {
    if failures.is_empty() {
        return Ok(());
    }

    failures.sort();
    let mut message = format!(
        "Rust ML indexing test failed with {} finding(s):\n{}",
        failures.len(),
        failures.join("\n")
    );
    if stats.has_observations() {
        message.push_str("\n\n");
        message.push_str(&stats.format_report());
    }

    bail!("{message}");
}

#[derive(Clone, Copy, Debug)]
pub(crate) enum InferenceEngine {
    Onnx,
    LiteRt,
}

#[derive(Default)]
pub(crate) struct ComparisonStats {
    files_compared: usize,
    faces_compared: usize,
    clip_cosine_distance: MetricStats,
    face_box_iou_error: MetricStats,
    face_embedding_cosine_distance: MetricStats,
    landmark_error: MetricStats,
    score_delta: MetricStats,
}

impl ComparisonStats {
    pub(crate) fn print_if_requested(&self, engine: InferenceEngine) {
        if should_print_stats() {
            println!("{engine:?} {}", self.format_report());
        }
    }

    fn record_file(&mut self) {
        self.files_compared += 1;
    }

    fn record_face(&mut self) {
        self.faces_compared += 1;
    }

    fn has_observations(&self) -> bool {
        self.files_compared > 0
    }

    fn format_report(&self) -> String {
        [
            "ML indexing Python comparison summary:".to_string(),
            format!(
                "files_compared={} faces_compared={}",
                self.files_compared, self.faces_compared
            ),
            self.clip_cosine_distance
                .format_line("clip_cosine_distance"),
            self.face_box_iou_error.format_line("face_box_iou_error"),
            self.face_embedding_cosine_distance
                .format_line("face_embedding_cosine_distance"),
            self.landmark_error.format_line("landmark_error"),
            self.score_delta.format_line("score_delta"),
        ]
        .join("\n")
    }
}

#[derive(Default)]
struct MetricStats {
    count: usize,
    max: Option<MetricObservation>,
    threshold: Option<f64>,
}

impl MetricStats {
    fn record(&mut self, file_id: &str, value: f64, threshold: f64) {
        self.count += 1;
        self.threshold = Some(threshold);
        let should_replace = match &self.max {
            Some(observation) => value > observation.value,
            None => true,
        };
        if should_replace {
            self.max = Some(MetricObservation {
                file_id: file_id.to_owned(),
                value,
            });
        }
    }

    fn format_line(&self, name: &str) -> String {
        let threshold = self
            .threshold
            .map(|value| format!("{value:.15}"))
            .unwrap_or_else(|| "n/a".to_string());
        match &self.max {
            Some(max) => format!(
                "{name}: count={} max={:.15} file={} threshold={}",
                self.count, max.value, max.file_id, threshold
            ),
            None => format!("{name}: count=0 max=n/a file=n/a threshold={threshold}"),
        }
    }
}

struct MetricObservation {
    file_id: String,
    value: f64,
}

fn should_print_stats() -> bool {
    let Ok(value) = std::env::var(PRINT_STATS_ENV) else {
        return false;
    };
    let value = value.trim();
    !(value.is_empty()
        || value == "0"
        || value.eq_ignore_ascii_case("false")
        || value.eq_ignore_ascii_case("no"))
}

pub(crate) struct MlIndexingTestContext {
    asset_lock: AssetLock,
    fixture_paths: Vec<PathBuf>,
    golden_results: HashMap<String, ComparableResult>,
    manifest: FixtureManifest,
    onnx_model_paths: ModelPaths,
    litert_model_paths: ModelPaths,
}

impl MlIndexingTestContext {
    pub(crate) async fn load() -> Result<Self> {
        let repo_root = repo_root()?;
        let asset_lock = load_asset_lock(&repo_root)?;
        let cache_dir = cache_dir(&repo_root);
        let store = AssetStore::new(&cache_dir);

        let manifest_path =
            resolve_document_asset(&store, "manifest", &asset_lock.manifest).await?;
        let golden_path =
            resolve_document_asset(&store, "python-golden", &asset_lock.python_golden).await?;
        let manifest = load_manifest(&manifest_path)?;
        let golden_results = load_golden_results(&golden_path)?;
        let fixture_paths = fetch_fixtures(&store, &asset_lock.fixture_base_url, &manifest).await?;

        init_onnx_runtime(&store, &asset_lock).await?;
        init_litert_runtime(&store, &asset_lock.litert_runtime).await?;

        let onnx_model_paths =
            resolve_model_paths(&store, &asset_lock.models, InferenceEngine::Onnx).await?;
        let litert_model_paths =
            resolve_model_paths(&store, &asset_lock.models, InferenceEngine::LiteRt).await?;

        Ok(Self {
            asset_lock,
            fixture_paths,
            golden_results,
            manifest,
            onnx_model_paths,
            litert_model_paths,
        })
    }

    pub(crate) fn prepare_runtime(&self, engine: InferenceEngine) -> PreparedMlRuntime {
        let model_paths = match engine {
            InferenceEngine::Onnx => self.onnx_model_paths.clone(),
            InferenceEngine::LiteRt => self.litert_model_paths.clone(),
        };
        init_ml_runtime(model_paths.clone());
        PreparedMlRuntime { model_paths }
    }

    pub(crate) fn validate_manifest_expectations(&self) -> Result<Vec<String>> {
        let mut failures = Vec::new();
        let manifest_ids = self.manifest_file_ids()?;
        for file_id in self.unsupported_decode_file_ids() {
            if !manifest_ids.contains(&file_id) {
                failures.push(format!(
                    "{file_id}: expected unsupported decode entry is not present in manifest"
                ));
            }
        }
        Ok(failures)
    }

    pub(crate) fn run_rust_indexing(
        &self,
        runtime: &PreparedMlRuntime,
        failures: &mut Vec<String>,
    ) -> Result<HashMap<String, ComparableResult>> {
        let expected_unsupported = self.unsupported_decode_file_ids();
        let requests = self
            .manifest
            .files
            .iter()
            .zip(&self.fixture_paths)
            .enumerate()
            .map(|(index, (fixture, image_path))| {
                let file_id = file_id_for_manifest_path(&fixture.path)?;
                let req = AnalyzeImageRequest {
                    file_id: (index + 1) as i64,
                    source: ImageSource::Path(image_path.to_string_lossy().into_owned()),
                    run_faces: true,
                    run_clip: true,
                    run_pets: false,
                    generate_face_crops: true,
                    model_paths: runtime.model_paths().clone(),
                };
                Ok((file_id, req))
            })
            .collect::<Result<Vec<_>>>()?;
        let mut rust_results = HashMap::new();

        for (file_id, result) in analyze_concurrently(requests)? {
            if expected_unsupported.contains(&file_id) {
                expect_decode_error(&file_id, result, failures);
                continue;
            }

            match result {
                Ok(result) => {
                    let face_count = result.faces.as_ref().map_or(0, Vec::len);
                    let crop_count = result
                        .face_crops
                        .as_ref()
                        .map_or(0, |crops| crops.iter().flatten().count());
                    if crop_count != face_count {
                        failures.push(format!(
                            "{file_id}: face crop count {crop_count} does not match face count {face_count}"
                        ));
                    }
                    match comparable_from_rust(&file_id, &result) {
                        Ok(comparable) => {
                            if rust_results.insert(file_id.clone(), comparable).is_some() {
                                failures.push(format!("{file_id}: duplicate Rust result"));
                            }
                        }
                        Err(error) => {
                            failures.push(format!("{file_id}: invalid Rust result: {error:#}"))
                        }
                    }
                }
                Err(error) => failures.push(format!("{file_id}: Rust ML indexing failed: {error}")),
            }
        }

        Ok(rust_results)
    }

    pub(crate) fn compare_with_python_goldens(
        &self,
        rust_results: &HashMap<String, ComparableResult>,
        failures: &mut Vec<String>,
        stats: &mut ComparisonStats,
    ) -> Result<()> {
        let expected_unsupported = self.unsupported_decode_file_ids();
        let supported_manifest_ids = self
            .manifest_file_ids()?
            .into_iter()
            .filter(|file_id| !expected_unsupported.contains(file_id))
            .collect::<BTreeSet<_>>();

        for file_id in &supported_manifest_ids {
            if !self.golden_results.contains_key(file_id) {
                failures.push(format!("{file_id}: missing from Python golden"));
            }
            if !rust_results.contains_key(file_id) {
                failures.push(format!("{file_id}: missing from Rust results"));
            }
        }

        for file_id in self.golden_results.keys() {
            if !supported_manifest_ids.contains(file_id) && !expected_unsupported.contains(file_id)
            {
                failures.push(format!(
                    "{file_id}: Python golden is not present in manifest"
                ));
            }
        }

        for file_id in &supported_manifest_ids {
            let Some(golden) = self.golden_results.get(file_id) else {
                continue;
            };
            let Some(rust) = rust_results.get(file_id) else {
                continue;
            };
            compare_results(
                file_id,
                golden,
                rust,
                &self.asset_lock.thresholds,
                failures,
                stats,
            );
        }

        Ok(())
    }

    #[cfg(test)]
    pub(crate) fn verify_corrupt_model(&self) -> Result<()> {
        use std::io::Write;

        let mut model = tempfile::NamedTempFile::new()?;
        model.write_all(b"not an ONNX protobuf")?;
        let model_path = model.path().to_string_lossy().into_owned();
        let unsupported = self.unsupported_decode_file_ids();
        let image_path = self
            .manifest
            .files
            .iter()
            .zip(&self.fixture_paths)
            .find_map(|(fixture, path)| {
                let file_id = file_id_for_manifest_path(&fixture.path).ok()?;
                (!unsupported.contains(&file_id)).then_some(path)
            })
            .context("find supported ML fixture")?;
        let mut model_paths = self.onnx_model_paths.clone();
        model_paths.face_detection = model_path.clone();

        let error = analyze_image(AnalyzeImageRequest {
            file_id: -1,
            source: ImageSource::Path(image_path.to_string_lossy().into_owned()),
            run_faces: true,
            run_clip: false,
            run_pets: false,
            generate_face_crops: false,
            model_paths,
        })
        .expect_err("invalid ONNX protobuf should fail");

        match error {
            MlError::CorruptModel(path) if path == model_path => Ok(()),
            error => bail!("invalid ONNX protobuf returned {error:?}"),
        }
    }

    fn manifest_file_ids(&self) -> Result<BTreeSet<String>> {
        let mut ids = BTreeSet::new();
        for file in &self.manifest.files {
            let file_id = file_id_for_manifest_path(&file.path)?;
            if !ids.insert(file_id.clone()) {
                bail!("manifest has duplicate file id: {file_id}");
            }
        }
        Ok(ids)
    }

    fn unsupported_decode_file_ids(&self) -> HashSet<String> {
        self.asset_lock
            .expected_unsupported_decode_file_ids
            .iter()
            .cloned()
            .collect()
    }
}

pub(crate) struct GoldenModelAsset {
    pub(crate) path: PathBuf,
    pub(crate) sha256: String,
}

pub(crate) struct GoldenTestAssets {
    pub(crate) face_detection: GoldenModelAsset,
    pub(crate) face_embedding: GoldenModelAsset,
    pub(crate) clip_image: GoldenModelAsset,
    pub(crate) clip_text: GoldenModelAsset,
    pub(crate) clip_text_vocab: PathBuf,
}

pub(crate) struct LiteRtGoldenModels {
    pub(crate) face_detection: GoldenModelAsset,
    pub(crate) face_embedding: GoldenModelAsset,
    pub(crate) clip_image: GoldenModelAsset,
}

impl LiteRtGoldenModels {
    pub(crate) async fn load() -> Result<Self> {
        let repo_root = repo_root()?;
        let models = load_asset_lock(&repo_root)?.models;
        let store = AssetStore::new(cache_dir(&repo_root));
        Ok(Self {
            face_detection: golden_model(
                &store,
                "face-detection-litert",
                &models.face_detection_litert,
            )
            .await?,
            face_embedding: golden_model(
                &store,
                "face-embedding-litert",
                &models.face_embedding_litert,
            )
            .await?,
            clip_image: golden_model(&store, "clip-image-litert", &models.clip_image_litert)
                .await?,
        })
    }
}

impl GoldenTestAssets {
    pub(crate) async fn load() -> Result<Self> {
        let repo_root = repo_root()?;
        let asset_lock = load_asset_lock(&repo_root)?;
        let cache_dir = cache_dir(&repo_root);
        let store = AssetStore::new(&cache_dir);

        init_onnx_runtime(&store, &asset_lock).await?;

        let models = &asset_lock.models;
        Ok(Self {
            face_detection: golden_model(&store, "face-detection", &models.face_detection).await?,
            face_embedding: golden_model(&store, "face-embedding", &models.face_embedding).await?,
            clip_image: golden_model(&store, "clip-image", &models.clip_image).await?,
            clip_text: golden_model(&store, "clip-text", &models.clip_text).await?,
            clip_text_vocab: resolve_model_asset(
                &store,
                "clip-text-vocab",
                &models.clip_text_vocab,
            )
            .await?,
        })
    }

    pub(crate) fn golden_data_path() -> Result<PathBuf> {
        Ok(PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("src/inference/golden_test/data.rs"))
    }
}

pub(crate) struct PreparedMlRuntime {
    model_paths: ModelPaths,
}

impl PreparedMlRuntime {
    fn model_paths(&self) -> &ModelPaths {
        &self.model_paths
    }
}

impl Drop for PreparedMlRuntime {
    fn drop(&mut self) {
        release_ml_runtime();
    }
}

#[derive(Debug, Deserialize)]
struct AssetLock {
    fixture_base_url: String,
    manifest: DocumentAsset,
    python_golden: DocumentAsset,
    onnx_runtime: OnnxRuntimeAssets,
    litert_runtime: LiteRtRuntimeAssets,
    models: ModelAssets,
    expected_unsupported_decode_file_ids: Vec<String>,
    thresholds: Thresholds,
}

#[derive(Debug, Deserialize)]
struct DocumentAsset {
    path: String,
    url: String,
    size: u64,
    sha256: String,
}

#[derive(Debug, Deserialize)]
struct OnnxRuntimeAssets {
    archives: HashMap<String, OnnxRuntimeArchive>,
}

#[derive(Debug, Deserialize)]
struct OnnxRuntimeArchive {
    url: String,
    size: u64,
    sha256: String,
    library_path: String,
    library_sha256: String,
}

#[derive(Debug, Deserialize)]
struct LiteRtRuntimeAssets {
    libraries: HashMap<String, LiteRtLibraryAsset>,
}

#[derive(Debug, Deserialize)]
struct LiteRtLibraryAsset {
    url: String,
    size: u64,
    sha256: String,
}

#[derive(Debug, Deserialize)]
struct ModelAssets {
    face_detection: ModelAsset,
    face_embedding: ModelAsset,
    clip_image: ModelAsset,
    face_detection_litert: ModelAsset,
    face_embedding_litert: ModelAsset,
    clip_image_litert: ModelAsset,
    clip_text: ModelAsset,
    clip_text_vocab: ModelAsset,
}

#[derive(Debug, Deserialize)]
struct ModelAsset {
    file_name: String,
    url: String,
    size: u64,
    sha256: String,
}

#[derive(Clone, Copy, Debug, Deserialize)]
struct Thresholds {
    clip_cosine_distance: f64,
    face_embedding_cosine_distance: f64,
    box_iou: f64,
    face_duplicate_iou: f64,
    face_match_iou_floor: f64,
    landmark_error: f64,
    score_delta: f64,
    min_face_score_for_comparison: f64,
    embedding_norm_tolerance: f64,
}

#[derive(Debug, Deserialize)]
struct FixtureManifest {
    files: Vec<FixtureFile>,
}

#[derive(Debug, Deserialize)]
struct FixtureFile {
    path: String,
    size: u64,
    sha256: String,
}

#[derive(Clone, Debug, Deserialize)]
pub(crate) struct ComparableResult {
    file_id: String,
    clip: ComparableClip,
    faces: Vec<ComparableFace>,
}

#[derive(Clone, Debug, Deserialize)]
struct ComparableClip {
    embedding: Vec<f64>,
}

#[derive(Clone, Debug, Deserialize)]
struct ComparableFace {
    #[serde(rename = "box")]
    box_xywh: [f64; 4],
    landmarks: Vec<[f64; 2]>,
    score: f64,
    embedding: Vec<f64>,
}

pub(crate) async fn load_onnx_runtime() -> Result<()> {
    let repo_root = repo_root()?;
    let asset_lock = load_asset_lock(&repo_root)?;
    let store = AssetStore::new(cache_dir(&repo_root));
    init_onnx_runtime(&store, &asset_lock).await
}

pub(crate) fn asset_cache_dir() -> Result<PathBuf> {
    Ok(cache_dir(&repo_root()?))
}

async fn init_onnx_runtime(store: &AssetStore, asset_lock: &AssetLock) -> Result<()> {
    let onnx_runtime_library =
        resolve_onnx_runtime_library(store, &asset_lock.onnx_runtime).await?;
    let _ = ort::init_from(&onnx_runtime_library).context("load ONNX Runtime dynamic library")?;
    Ok(())
}

fn repo_root() -> Result<PathBuf> {
    let manifest_dir = PathBuf::from(env!("CARGO_MANIFEST_DIR"));
    manifest_dir
        .parent()
        .and_then(Path::parent)
        .and_then(Path::parent)
        .map(Path::to_path_buf)
        .context("resolve repository root from CARGO_MANIFEST_DIR")
}

fn cache_dir(repo_root: &Path) -> PathBuf {
    repo_root.join("rust/.cache/assets")
}

fn load_asset_lock(repo_root: &Path) -> Result<AssetLock> {
    let path = repo_root.join(ASSET_LOCK_PATH);
    let payload =
        fs::read_to_string(&path).with_context(|| format!("read asset lock {}", path.display()))?;
    serde_json::from_str(&payload).with_context(|| format!("parse asset lock {}", path.display()))
}

fn load_manifest(path: &Path) -> Result<FixtureManifest> {
    let payload =
        fs::read_to_string(path).with_context(|| format!("read manifest {}", path.display()))?;
    let manifest: FixtureManifest = serde_json::from_str(&payload)
        .with_context(|| format!("parse manifest {}", path.display()))?;
    if manifest.files.is_empty() {
        bail!("manifest has no files: {}", path.display());
    }
    Ok(manifest)
}

fn load_golden_results(path: &Path) -> Result<HashMap<String, ComparableResult>> {
    let payload =
        fs::read_to_string(path).with_context(|| format!("read golden {}", path.display()))?;
    let document: ResultsDocument = serde_json::from_str(&payload)
        .with_context(|| format!("parse golden {}", path.display()))?;
    if document.results.is_empty() {
        bail!("golden has no results: {}", path.display());
    }

    let mut results = HashMap::new();
    for result in document.results {
        if results.insert(result.file_id.clone(), result).is_some() {
            bail!("Python golden has duplicate file_id");
        }
    }
    Ok(results)
}

#[derive(Clone, Debug, Deserialize)]
struct ResultsDocument {
    results: Vec<ComparableResult>,
}

fn file_id_for_manifest_path(path: &str) -> Result<String> {
    Path::new(path)
        .file_name()
        .and_then(|file_name| file_name.to_str())
        .map(ToOwned::to_owned)
        .with_context(|| format!("derive file_id from manifest path '{path}'"))
}

async fn resolve_document_asset(
    store: &AssetStore,
    label: &str,
    asset: &DocumentAsset,
) -> Result<PathBuf> {
    download_file(
        store,
        "documents",
        label,
        &file_id_for_manifest_path(&asset.path)?,
        &asset.url,
        asset.size,
        &asset.sha256,
    )
    .await
}

fn fixture_url(fixture_base_url: &str, path: &str) -> Result<String> {
    Ok(Url::parse(fixture_base_url)
        .with_context(|| format!("parse fixture base URL '{fixture_base_url}'"))?
        .join(path)
        .with_context(|| format!("join fixture URL for {path}"))?
        .to_string())
}

async fn fetch_fixtures(
    store: &AssetStore,
    fixture_base_url: &str,
    manifest: &FixtureManifest,
) -> Result<Vec<PathBuf>> {
    let mut paths = Vec::with_capacity(manifest.files.len());
    for fixture in &manifest.files {
        let label = file_id_for_manifest_path(&fixture.path)?;
        paths.push(
            download_file(
                store,
                "fixtures",
                &label,
                &label,
                &fixture_url(fixture_base_url, &fixture.path)?,
                fixture.size,
                &fixture.sha256,
            )
            .await?,
        );
    }
    Ok(paths)
}

async fn init_litert_runtime(store: &AssetStore, assets: &LiteRtRuntimeAssets) -> Result<()> {
    let target_key = runtime_target_key()?;
    let library = assets.libraries.get(&target_key).with_context(|| {
        format!("no LiteRT library for target '{target_key}' in {ASSET_LOCK_PATH}")
    })?;
    let library_path = download_file(
        store,
        "litert-runtime",
        &target_key,
        &url_file_name(&library.url)?,
        &library.url,
        library.size,
        &library.sha256,
    )
    .await?;
    set_litert_library_path(library_path);
    Ok(())
}

async fn resolve_onnx_runtime_library(
    store: &AssetStore,
    assets: &OnnxRuntimeAssets,
) -> Result<PathBuf> {
    let target_key = runtime_target_key()?;
    let archive = assets.archives.get(&target_key).with_context(|| {
        let supported = assets
            .archives
            .keys()
            .map(String::as_str)
            .collect::<Vec<_>>()
            .join(", ");
        format!(
            "no ONNX Runtime asset for target '{target_key}' in {ASSET_LOCK_PATH}; supported: {supported}"
        )
    })?;

    let archive_name = url_file_name(&archive.url)?;
    let archive_path = download_file(
        store,
        "onnx-runtime",
        &target_key,
        &archive_name,
        &archive.url,
        archive.size,
        &archive.sha256,
    )
    .await?;

    let library_name = file_id_for_manifest_path(&archive.library_path)?;
    let library_target = archive_path
        .parent()
        .context("ONNX Runtime archive has no parent directory")?
        .join(library_name);
    if library_target.is_file()
        && verify_file_sha256(
            &library_target,
            &archive.library_sha256,
            "onnx-runtime-library",
        )
        .is_ok()
    {
        return Ok(library_target);
    }

    extract_tgz_member(
        &archive_path,
        &archive.library_path,
        &library_target,
        &archive.library_sha256,
    )
    .with_context(|| format!("extract ONNX Runtime library for {target_key}"))?;
    Ok(library_target)
}

fn runtime_target_key() -> Result<String> {
    match (std::env::consts::OS, std::env::consts::ARCH) {
        ("linux", "x86_64") => Ok("x86_64-unknown-linux-gnu".to_string()),
        ("linux", "aarch64") => Ok("aarch64-unknown-linux-gnu".to_string()),
        ("macos", "aarch64") => Ok("aarch64-apple-darwin".to_string()),
        (os, arch) => {
            bail!("unsupported inference runtime target for ML indexing test: {arch}-{os}")
        }
    }
}

fn url_file_name(url: &str) -> Result<String> {
    Url::parse(url)
        .with_context(|| format!("parse asset URL '{url}'"))?
        .path_segments()
        .and_then(Iterator::last)
        .filter(|segment| !segment.is_empty())
        .map(ToOwned::to_owned)
        .with_context(|| format!("derive file name from URL '{url}'"))
}

fn extract_tgz_member(
    archive_path: &Path,
    member_path: &str,
    target: &Path,
    expected_sha256: &str,
) -> Result<()> {
    let expected_member = Path::new(member_path);
    if expected_member.is_absolute()
        || expected_member
            .components()
            .any(|component| !matches!(component, Component::CurDir | Component::Normal(_)))
    {
        bail!("archive member path must be relative: {member_path}");
    }

    let parent = target
        .parent()
        .with_context(|| format!("resolve parent for {}", target.display()))?;
    fs::create_dir_all(parent)
        .with_context(|| format!("create cache directory {}", parent.display()))?;

    let archive_file = fs::File::open(archive_path)
        .with_context(|| format!("open archive {}", archive_path.display()))?;
    let decoder = GzDecoder::new(archive_file);
    let mut archive = tar::Archive::new(decoder);
    for entry in archive.entries().context("read tgz entries")? {
        let mut entry = entry.context("read tgz entry")?;
        let entry_path = entry.path().context("read tgz entry path")?;
        if entry_path.as_ref() != expected_member {
            continue;
        }
        if !entry.header().entry_type().is_file() {
            bail!("archive member is not a regular file: {member_path}");
        }
        let temporary = PathBuf::from(format!("{}.tmp", target.display()));
        let _ = fs::remove_file(&temporary);
        let result: Result<()> = (|| {
            entry
                .unpack(&temporary)
                .with_context(|| format!("unpack {member_path} to {}", temporary.display()))?;
            verify_file_sha256(&temporary, expected_sha256, "onnx-runtime-library")?;
            let _ = fs::remove_file(target);
            fs::rename(&temporary, target)
                .with_context(|| format!("publish {}", target.display()))?;
            Ok(())
        })();
        if result.is_err() {
            let _ = fs::remove_file(temporary);
        }
        result?;
        return Ok(());
    }

    bail!(
        "archive {} did not contain expected member {member_path}",
        archive_path.display()
    );
}

async fn resolve_model_paths(
    store: &AssetStore,
    models: &ModelAssets,
    engine: InferenceEngine,
) -> Result<ModelPaths> {
    let [face_detection, face_embedding, clip_image] = match engine {
        InferenceEngine::Onnx => [
            ("face-detection", &models.face_detection),
            ("face-embedding", &models.face_embedding),
            ("clip-image", &models.clip_image),
        ],
        InferenceEngine::LiteRt => [
            ("face-detection-litert", &models.face_detection_litert),
            ("face-embedding-litert", &models.face_embedding_litert),
            ("clip-image-litert", &models.clip_image_litert),
        ],
    };
    let resolve = |(label, asset)| async move {
        resolve_model_asset(store, label, asset)
            .await
            .map(|path| path.to_string_lossy().into_owned())
    };

    Ok(ModelPaths {
        face_detection: resolve(face_detection).await?,
        face_embedding: resolve(face_embedding).await?,
        clip_image: resolve(clip_image).await?,
        ..ModelPaths::default()
    })
}

async fn golden_model(
    store: &AssetStore,
    label: &str,
    model: &ModelAsset,
) -> Result<GoldenModelAsset> {
    Ok(GoldenModelAsset {
        path: download_file(
            store,
            "models",
            label,
            &model.file_name,
            &model.url,
            model.size,
            &model.sha256,
        )
        .await?,
        sha256: model.sha256.clone(),
    })
}

async fn resolve_model_asset(
    store: &AssetStore,
    label: &str,
    asset: &ModelAsset,
) -> Result<PathBuf> {
    download_file(
        store,
        "models",
        label,
        &asset.file_name,
        &asset.url,
        asset.size,
        &asset.sha256,
    )
    .await
}

async fn download_file(
    store: &AssetStore,
    namespace: &str,
    key: &str,
    name: &str,
    url: &str,
    size: u64,
    expected_sha256: &str,
) -> Result<PathBuf> {
    let sha256 = normalize_sha256(expected_sha256);
    let asset = Asset::file(
        vec![namespace.to_string(), key.to_string(), sha256.clone()],
        AssetFile {
            name: name.to_string(),
            url: url.to_string(),
            size,
            sha256,
        },
    )
    .with_context(|| format!("define asset {namespace}/{key}/{name}"))?;
    store
        .download(
            std::slice::from_ref(&asset),
            |_| {},
            download::CancellationToken::default(),
        )
        .await
        .with_context(|| format!("download {name} from {url}"))?;
    store
        .file_path(&asset, name)
        .context("downloaded asset has no declared file")
}

fn verify_file_sha256(path: &Path, expected_sha256: &str, label: &str) -> Result<()> {
    let actual_sha256 =
        download::sha256_file(path).with_context(|| format!("hash {}", path.display()))?;
    let expected_sha256 = normalize_sha256(expected_sha256);
    if actual_sha256 != expected_sha256 {
        bail!(
            "{label} SHA-256 mismatch at {}: expected {}, got {}",
            path.display(),
            expected_sha256,
            actual_sha256
        );
    }
    Ok(())
}

fn normalize_sha256(value: &str) -> String {
    value.trim().to_ascii_lowercase()
}

fn analyze_concurrently(
    requests: Vec<(String, AnalyzeImageRequest)>,
) -> Result<Vec<(String, Result<AnalyzeImageResult, MlError>)>> {
    let queue = Mutex::new(requests.into_iter());
    let next_request = || queue.lock().unwrap_or_else(PoisonError::into_inner).next();
    std::thread::scope(|scope| {
        let callers = (0..CONCURRENT_CALLERS)
            .map(|index| {
                std::thread::Builder::new()
                    .name(format!("ml-indexing-caller-{index}"))
                    .stack_size(TEST_THREAD_STACK_SIZE)
                    .spawn_scoped(scope, || {
                        let mut outcomes = Vec::new();
                        while let Some((file_id, req)) = next_request() {
                            outcomes.push((file_id, analyze_image(req)));
                        }
                        outcomes
                    })
                    .context("spawn ML indexing caller thread")
            })
            .collect::<Result<Vec<_>>>()?;
        let mut outcomes = Vec::new();
        for caller in callers {
            match caller.join() {
                Ok(caller_outcomes) => outcomes.extend(caller_outcomes),
                Err(panic) => std::panic::resume_unwind(panic),
            }
        }
        Ok(outcomes)
    })
}

fn expect_decode_error(
    file_id: &str,
    result: Result<AnalyzeImageResult, MlError>,
    failures: &mut Vec<String>,
) {
    match result {
        Err(MlError::Decode(_) | MlError::UnsupportedImage(_) | MlError::ImageTooLarge(_)) => {}
        Err(error) => failures.push(format!(
            "{file_id}: expected decode error, got different ML error: {error}"
        )),
        Ok(_) => failures.push(format!(
            "{file_id}: expected decode error, but Rust ML indexing succeeded"
        )),
    }
}

fn comparable_from_rust(file_id: &str, result: &AnalyzeImageResult) -> Result<ComparableResult> {
    let clip = result
        .clip
        .as_ref()
        .context("missing CLIP result")?
        .embedding
        .iter()
        .map(|value| *value as f64)
        .collect();
    let faces = result
        .faces
        .as_ref()
        .context("missing face results")?
        .iter()
        .map(comparable_face_from_rust)
        .collect();

    Ok(ComparableResult {
        file_id: file_id.to_owned(),
        clip: ComparableClip { embedding: clip },
        faces,
    })
}

fn comparable_face_from_rust(face: &RustFaceResult) -> ComparableFace {
    let [x_min, y_min, x_max, y_max] = face.detection.box_xyxy;
    ComparableFace {
        box_xywh: [
            x_min as f64,
            y_min as f64,
            (x_max - x_min).max(0.0) as f64,
            (y_max - y_min).max(0.0) as f64,
        ],
        landmarks: face
            .detection
            .keypoints
            .iter()
            .map(|point| [point[0] as f64, point[1] as f64])
            .collect(),
        score: face.detection.score as f64,
        embedding: face.embedding.iter().map(|value| *value as f64).collect(),
    }
}

fn compare_results(
    file_id: &str,
    reference: &ComparableResult,
    candidate: &ComparableResult,
    thresholds: &Thresholds,
    failures: &mut Vec<String>,
    stats: &mut ComparisonStats,
) {
    stats.record_file();
    validate_result(file_id, "python golden", reference, thresholds, failures);
    validate_result(file_id, "rust", candidate, thresholds, failures);

    match cosine_distance(&reference.clip.embedding, &candidate.clip.embedding) {
        Ok(distance) => {
            stats
                .clip_cosine_distance
                .record(file_id, distance, thresholds.clip_cosine_distance);
            if distance > thresholds.clip_cosine_distance {
                failures.push(format!(
                    "{file_id}: CLIP cosine distance {distance:.6} exceeded threshold {:.6}",
                    thresholds.clip_cosine_distance
                ));
            }
        }
        Err(error) => failures.push(format!("{file_id}: CLIP cosine distance failed: {error:#}")),
    }

    let reference_faces = dedupe_faces(&reference.faces, thresholds.face_duplicate_iou);
    let candidate_faces = dedupe_faces(&candidate.faces, thresholds.face_duplicate_iou);
    let all_matches = match_faces(
        &reference_faces,
        &candidate_faces,
        thresholds.face_match_iou_floor,
    );

    let matched_reference_indices: BTreeSet<usize> = all_matches
        .iter()
        .map(|face_match| face_match.reference_index)
        .collect();
    let matched_candidate_indices: BTreeSet<usize> = all_matches
        .iter()
        .map(|face_match| face_match.candidate_index)
        .collect();
    let relevant_matches: Vec<FaceMatch> = all_matches
        .iter()
        .copied()
        .filter(|face_match| {
            reference_faces[face_match.reference_index].score
                >= thresholds.min_face_score_for_comparison
                || candidate_faces[face_match.candidate_index].score
                    >= thresholds.min_face_score_for_comparison
        })
        .collect();

    let unmatched_reference_indices: Vec<usize> = reference_faces
        .iter()
        .enumerate()
        .filter_map(|(index, face)| {
            (face.score >= thresholds.min_face_score_for_comparison
                && !matched_reference_indices.contains(&index))
            .then_some(index)
        })
        .collect();
    let unmatched_candidate_indices: Vec<usize> = candidate_faces
        .iter()
        .enumerate()
        .filter_map(|(index, face)| {
            (face.score >= thresholds.min_face_score_for_comparison
                && !matched_candidate_indices.contains(&index))
            .then_some(index)
        })
        .collect();

    let comparable_reference_indices: BTreeSet<usize> = relevant_matches
        .iter()
        .map(|face_match| face_match.reference_index)
        .chain(unmatched_reference_indices.iter().copied())
        .collect();
    let comparable_candidate_indices: BTreeSet<usize> = relevant_matches
        .iter()
        .map(|face_match| face_match.candidate_index)
        .chain(unmatched_candidate_indices.iter().copied())
        .collect();

    if comparable_reference_indices.len() != comparable_candidate_indices.len() {
        failures.push(format!(
            "{file_id}: comparable face count mismatch: python={} rust={}",
            comparable_reference_indices.len(),
            comparable_candidate_indices.len()
        ));
    }

    let expected_match_count = comparable_reference_indices
        .len()
        .min(comparable_candidate_indices.len());
    if relevant_matches.len() != expected_match_count {
        failures.push(format!(
            "{file_id}: matched comparable face count mismatch: matched={} expected={}",
            relevant_matches.len(),
            expected_match_count
        ));
    }

    for index in unmatched_reference_indices {
        failures.push(format!(
            "{file_id}: unmatched high-score python face {}",
            describe_face(&reference_faces[index])
        ));
    }
    for index in unmatched_candidate_indices {
        failures.push(format!(
            "{file_id}: unmatched high-score Rust face {}",
            describe_face(&candidate_faces[index])
        ));
    }

    for face_match in relevant_matches {
        stats.record_face();
        let reference_face = &reference_faces[face_match.reference_index];
        let candidate_face = &candidate_faces[face_match.candidate_index];
        let face_box_iou_error = (thresholds.box_iou - face_match.iou).max(0.0);
        stats
            .face_box_iou_error
            .record(file_id, face_box_iou_error, 0.0);

        if face_match.iou < thresholds.box_iou {
            failures.push(format!(
                "{file_id}: face box IoU {iou:.6} below threshold {threshold:.6}; python={python} rust={rust}",
                iou = face_match.iou,
                threshold = thresholds.box_iou,
                python = describe_face(reference_face),
                rust = describe_face(candidate_face)
            ));
        }

        match landmark_error(&reference_face.landmarks, &candidate_face.landmarks) {
            Ok(error) => {
                stats
                    .landmark_error
                    .record(file_id, error, thresholds.landmark_error);
                if error > thresholds.landmark_error {
                    failures.push(format!(
                        "{file_id}: landmark error {error:.6} exceeded threshold {:.6}",
                        thresholds.landmark_error
                    ));
                }
            }
            Err(error) => {
                failures.push(format!("{file_id}: landmark comparison failed: {error:#}"))
            }
        }

        let score_delta = (reference_face.score - candidate_face.score).abs();
        stats
            .score_delta
            .record(file_id, score_delta, thresholds.score_delta);
        if score_delta > thresholds.score_delta {
            failures.push(format!(
                "{file_id}: face score delta {score_delta:.6} exceeded threshold {:.6}",
                thresholds.score_delta
            ));
        }

        match cosine_distance(&reference_face.embedding, &candidate_face.embedding) {
            Ok(distance) => {
                stats.face_embedding_cosine_distance.record(
                    file_id,
                    distance,
                    thresholds.face_embedding_cosine_distance,
                );
                if distance > thresholds.face_embedding_cosine_distance {
                    failures.push(format!(
                        "{file_id}: face embedding cosine distance {distance:.6} exceeded threshold {:.6}",
                        thresholds.face_embedding_cosine_distance
                    ));
                }
            }
            Err(error) => failures.push(format!(
                "{file_id}: face embedding cosine distance failed: {error:#}"
            )),
        }
    }
}

fn validate_result(
    file_id: &str,
    label: &str,
    result: &ComparableResult,
    thresholds: &Thresholds,
    failures: &mut Vec<String>,
) {
    validate_embedding(
        file_id,
        label,
        "clip.embedding",
        &result.clip.embedding,
        CLIP_EMBEDDING_DIM,
        thresholds.embedding_norm_tolerance,
        failures,
    );

    for (index, face) in result.faces.iter().enumerate() {
        validate_box(file_id, label, index, &face.box_xywh, failures);
        if !face.score.is_finite() {
            failures.push(format!(
                "{file_id}: {label} faces[{index}].score is not finite"
            ));
        }
        if face.landmarks.len() != 5 {
            failures.push(format!(
                "{file_id}: {label} faces[{index}].landmarks has len {}, expected 5",
                face.landmarks.len()
            ));
        }
        for (landmark_index, landmark) in face.landmarks.iter().enumerate() {
            for (axis, value) in landmark.iter().enumerate() {
                if !value.is_finite() || *value < 0.0 || *value > 1.0 {
                    failures.push(format!(
                        "{file_id}: {label} faces[{index}].landmarks[{landmark_index}][{axis}] is outside [0, 1]: {value}"
                    ));
                }
            }
        }
        validate_embedding(
            file_id,
            label,
            &format!("faces[{index}].embedding"),
            &face.embedding,
            FACE_EMBEDDING_DIM,
            thresholds.embedding_norm_tolerance,
            failures,
        );
    }
}

fn validate_box(
    file_id: &str,
    label: &str,
    index: usize,
    box_xywh: &[f64; 4],
    failures: &mut Vec<String>,
) {
    let [x, y, width, height] = *box_xywh;
    if !box_xywh.iter().all(|value| value.is_finite()) {
        failures.push(format!(
            "{file_id}: {label} faces[{index}].box has non-finite values: {box_xywh:?}"
        ));
        return;
    }
    if width < 0.0 || height < 0.0 {
        failures.push(format!(
            "{file_id}: {label} faces[{index}].box has negative size: {box_xywh:?}"
        ));
    }
    if x < 0.0 || y < 0.0 || x + width > 1.0 + FLOAT_TOLERANCE || y + height > 1.0 + FLOAT_TOLERANCE
    {
        failures.push(format!(
            "{file_id}: {label} faces[{index}].box is outside [0, 1]: {box_xywh:?}"
        ));
    }
}

fn validate_embedding(
    file_id: &str,
    label: &str,
    field: &str,
    values: &[f64],
    expected_len: usize,
    norm_tolerance: f64,
    failures: &mut Vec<String>,
) {
    if values.len() != expected_len {
        failures.push(format!(
            "{file_id}: {label} {field} has len {}, expected {expected_len}",
            values.len()
        ));
        return;
    }
    if let Some((index, value)) = values
        .iter()
        .enumerate()
        .find(|(_, value)| !value.is_finite())
    {
        failures.push(format!(
            "{file_id}: {label} {field}[{index}] is not finite: {value}"
        ));
        return;
    }

    let norm = l2_norm(values);
    if norm <= FLOAT_TOLERANCE {
        failures.push(format!("{file_id}: {label} {field} is a zero vector"));
    } else if (norm - 1.0).abs() > norm_tolerance {
        failures.push(format!(
            "{file_id}: {label} {field} is not L2-normalized: norm={norm:.6}"
        ));
    }
}

#[derive(Clone, Copy, Debug)]
struct FaceMatch {
    reference_index: usize,
    candidate_index: usize,
    iou: f64,
}

fn dedupe_faces(faces: &[ComparableFace], min_iou_for_duplicate: f64) -> Vec<ComparableFace> {
    let mut sorted_faces: Vec<(usize, &ComparableFace)> = faces.iter().enumerate().collect();
    sorted_faces.sort_by(|left, right| {
        right
            .1
            .score
            .total_cmp(&left.1.score)
            .then_with(|| left.0.cmp(&right.0))
    });

    let mut kept: Vec<(usize, &ComparableFace)> = Vec::new();
    for (index, face) in sorted_faces {
        if kept.iter().any(|(_, kept_face)| {
            box_iou(&face.box_xywh, &kept_face.box_xywh) >= min_iou_for_duplicate
        }) {
            continue;
        }
        kept.push((index, face));
    }

    kept.sort_by_key(|(index, _)| *index);
    kept.into_iter().map(|(_, face)| face.clone()).collect()
}

fn match_faces(
    reference_faces: &[ComparableFace],
    candidate_faces: &[ComparableFace],
    min_iou_for_match: f64,
) -> Vec<FaceMatch> {
    let mut pairs = Vec::new();
    for (reference_index, reference_face) in reference_faces.iter().enumerate() {
        for (candidate_index, candidate_face) in candidate_faces.iter().enumerate() {
            pairs.push((
                box_iou(&reference_face.box_xywh, &candidate_face.box_xywh),
                reference_index,
                candidate_index,
            ));
        }
    }
    pairs.sort_by(|left, right| {
        right
            .0
            .total_cmp(&left.0)
            .then_with(|| left.1.cmp(&right.1))
            .then_with(|| left.2.cmp(&right.2))
    });

    let mut used_reference = HashSet::new();
    let mut used_candidate = HashSet::new();
    let mut matches = Vec::new();
    for (iou, reference_index, candidate_index) in pairs {
        if iou < min_iou_for_match {
            break;
        }
        if used_reference.contains(&reference_index) || used_candidate.contains(&candidate_index) {
            continue;
        }
        used_reference.insert(reference_index);
        used_candidate.insert(candidate_index);
        matches.push(FaceMatch {
            reference_index,
            candidate_index,
            iou,
        });
    }

    matches.sort_by(|left, right| {
        left.reference_index
            .cmp(&right.reference_index)
            .then_with(|| left.candidate_index.cmp(&right.candidate_index))
    });
    matches
}

fn box_iou(left: &[f64; 4], right: &[f64; 4]) -> f64 {
    let [left_x, left_y, left_width, left_height] = *left;
    let [right_x, right_y, right_width, right_height] = *right;

    let left_x2 = left_x + left_width;
    let left_y2 = left_y + left_height;
    let right_x2 = right_x + right_width;
    let right_y2 = right_y + right_height;

    let inter_x1 = left_x.max(right_x);
    let inter_y1 = left_y.max(right_y);
    let inter_x2 = left_x2.min(right_x2);
    let inter_y2 = left_y2.min(right_y2);

    let inter_width = (inter_x2 - inter_x1).max(0.0);
    let inter_height = (inter_y2 - inter_y1).max(0.0);
    let inter_area = inter_width * inter_height;
    let left_area = (left_width * left_height).max(0.0);
    let right_area = (right_width * right_height).max(0.0);
    let denominator = left_area + right_area - inter_area;
    if denominator <= 0.0 {
        return 0.0;
    }
    inter_area / denominator
}

fn landmark_error(left: &[[f64; 2]], right: &[[f64; 2]]) -> Result<f64> {
    if left.len() != right.len() {
        bail!(
            "landmark count mismatch: python={} rust={}",
            left.len(),
            right.len()
        );
    }
    if left.is_empty() {
        return Ok(0.0);
    }

    let total = left
        .iter()
        .zip(right.iter())
        .map(|(left_point, right_point)| {
            let dx = left_point[0] - right_point[0];
            let dy = left_point[1] - right_point[1];
            (dx * dx + dy * dy).sqrt()
        })
        .sum::<f64>();
    Ok(total / left.len() as f64)
}

fn cosine_distance(left: &[f64], right: &[f64]) -> Result<f64> {
    if left.len() != right.len() {
        bail!(
            "cosine distance vector dimension mismatch: left={} right={}",
            left.len(),
            right.len()
        );
    }

    let dot = left
        .iter()
        .zip(right.iter())
        .map(|(left_value, right_value)| left_value * right_value)
        .sum::<f64>();
    let denominator = l2_norm(left) * l2_norm(right);
    if denominator <= FLOAT_TOLERANCE {
        bail!("cosine distance cannot be computed for zero vectors");
    }
    let similarity = (dot / denominator).clamp(-1.0, 1.0);
    Ok(1.0 - similarity)
}

fn l2_norm(values: &[f64]) -> f64 {
    values.iter().map(|value| value * value).sum::<f64>().sqrt()
}

fn describe_face(face: &ComparableFace) -> String {
    format!(
        "score={:.4} box=[{:.4}, {:.4}, {:.4}, {:.4}]",
        face.score, face.box_xywh[0], face.box_xywh[1], face.box_xywh[2], face.box_xywh[3]
    )
}
