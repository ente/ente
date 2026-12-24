#![cfg(feature = "ml-assets")]

#[expect(
    dead_code,
    reason = "Indexing tests do not use the golden-generation and OCR helpers"
)]
mod support;

use anyhow::{Context, Result};
use ente_ml::indexing::{RunClipTextRequest, release_clip_text_model, run_clip_text};
use support::ml_indexing::{
    ComparisonStats, GoldenTestAssets, InferenceEngine, MlIndexingTestContext, fail_if_any,
    run_with_large_stack,
};

#[tokio::test]
async fn rust_ml_matches_python_goldens() -> Result<()> {
    let context = MlIndexingTestContext::load().await?;
    run_with_large_stack("rust_ml_matches_python_goldens", move || {
        run_ml_indexing_test(context)
    })
}

fn run_ml_indexing_test(context: MlIndexingTestContext) -> Result<()> {
    for engine in [InferenceEngine::Onnx, InferenceEngine::LiteRt] {
        compare_engine_with_python_goldens(&context, engine)
            .with_context(|| format!("{engine:?} indexing"))?;
    }
    context.verify_corrupt_model()
}

fn compare_engine_with_python_goldens(
    context: &MlIndexingTestContext,
    engine: InferenceEngine,
) -> Result<()> {
    let runtime = context.prepare_runtime(engine);

    let mut failures = context.validate_manifest_expectations()?;
    let mut stats = ComparisonStats::default();
    let rust_results = context.run_rust_indexing(&runtime, &mut failures)?;
    context.compare_with_python_goldens(&rust_results, &mut failures, &mut stats)?;
    if failures.is_empty() {
        stats.print_if_requested(engine);
    }

    fail_if_any(failures, &stats)
}

#[tokio::test]
async fn clip_text_reloads_after_release() -> Result<()> {
    let assets = GoldenTestAssets::load().await?;
    let query = || RunClipTextRequest {
        text: "a dog playing on the beach".to_string(),
        model_path: assets.clip_text.path.to_string_lossy().into_owned(),
        vocab_path: assets.clip_text_vocab.to_string_lossy().into_owned(),
    };

    let before_release = run_clip_text(query())?.embedding;
    release_clip_text_model();
    let after_release = run_clip_text(query())?.embedding;

    assert_eq!(before_release.len(), after_release.len());
    let largest_difference = before_release
        .iter()
        .zip(&after_release)
        .map(|(before, after)| (before - after).abs())
        .fold(0.0_f32, f32::max);
    assert!(
        largest_difference < 1e-5,
        "embedding changed by {largest_difference} after reloading the model"
    );
    Ok(())
}
