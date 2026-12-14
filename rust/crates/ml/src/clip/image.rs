use crate::{
    error::MlResult,
    inference::{BackendSession, PreparedF32Input},
    models::Model,
    preprocess,
    runtime::MlRuntimeView,
    types::{ClipResult, DecodedImage},
};

use super::{CLIP_IMAGE_INPUT_SIZE, finish_embedding};

pub(crate) fn prepare_clip_image_input(decoded: &DecodedImage) -> MlResult<PreparedF32Input> {
    Ok(PreparedF32Input::new(preprocess::preprocess_clip(decoded)?))
}

pub(crate) fn run_clip_image(
    runtime: &MlRuntimeView<'_>,
    input: &PreparedF32Input,
) -> MlResult<ClipResult> {
    let (shape, output) = runtime.run(Model::ClipImage, |session| {
        session.run_f32(
            input,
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
