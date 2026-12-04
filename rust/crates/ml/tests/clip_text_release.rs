#![cfg(feature = "ml-assets")]

#[expect(dead_code, reason = "Clip text tests use only the golden model assets")]
mod support;

use anyhow::Result;
use ente_ml::indexing::{RunClipTextRequest, release_clip_text_model, run_clip_text};
use support::ml_indexing::GoldenTestAssets;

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
