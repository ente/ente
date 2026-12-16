use crate::{
    error::MlResult,
    inference::{BackendSession, PreparedF32Input},
    models::Model,
    preprocess::{self, TensorLayout},
    runtime::MlRuntimeView,
    types::{ClipResult, DecodedImage},
};

use super::{CLIP_IMAGE_INPUT_SIZE, finish_embedding};

pub(crate) struct ClipImageInput {
    tensor: PreparedF32Input,
    layout: TensorLayout,
}

pub(crate) fn prepare_clip_image_input(
    decoded: &DecodedImage,
    layout: TensorLayout,
) -> MlResult<ClipImageInput> {
    Ok(ClipImageInput {
        tensor: PreparedF32Input::new(preprocess::preprocess_clip(decoded, layout)?),
        layout,
    })
}

pub(crate) fn run_clip_image(
    runtime: &MlRuntimeView<'_>,
    input: &ClipImageInput,
) -> MlResult<ClipResult> {
    let (shape, output) = runtime.run(Model::ClipImage, |session| {
        session.run_f32(
            &input.tensor,
            &input.layout.input_shape(CLIP_IMAGE_INPUT_SIZE),
        )
    })?;

    finish_embedding("CLIP", shape, output)
}
