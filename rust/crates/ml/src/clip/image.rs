use crate::{
    error::MlResult,
    inference::{BackendSession, PreparedF32Input},
    models::Model,
    preprocess,
    runtime::MlRuntimeView,
    types::{ClipResult, DecodedImage},
};

use super::{CLIP_IMAGE_INPUT_SIZE, finish_embedding};

pub(crate) fn run_clip_image(
    runtime: &MlRuntimeView<'_>,
    decoded: &DecodedImage,
) -> MlResult<ClipResult> {
    let input = PreparedF32Input::new(preprocess::preprocess_clip(decoded)?);
    let (shape, output) = runtime.run(Model::ClipImage, |session| {
        session.run_f32(
            &input,
            &[
                1,
                3,
                CLIP_IMAGE_INPUT_SIZE as i64,
                CLIP_IMAGE_INPUT_SIZE as i64,
            ],
        )
    })?;

    finish_embedding("CLIP", shape, output)
}
