use super::ONLY_PHOTOS_UPLOAD_MESSAGE;
use crate::error::{Error, Result};
use crate::{MAX_SPACE_POST_PLAINTEXT_BYTES, MAX_VIDEO_DURATION_MS};

pub(crate) fn ensure_supported_photo_media_type(
    media_type: Option<&str>,
) -> Result<Option<String>> {
    let Some(media_type) = media_type.map(str::trim).filter(|value| !value.is_empty()) else {
        return Ok(None);
    };
    let normalized = media_type.to_ascii_lowercase();
    if matches!(
        normalized.as_str(),
        "image/jpeg" | "image/jpg" | "image/png" | "image/webp" | "image/heic" | "image/heif"
    ) {
        return Ok(Some(if normalized == "image/jpg" {
            "image/jpeg".to_owned()
        } else {
            normalized
        }));
    }

    Err(Error::InvalidInput(ONLY_PHOTOS_UPLOAD_MESSAGE.into()))
}

pub(crate) fn ensure_supported_photo_bytes(bytes: &[u8]) -> Result<&'static str> {
    if let Some(media_type) = supported_photo_media_type_for_bytes(bytes) {
        return Ok(media_type);
    }

    Err(Error::InvalidInput(ONLY_PHOTOS_UPLOAD_MESSAGE.into()))
}

pub(crate) fn supported_photo_media_type_for_bytes(bytes: &[u8]) -> Option<&'static str> {
    if bytes.starts_with(&[0xff, 0xd8, 0xff]) {
        return Some("image/jpeg");
    }
    if bytes.starts_with(b"\x89PNG\r\n\x1a\n") {
        return Some("image/png");
    }
    if bytes.len() >= 12 && bytes.starts_with(b"RIFF") && &bytes[8..12] == b"WEBP" {
        return Some("image/webp");
    }
    if is_supported_heif_bytes(bytes) {
        return Some("image/heic");
    }
    None
}

fn is_supported_heif_bytes(bytes: &[u8]) -> bool {
    if bytes.len() < 12 || &bytes[4..8] != b"ftyp" {
        return false;
    }
    let brand = &bytes[8..12];
    brand == b"heic"
        || brand == b"heix"
        || brand == b"hevc"
        || brand == b"hevx"
        || brand == b"heim"
        || brand == b"heis"
        || brand == b"hevm"
        || brand == b"hevs"
        || brand == b"mif1"
        || brand == b"msf1"
}

pub fn ensure_supported_video(
    start: &[u8],
    size: usize,
    width: i32,
    height: i32,
    duration_ms: u32,
) -> Result<()> {
    if start.len() < 12
        || &start[4..8] != b"ftyp"
        || size > MAX_SPACE_POST_PLAINTEXT_BYTES
        || width <= 0
        || height <= 0
        || !(1..=MAX_VIDEO_DURATION_MS).contains(&duration_ms)
    {
        return Err(Error::InvalidInput(
            "Videos must be MP4, at most 20 seconds and at most 15 MB".into(),
        ));
    }
    Ok(())
}
