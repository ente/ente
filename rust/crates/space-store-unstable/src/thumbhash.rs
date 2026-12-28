use ente_core::b64;
use image::ImageFormat;
use thumbhash::{rgba_to_thumb_hash, thumb_hash_to_rgba};

// Rows of RGBA that is not premultiplied, at most 32 pixels a side.
pub struct Placeholder {
    pub rgba: Vec<u8>,
    pub width: u32,
    pub height: u32,
}

// The hash comes from whoever posted the photo, so it can be anything, and some decode to no pixels.
pub fn placeholder(thumb_hash: &str) -> Option<Placeholder> {
    let hash = b64::decode(thumb_hash).ok()?;
    let (width, height, rgba) = thumb_hash_to_rgba(&hash).ok()?;
    (!rgba.is_empty()).then_some(Placeholder {
        rgba,
        width: width as u32,
        height: height as u32,
    })
}

// Shrinks the photo as the web does before it hashes one. Only JPEG, which is what the apps send:
// decoders for every format would make their library two thirds larger.
pub(crate) fn thumb_hash(photo: &[u8]) -> Option<String> {
    let photo = image::load_from_memory_with_format(photo, ImageFormat::Jpeg).ok()?;
    let scale = (100.0 / f64::from(photo.width().max(photo.height()))).min(1.0);
    let side = |side| ((f64::from(side) * scale).round() as u32).max(1);
    let small = photo
        .thumbnail_exact(side(photo.width()), side(photo.height()))
        .into_rgba8();
    let (width, height) = small.dimensions();
    let hash = rgba_to_thumb_hash(width as usize, height as usize, &small);
    Some(b64::encode(&hash))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn what_is_not_a_photo_or_a_hash_gives_nothing() {
        assert!(thumb_hash(b"RIFF0000WEBP").is_none());
        for hash in [
            "",
            "lake",
            "not base64",
            "AAAA",
            "AAAAAIAAAAAAAAAAAAAAAAAAAAAAAA==",
            "AAAAgAAAAAAAAAAAAAAAAAAAAAAAAA==",
        ] {
            assert!(placeholder(hash).is_none(), "{hash}");
        }
    }
}
