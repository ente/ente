use std::{
    mem,
    sync::{Mutex, MutexGuard, PoisonError},
};

use ente_image::{
    BoundedDecodeOptions, BoundedDecodedImage, ImageError, ImageInput,
    decode::{decode_image_from_bytes, decode_image_from_path},
    decode_bounded_reusing,
};

use crate::{
    error::{MlError, MlResult},
    indexing::ImageSource,
};

static REUSABLE_RGB: Mutex<Vec<u8>> = Mutex::new(Vec::new());

pub(crate) fn decode_image(
    source: &ImageSource,
    options: BoundedDecodeOptions,
    subject: &str,
) -> MlResult<BoundedDecodedImage> {
    decode_image_reusing(source, options, subject, Vec::new())
}

pub(crate) fn decode_image_reusing(
    source: &ImageSource,
    options: BoundedDecodeOptions,
    subject: &str,
    reusable: Vec<u8>,
) -> MlResult<BoundedDecodedImage> {
    let input = match source {
        ImageSource::Path(path) => ImageInput::Path(path),
        ImageSource::Bytes(bytes) => ImageInput::Bytes(bytes),
    };
    #[cfg(all(feature = "apple-decoder", target_vendor = "apple"))]
    if let Some(decoded) = ente_image::apple_decoder::decode(&input, options) {
        return Ok(decoded);
    }
    match decode_bounded_reusing(input, options, reusable) {
        Err(ImageError::Decode(reason)) => {
            log::info!("Rust ML bounded decode refused: {subject} reason={reason}");
            let image = match source {
                ImageSource::Path(path) => decode_image_from_path(path)?,
                ImageSource::Bytes(bytes) => decode_image_from_bytes(bytes)?,
            };
            Ok(BoundedDecodedImage {
                original_dimensions: image.dimensions.clone(),
                image,
            })
        }
        result => result.map_err(MlError::from),
    }
}

pub(crate) fn take_reusable_rgb() -> Vec<u8> {
    mem::take(&mut *reusable_rgb())
}

pub(crate) fn keep_for_reuse(rgb: Vec<u8>) {
    if is_reusable(rgb.capacity()) {
        *reusable_rgb() = rgb;
    }
}

pub(crate) fn release_reusable_rgb() {
    drop(take_reusable_rgb());
}

fn is_reusable(capacity: usize) -> bool {
    let max_side = BoundedDecodeOptions::default().max_side as usize;
    !cfg!(all(feature = "apple-decoder", target_vendor = "apple"))
        && (1..=max_side * max_side * 3).contains(&capacity)
}

fn reusable_rgb() -> MutexGuard<'static, Vec<u8>> {
    REUSABLE_RGB.lock().unwrap_or_else(PoisonError::into_inner)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_buffers_a_bounded_decode_can_fill_are_kept() {
        let max_side = BoundedDecodeOptions::default().max_side as usize;
        let rust_decoder = !cfg!(all(feature = "apple-decoder", target_vendor = "apple"));
        assert_eq!(is_reusable(max_side * max_side * 3), rust_decoder);
        assert!(!is_reusable(max_side * max_side * 3 + 1));
        assert!(!is_reusable(0));
    }
}
