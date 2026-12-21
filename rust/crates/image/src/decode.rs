use std::{
    ffi::OsStr,
    fs::File,
    io::{BufRead, BufReader, Cursor, Read, Seek, SeekFrom},
    path::Path,
    sync::Once,
};

use ente_heic::{
    DecodeGuardrails, exif_orientation_hint, exif_orientation_hint_from_path,
    image_integration::{
        apply_exif_orientation_dynamic, register_image_decoder_hooks_with_guardrails,
    },
    path_extension_is_heif,
};
use exif::{In, Reader as ExifReader, Tag as ExifTag};
use image::{
    DynamicImage, ImageDecoder, ImageFormat, ImageReader, Limits, hooks::decoding_hook_registered,
    metadata::Orientation,
};
use tiff::{
    ColorType as TiffColorType,
    decoder::{Decoder as TiffDecoder, DecodingResult as TiffDecodingResult},
    tags::Tag as TiffTag,
};

use crate::{
    color_management::apply_icc_profile_to_srgb,
    error::{ImageError, ImageResult},
    types::{DecodedImage, Dimensions},
};

static IMAGE_DECODER_HOOKS_INIT: Once = Once::new();

const MAX_DECODE_PIXELS: u64 = 210_000_000;
const MAX_DECODE_ALLOC_BYTES: u64 = 512 * 1024 * 1024;

fn ensure_within_decode_pixel_cap(width: u32, height: u32) -> image::ImageResult<()> {
    if u64::from(width) * u64::from(height) > MAX_DECODE_PIXELS {
        return Err(image::ImageError::Limits(
            image::error::LimitError::from_kind(image::error::LimitErrorKind::InsufficientMemory),
        ));
    }
    Ok(())
}

fn ensure_within_decode_alloc_cap(total_bytes: u64) -> image::ImageResult<()> {
    if total_bytes > MAX_DECODE_ALLOC_BYTES {
        return Err(image::ImageError::Limits(
            image::error::LimitError::from_kind(image::error::LimitErrorKind::InsufficientMemory),
        ));
    }
    Ok(())
}

enum AlphaHandling {
    Discard,
    CompositeOnWhite,
}

struct DecodedDynamicImage {
    image: DynamicImage,
    icc_profile: Option<Vec<u8>>,
    orientation: Option<Orientation>,
}

impl DecodedDynamicImage {
    fn into_srgb(self) -> (DynamicImage, Option<Orientation>) {
        (
            apply_icc_profile_to_srgb(self.image, self.icc_profile.as_deref()),
            self.orientation,
        )
    }

    fn into_oriented_rgb(
        self,
        alpha: AlphaHandling,
        orient: impl FnOnce(DynamicImage, Option<Orientation>) -> DynamicImage,
    ) -> DecodedImage {
        let (image, orientation) = self.into_srgb();
        let image = if matches!(alpha, AlphaHandling::CompositeOnWhite) && image.color().has_alpha()
        {
            composite_onto_white(image)
        } else if image.color().bytes_per_pixel() > 3 {
            DynamicImage::ImageRgb8(image.into_rgb8())
        } else {
            image
        };
        let oriented = orient(image, orientation).into_rgb8();
        DecodedImage {
            dimensions: Dimensions {
                width: oriented.width(),
                height: oriented.height(),
            },
            rgb: oriented.into_raw(),
        }
    }
}

fn composite_onto_white(image: DynamicImage) -> DynamicImage {
    let rgba = image.into_rgba8();
    let (width, height) = rgba.dimensions();
    let mut rgb = image::RgbImage::new(width, height);
    for (src, dst) in rgba.pixels().zip(rgb.pixels_mut()) {
        let a = u32::from(src[3]);
        let bg = 255 * (255 - a) + 127;
        dst[0] = ((u32::from(src[0]) * a + bg) / 255) as u8;
        dst[1] = ((u32::from(src[1]) * a + bg) / 255) as u8;
        dst[2] = ((u32::from(src[2]) * a + bg) / 255) as u8;
    }
    DynamicImage::ImageRgb8(rgb)
}

pub fn decode_image_from_path(image_path: &str) -> ImageResult<DecodedImage> {
    decode_image_from_path_with(Path::new(image_path), AlphaHandling::Discard)
}

pub fn decode_image_from_path_on_white(image_path: &Path) -> ImageResult<DecodedImage> {
    decode_image_from_path_with(image_path, AlphaHandling::CompositeOnWhite)
}

fn decode_image_from_path_with(
    image_path: &Path,
    alpha: AlphaHandling,
) -> ImageResult<DecodedImage> {
    init_image_decoders();

    let reader = ImageReader::open(image_path)
        .map_err(|e| {
            ImageError::Decode(format!(
                "failed to open image file '{}': {e}",
                image_path.display()
            ))
        })?
        .with_guessed_format()
        .map_err(|e| ImageError::Decode(format!("failed to guess image format: {e}")))?;
    let guessed_format = reader.format();

    let decoded = match decode_reader_with_image_crate(reader) {
        Ok(decoded) => Ok(decoded),
        Err(primary_error) if should_attempt_tiff_fallback(guessed_format) => {
            log::warn!(
                "image crate TIFF decode failed for '{}': {primary_error}. Retrying with tiff crate fallback",
                image_path.display()
            );

            match decode_with_tiff_crate(image_path) {
                Ok(decoded) => Ok(decoded),
                Err(fallback_error) => Err(tiff_fallback_failure(primary_error, fallback_error)),
            }
        }
        Err(other) => Err(other.into()),
    }?;

    Ok(decoded.into_oriented_rgb(alpha, |image, orientation| {
        orient_decoded_image(image, image_path, guessed_format, orientation)
    }))
}

pub fn decode_image_from_bytes(image_bytes: &[u8]) -> ImageResult<DecodedImage> {
    let decoded_dynamic = decode_bytes_with_image_crate(image_bytes)?;
    Ok(
        decoded_dynamic.into_oriented_rgb(AlphaHandling::Discard, |image, orientation| {
            orient_decoded_image_from_bytes(image, image_bytes, orientation)
        }),
    )
}

fn decode_bytes_with_image_crate(image_bytes: &[u8]) -> ImageResult<DecodedDynamicImage> {
    init_image_decoders();

    let reader = ImageReader::new(Cursor::new(image_bytes))
        .with_guessed_format()
        .map_err(|e| ImageError::Decode(format!("failed to guess image format: {e}")))?;
    let guessed_format = reader.format();

    match decode_reader_with_image_crate(reader) {
        Ok(decoded) => Ok(decoded),
        Err(primary_error) if should_attempt_tiff_fallback(guessed_format) => {
            match decode_tiff_from_bytes(image_bytes) {
                Ok(decoded) => Ok(decoded),
                Err(fallback_error) => Err(tiff_fallback_failure(primary_error, fallback_error)),
            }
        }
        Err(other) => Err(other.into()),
    }
}

fn tiff_fallback_failure(
    primary_error: image::ImageError,
    fallback_error: ImageError,
) -> ImageError {
    let primary_message = primary_error.to_string();
    let primary_error = ImageError::from(primary_error);
    if matches!(primary_error, ImageError::TooLarge(_)) {
        return primary_error;
    }
    if matches!(fallback_error, ImageError::TooLarge(_)) {
        return fallback_error;
    }
    let unsupported = matches!(primary_error, ImageError::Unsupported(_))
        || matches!(fallback_error, ImageError::Unsupported(_));
    let fallback_message = match fallback_error {
        ImageError::Decode(message) | ImageError::Unsupported(message) => message,
        other => return other,
    };
    let combined = format!(
        "failed to decode TIFF with image crate: {primary_message}; fallback with tiff crate also failed: {fallback_message}"
    );
    if unsupported {
        ImageError::Unsupported(combined)
    } else {
        ImageError::Decode(combined)
    }
}

fn decode_reader_with_image_crate<R>(
    reader: ImageReader<R>,
) -> image::ImageResult<DecodedDynamicImage>
where
    R: BufRead + Seek,
{
    if reader.format() == Some(ImageFormat::Jpeg) {
        let mut input = reader.into_inner();
        return match decode_jpeg(&mut input) {
            Err(image::ImageError::Decoding(_))
                if input.rewind().is_ok() && crate::jpeg::has_multiband_colorspace(&mut input) =>
            {
                Err(image::ImageError::Unsupported(
                    image::error::UnsupportedError::from_format_and_kind(
                        ImageFormat::Jpeg.into(),
                        image::error::UnsupportedErrorKind::GenericFeature(
                            crate::jpeg::MULTIBAND_UNSUPPORTED.into(),
                        ),
                    ),
                ))
            }
            result => result,
        };
    }

    decode_with_image_decoder(reader.into_decoder()?)
}

fn decode_jpeg(input: &mut (impl BufRead + Seek)) -> image::ImageResult<DecodedDynamicImage> {
    const MAX_JPEG_REPAIR_BYTES: u64 = 32 * 1024 * 1024;
    let length = input.seek(SeekFrom::End(0))?;
    if (3..=MAX_JPEG_REPAIR_BYTES).contains(&length) && ends_with_marker_prefix(input)? {
        input.rewind()?;
        let mut bytes = Vec::new();
        input.take(length).read_to_end(&mut bytes)?;
        if bytes.len() as u64 == length {
            crate::jpeg::repair_missing_end_marker(&mut bytes);
        }
        return decode_with_image_decoder(
            ImageReader::with_format(Cursor::new(bytes), ImageFormat::Jpeg).into_decoder()?,
        );
    }
    input.rewind()?;
    decode_with_image_decoder(ImageReader::with_format(input, ImageFormat::Jpeg).into_decoder()?)
}

fn ends_with_marker_prefix(input: &mut (impl Read + Seek)) -> std::io::Result<bool> {
    input.seek(SeekFrom::End(-1))?;
    let mut last = [0];
    input.read_exact(&mut last)?;
    Ok(last == [0xff])
}

fn decode_with_image_decoder(
    mut decoder: impl ImageDecoder,
) -> image::ImageResult<DecodedDynamicImage> {
    // ente_heic decodes lazily into DynamicImage's output buffer, so the
    // decoder must remain intact through `from_decoder`.
    let (width, height) = decoder.dimensions();
    ensure_within_decode_pixel_cap(width, height)?;
    ensure_within_decode_alloc_cap(decoder.total_bytes())?;
    let icc_profile = match decoder.icc_profile() {
        Ok(icc_profile) => icc_profile,
        Err(err) => {
            log::warn!("failed to read embedded ICC profile: {err}");
            None
        }
    };
    let orientation = match decoder.orientation() {
        Ok(orientation) => Some(orientation),
        Err(err) => {
            log::warn!("failed to read image orientation from decoder: {err}");
            None
        }
    };

    let mut limits = Limits::default();
    limits.reserve(decoder.total_bytes())?;
    decoder.set_limits(limits)?;

    Ok(DecodedDynamicImage {
        image: DynamicImage::from_decoder(decoder)?,
        icc_profile,
        orientation,
    })
}

fn should_attempt_tiff_fallback(format: Option<ImageFormat>) -> bool {
    matches!(format, Some(ImageFormat::Tiff))
}

fn decode_with_tiff_crate(image_path: &Path) -> ImageResult<DecodedDynamicImage> {
    let file = File::open(image_path).map_err(|e| {
        ImageError::Decode(format!(
            "failed to open TIFF file '{}': {e}",
            image_path.display()
        ))
    })?;
    decode_tiff(BufReader::new(file), &image_path.display().to_string())
}

fn decode_tiff_from_bytes(image_bytes: &[u8]) -> ImageResult<DecodedDynamicImage> {
    decode_tiff(Cursor::new(image_bytes), "<bytes>")
}

fn decode_tiff<R: Read + Seek>(mut reader: R, source: &str) -> ImageResult<DecodedDynamicImage> {
    let mut decoder = match TiffDecoder::new(&mut reader) {
        Ok(decoder) => decoder,
        Err(error) => return Err(tiff_init_error(&mut reader, error)),
    };
    let (width, height) = decoder
        .dimensions()
        .map_err(|e| tiff_stage_error("failed to read TIFF dimensions", e))?;
    ensure_within_decode_pixel_cap(width, height)?;
    let color_type = decoder
        .colortype()
        .map_err(|e| tiff_stage_error("failed to read TIFF color type", e))?;
    let icc_profile = decoder.get_tag_u8_vec(TiffTag::IccProfile).ok();
    let orientation = decoder
        .find_tag_unsigned::<u16>(TiffTag::Orientation)
        .ok()
        .flatten()
        .and_then(|value| u8::try_from(value).ok())
        .and_then(Orientation::from_exif);
    let decoded = decoder
        .read_image()
        .map_err(|e| tiff_stage_error("failed to decode TIFF image data", e))?;

    Ok(DecodedDynamicImage {
        image: dynamic_image_from_tiff(source, width, height, color_type, decoded)?,
        icc_profile,
        orientation,
    })
}

const TIFF_TAG_SUB_IFDS: u16 = 0x014A;
const TIFF_TAG_JPEG_INTERCHANGE_FORMAT: u16 = 0x0201;
const TIFF_TAG_DNG_VERSION: u16 = 0xC612;

fn tiff_init_error<R: Read + Seek>(reader: &mut R, error: tiff::TiffError) -> ImageError {
    if matches!(
        error,
        tiff::TiffError::FormatError(tiff::TiffFormatError::RequiredTagNotFound(
            TiffTag::ImageWidth | TiffTag::ImageLength
        ))
    ) && tiff_ifd0_is_unsupported_container(reader).unwrap_or(false)
    {
        return ImageError::Unsupported(format!("failed to initialize TIFF decoder: {error}"));
    }
    tiff_stage_error("failed to initialize TIFF decoder", error)
}

fn tiff_ifd0_is_unsupported_container<R: Read + Seek>(reader: &mut R) -> std::io::Result<bool> {
    reader.seek(SeekFrom::Start(0))?;
    let mut header = [0u8; 8];
    reader.read_exact(&mut header)?;
    let little_endian = match &header[0..2] {
        b"II" => true,
        b"MM" => false,
        _ => return Ok(false),
    };
    let read_u16 = |b: [u8; 2]| {
        if little_endian {
            u16::from_le_bytes(b)
        } else {
            u16::from_be_bytes(b)
        }
    };
    let read_u32 = |b: [u8; 4]| {
        if little_endian {
            u32::from_le_bytes(b)
        } else {
            u32::from_be_bytes(b)
        }
    };
    if read_u16([header[2], header[3]]) != 42 {
        return Ok(false);
    }
    let ifd0_offset = u64::from(read_u32([header[4], header[5], header[6], header[7]]));

    reader.seek(SeekFrom::Start(ifd0_offset))?;
    let mut count_buf = [0u8; 2];
    reader.read_exact(&mut count_buf)?;
    let entry_count = read_u16(count_buf);
    if entry_count == 0 {
        return Ok(false);
    }

    let mut entry = [0u8; 12];
    for _ in 0..entry_count {
        reader.read_exact(&mut entry)?;
        let tag = read_u16([entry[0], entry[1]]);
        if matches!(
            tag,
            TIFF_TAG_SUB_IFDS | TIFF_TAG_JPEG_INTERCHANGE_FORMAT | TIFF_TAG_DNG_VERSION
        ) {
            return Ok(true);
        }
    }

    let mut next_buf = [0u8; 4];
    reader.read_exact(&mut next_buf)?;
    let next_ifd_offset = u64::from(read_u32(next_buf));
    if next_ifd_offset < 8 {
        return Ok(false);
    }
    let file_len = reader.seek(SeekFrom::End(0))?;
    Ok(next_ifd_offset.saturating_add(6) <= file_len)
}

fn tiff_stage_error(stage: &str, error: tiff::TiffError) -> ImageError {
    match error {
        tiff::TiffError::LimitsExceeded => ImageError::TooLarge(image::ImageError::Limits(
            image::error::LimitError::from_kind(image::error::LimitErrorKind::InsufficientMemory),
        )),
        tiff::TiffError::UnsupportedError(_) => {
            ImageError::Unsupported(format!("{stage}: {error}"))
        }
        other => ImageError::Decode(format!("{stage}: {other}")),
    }
}

fn dynamic_image_from_tiff(
    source: &str,
    width: u32,
    height: u32,
    color_type: TiffColorType,
    decoded: TiffDecodingResult,
) -> ImageResult<DynamicImage> {
    match (color_type, decoded) {
        (TiffColorType::Gray(8), TiffDecodingResult::U8(data)) => {
            let image = image::GrayImage::from_raw(width, height, data)
                .ok_or_else(|| tiff_buffer_mismatch_error(source, width, height, "Gray(8)"))?;
            Ok(DynamicImage::ImageLuma8(image))
        }
        (TiffColorType::GrayA(8), TiffDecodingResult::U8(data)) => {
            let image = image::GrayAlphaImage::from_raw(width, height, data)
                .ok_or_else(|| tiff_buffer_mismatch_error(source, width, height, "GrayA(8)"))?;
            Ok(DynamicImage::ImageLumaA8(image))
        }
        (TiffColorType::RGB(8), TiffDecodingResult::U8(data)) => {
            let image = image::RgbImage::from_raw(width, height, data)
                .ok_or_else(|| tiff_buffer_mismatch_error(source, width, height, "RGB(8)"))?;
            Ok(DynamicImage::ImageRgb8(image))
        }
        (TiffColorType::RGBA(8), TiffDecodingResult::U8(data)) => {
            let image = image::RgbaImage::from_raw(width, height, data)
                .ok_or_else(|| tiff_buffer_mismatch_error(source, width, height, "RGBA(8)"))?;
            Ok(DynamicImage::ImageRgba8(image))
        }
        (TiffColorType::Gray(16), TiffDecodingResult::U16(data)) => {
            let image = image::ImageBuffer::from_raw(width, height, data)
                .ok_or_else(|| tiff_buffer_mismatch_error(source, width, height, "Gray(16)"))?;
            Ok(DynamicImage::ImageLuma16(image))
        }
        (TiffColorType::GrayA(16), TiffDecodingResult::U16(data)) => {
            let image = image::ImageBuffer::from_raw(width, height, data)
                .ok_or_else(|| tiff_buffer_mismatch_error(source, width, height, "GrayA(16)"))?;
            Ok(DynamicImage::ImageLumaA16(image))
        }
        (TiffColorType::RGB(16), TiffDecodingResult::U16(data)) => {
            let image = image::ImageBuffer::from_raw(width, height, data)
                .ok_or_else(|| tiff_buffer_mismatch_error(source, width, height, "RGB(16)"))?;
            Ok(DynamicImage::ImageRgb16(image))
        }
        (TiffColorType::RGBA(16), TiffDecodingResult::U16(data)) => {
            let image = image::ImageBuffer::from_raw(width, height, data)
                .ok_or_else(|| tiff_buffer_mismatch_error(source, width, height, "RGBA(16)"))?;
            Ok(DynamicImage::ImageRgba16(image))
        }
        (observed_color_type, observed_result_type) => Err(ImageError::Unsupported(format!(
            "unsupported TIFF pixel format for '{source}': color_type={observed_color_type:?}, sample_type={}",
            tiff_result_type_name(&observed_result_type)
        ))),
    }
}

fn tiff_buffer_mismatch_error(
    source: &str,
    width: u32,
    height: u32,
    color_type: &str,
) -> ImageError {
    ImageError::Decode(format!(
        "decoded TIFF buffer length does not match dimensions for '{source}': {width}x{height}, color_type={color_type}"
    ))
}

fn tiff_result_type_name(result: &TiffDecodingResult) -> &'static str {
    match result {
        TiffDecodingResult::U8(_) => "u8",
        TiffDecodingResult::U16(_) => "u16",
        _ => "unsupported",
    }
}

fn init_image_decoders() {
    IMAGE_DECODER_HOOKS_INIT.call_once(|| {
        let guardrails = DecodeGuardrails {
            max_input_bytes: Some(128 * 1024 * 1024),
            max_pixels: Some(256_000_000),
            max_temp_spool_bytes: Some(256 * 1024 * 1024),
            temp_spool_directory: None,
        };
        let registration = register_image_decoder_hooks_with_guardrails(guardrails.clone());

        let heic_hook_active = decoding_hook_registered(OsStr::new("heic"));
        let heif_hook_active = decoding_hook_registered(OsStr::new("heif"));
        let avif_hook_active = decoding_hook_registered(OsStr::new("avif"));
        let jxl_registered_now = crate::jxl::register_decoding_hook(guardrails);
        let jxl_hook_active = decoding_hook_registered(OsStr::new("jxl"));
        let has_heif_family_support = heic_hook_active || heif_hook_active;

        if !has_heif_family_support {
            log::warn!(
                "failed to activate HEIF/HEIC decoder hooks; registration_result=(heic:{}, heif:{}, avif:{}), active_hooks=(heic:{}, heif:{}, avif:{})",
                registration.heic_decoder_hook_registered,
                registration.heif_decoder_hook_registered,
                registration.avif_decoder_hook_registered,
                heic_hook_active,
                heif_hook_active,
                avif_hook_active,
            );
        } else if !registration.all_decoder_hooks_registered() {
            log::warn!(
                "ente_heic decoder hooks only partially registered (usually because another initializer registered first); registration_result=(heic:{}, heif:{}, avif:{}), active_hooks=(heic:{}, heif:{}, avif:{})",
                registration.heic_decoder_hook_registered,
                registration.heif_decoder_hook_registered,
                registration.avif_decoder_hook_registered,
                heic_hook_active,
                heif_hook_active,
                avif_hook_active,
            );
        }

        debug_assert!(
            heic_hook_active || heif_hook_active || avif_hook_active,
            "no ente_heic image decoder hooks are active"
        );

        if !jxl_hook_active {
            log::warn!(
                "failed to activate JPEG XL decoder hook; registered_now={jxl_registered_now}, active_hook={jxl_hook_active}"
            );
        }

        debug_assert!(jxl_hook_active, "JPEG XL image decoder hook is not active");
    });
}

fn orient_decoded_image(
    image: DynamicImage,
    image_path: &Path,
    format: Option<ImageFormat>,
    decoder_orientation: Option<Orientation>,
) -> DynamicImage {
    if format.is_none() && (path_extension_is_heif(image_path) || file_looks_like_heif(image_path))
    {
        return apply_heif_exif_orientation_hint(image, image_path);
    }
    if file_looks_like_jxl(image_path) {
        return image;
    }

    match decoder_orientation {
        Some(orientation) => apply_exif_orientation_dynamic(image, orientation.to_exif()),
        None => apply_standard_exif_orientation(image, image_path),
    }
}

fn orient_decoded_image_from_bytes(
    image: DynamicImage,
    image_bytes: &[u8],
    decoder_orientation: Option<Orientation>,
) -> DynamicImage {
    if bytes_look_like_heif(image_bytes) {
        return apply_heif_exif_orientation_hint_from_bytes(image, image_bytes);
    }
    if bytes_look_like_jxl(image_bytes) {
        return image;
    }

    match decoder_orientation {
        Some(orientation) => apply_exif_orientation_dynamic(image, orientation.to_exif()),
        None => apply_standard_exif_orientation_from_bytes(image, image_bytes),
    }
}

fn apply_heif_exif_orientation_hint(image: DynamicImage, image_path: &Path) -> DynamicImage {
    let hint = match exif_orientation_hint_from_path(image_path) {
        Ok(hint) => hint,
        Err(err) => {
            log::warn!(
                "failed to inspect HEIF EXIF orientation for '{}': {}",
                image_path.display(),
                err
            );
            return image;
        }
    };

    if let Some(orientation) = hint.orientation_to_apply() {
        return apply_exif_orientation_dynamic(image, orientation);
    }

    image
}

fn apply_heif_exif_orientation_hint_from_bytes(
    image: DynamicImage,
    image_bytes: &[u8],
) -> DynamicImage {
    let hint = exif_orientation_hint(image_bytes);

    if let Some(orientation) = hint.orientation_to_apply() {
        return apply_exif_orientation_dynamic(image, orientation);
    }

    image
}

fn apply_standard_exif_orientation(image: DynamicImage, image_path: &Path) -> DynamicImage {
    match read_exif_orientation_from_path(image_path) {
        Some(orientation) => apply_exif_orientation_dynamic(image, orientation),
        None => image,
    }
}

fn apply_standard_exif_orientation_from_bytes(
    image: DynamicImage,
    image_bytes: &[u8],
) -> DynamicImage {
    let orientation = read_exif_orientation(&mut BufReader::new(Cursor::new(image_bytes)));
    match orientation {
        Some(orientation) => apply_exif_orientation_dynamic(image, orientation),
        None => image,
    }
}

fn read_exif_orientation_from_path(image_path: &Path) -> Option<u8> {
    let file = File::open(image_path).ok()?;
    read_exif_orientation(&mut BufReader::new(file))
}

fn read_exif_orientation(reader: &mut (impl BufRead + Seek)) -> Option<u8> {
    let exif = ExifReader::new().read_from_container(reader).ok()?;
    exif.get_field(ExifTag::Orientation, In::PRIMARY)
        .and_then(|field| field.value.get_uint(0))
        .and_then(|value| u8::try_from(value).ok())
        .filter(|value| (1..=8).contains(value))
}

// The JPEG XL decoder applies codestream orientation; ignore redundant container EXIF.
fn bytes_look_like_jxl(image_bytes: &[u8]) -> bool {
    image_bytes.starts_with(&crate::jxl::CODESTREAM_SIGNATURE)
        || image_bytes.starts_with(&crate::jxl::CONTAINER_SIGNATURE)
}

fn file_looks_like_jxl(path: &Path) -> bool {
    file_matches_signature(path, bytes_look_like_jxl)
}

fn file_looks_like_heif(path: &Path) -> bool {
    file_matches_signature(path, bytes_look_like_heif)
}

fn file_matches_signature(path: &Path, matches_bytes: fn(&[u8]) -> bool) -> bool {
    let Ok(file) = File::open(path) else {
        return false;
    };
    let mut signature = Vec::with_capacity(12);
    if file.take(12).read_to_end(&mut signature).is_err() {
        return false;
    }
    matches_bytes(&signature)
}

fn bytes_look_like_heif(image_bytes: &[u8]) -> bool {
    if image_bytes.len() < 12 || &image_bytes[4..8] != b"ftyp" {
        return false;
    }

    matches!(
        &image_bytes[8..12],
        b"heic"
            | b"heix"
            | b"hevc"
            | b"hevx"
            | b"heim"
            | b"heis"
            | b"hevm"
            | b"hevs"
            | b"mif1"
            | b"msf1"
    )
}

#[cfg(test)]
mod tests {
    use std::{ffi::OsStr, io::Cursor};

    use image::hooks::decoding_hook_registered;
    use image::{ColorType, ImageEncoder, ImageFormat, codecs::png::PngEncoder};
    use moxcms::ColorProfile;
    use tiff::{
        encoder::{TiffEncoder, colortype},
        tags::ExtraSamples,
    };

    use super::{
        bytes_look_like_heif, decode_bytes_with_image_crate, decode_image_from_bytes,
        decode_image_from_path, decode_tiff_from_bytes, ensure_within_decode_pixel_cap,
        init_image_decoders, orient_decoded_image, orient_decoded_image_from_bytes,
        should_attempt_tiff_fallback,
    };
    use crate::ImageError;

    #[test]
    fn attempts_tiff_fallback_for_tiff_format() {
        assert!(should_attempt_tiff_fallback(Some(ImageFormat::Tiff)));
    }

    #[test]
    fn skips_tiff_fallback_for_non_tiff_formats() {
        assert!(!should_attempt_tiff_fallback(None));
        assert!(!should_attempt_tiff_fallback(Some(ImageFormat::Jpeg)));
        assert!(!should_attempt_tiff_fallback(Some(ImageFormat::Png)));
        assert!(!should_attempt_tiff_fallback(Some(ImageFormat::Avif)));
    }

    #[test]
    fn tiff_primary_and_fallback_decoders_keep_rgb_samples_in_order() {
        let rgb = [255, 0, 0, 0, 255, 128];
        let mut encoded = Cursor::new(Vec::new());
        {
            let mut encoder = TiffEncoder::new(&mut encoded).unwrap();
            encoder
                .new_image::<colortype::RGB8>(2, 1)
                .unwrap()
                .write_data(&rgb)
                .unwrap();
        }
        let bytes = encoded.into_inner();

        let fallback = decode_tiff_from_bytes(&bytes).unwrap();
        assert_eq!(fallback.image.into_rgb8().into_raw(), rgb);

        let primary = decode_image_from_bytes(&bytes).unwrap();
        assert_eq!(primary.dimensions.width, 2);
        assert_eq!(primary.dimensions.height, 1);
        assert_eq!(primary.rgb, rgb);
    }

    #[test]
    fn tiff_unspecified_extra_sample_keeps_rgb_channels() {
        let mut encoded = Cursor::new(Vec::new());
        {
            let mut encoder = TiffEncoder::new(&mut encoded).unwrap();
            let mut image = encoder.new_image::<colortype::RGB8>(1, 1).unwrap();
            image.extra_samples(&[ExtraSamples::Unspecified]).unwrap();
            image.write_data(&[17, 34, 51, 68]).unwrap();
        }
        let bytes = encoded.into_inner();

        assert_eq!(
            decode_tiff_from_bytes(&bytes)
                .unwrap()
                .image
                .into_rgb8()
                .into_raw(),
            [17, 34, 51]
        );
        assert_eq!(decode_image_from_bytes(&bytes).unwrap().rgb, [17, 34, 51]);
    }

    #[test]
    fn detects_heif_brand_in_bytes() {
        let bytes = b"\0\0\0\x18ftypheic\0\0\0\0";

        assert!(bytes_look_like_heif(bytes));
    }

    #[test]
    fn skips_non_heif_bytes() {
        assert!(!bytes_look_like_heif(b"not an image"));
    }

    #[test]
    fn admits_panoramas_and_phone_photos_within_the_pixel_cap() {
        ensure_within_decode_pixel_cap(20_000, 1_000).unwrap();
        ensure_within_decode_pixel_cap(8_064, 6_024).unwrap();
        ensure_within_decode_pixel_cap(8_000, 8_000).unwrap();
        ensure_within_decode_pixel_cap(21_000, 10_000).unwrap();
        assert!(ensure_within_decode_pixel_cap(21_000, 10_001).is_err());
        assert!(ensure_within_decode_pixel_cap(u32::MAX, u32::MAX).is_err());
    }

    #[test]
    fn rejects_images_exceeding_the_pixel_cap() {
        let bytes = header_only_png(
            300_000,
            1_000,
            ::png::ColorType::Grayscale,
            ::png::BitDepth::Eight,
        );

        assert!(matches!(
            decode_image_from_bytes(&bytes),
            Err(ImageError::TooLarge(_))
        ));
    }

    #[test]
    fn rejects_decoder_output_exceeding_the_alloc_cap() {
        let bytes = header_only_png(
            9_000,
            7_600,
            ::png::ColorType::Rgba,
            ::png::BitDepth::Sixteen,
        );

        assert!(matches!(
            decode_image_from_bytes(&bytes),
            Err(ImageError::TooLarge(_))
        ));
    }

    #[test]
    fn rejects_tiffs_exceeding_the_pixel_cap() {
        let bytes = header_only_gray_tiff(220_000, 1_000, 500);

        assert!(matches!(
            decode_tiff_from_bytes(&bytes),
            Err(ImageError::TooLarge(_))
        ));
        assert!(matches!(
            decode_image_from_bytes(&bytes),
            Err(ImageError::TooLarge(_))
        ));
    }

    #[test]
    fn rejects_over_cap_tiff_output_as_too_large() {
        let bytes = header_only_rgba16_tiff(9_000, 7_600);

        assert!(matches!(
            decode_tiff_from_bytes(&bytes),
            Err(ImageError::TooLarge(_))
        ));
        assert!(matches!(
            decode_image_from_bytes(&bytes),
            Err(ImageError::TooLarge(_))
        ));
    }

    #[test]
    fn rejects_over_cap_planar_tiff_as_too_large() {
        let bytes = planar_rgba16_header_only_tiff(9_000, 7_600, 3_800);

        assert!(matches!(
            decode_image_from_bytes(&bytes),
            Err(ImageError::TooLarge(_))
        ));
    }

    fn header_only_png(
        width: u32,
        height: u32,
        color: ::png::ColorType,
        depth: ::png::BitDepth,
    ) -> Vec<u8> {
        let mut bytes = Vec::new();
        let mut encoder = ::png::Encoder::new(&mut bytes, width, height);
        encoder.set_color(color);
        encoder.set_depth(depth);
        let mut writer = encoder.write_header().unwrap();
        writer.write_chunk(::png::chunk::IDAT, &[]).unwrap();
        writer.finish().unwrap();
        bytes
    }

    fn header_only_gray_tiff(width: u32, height: u32, rows_per_strip: u32) -> Vec<u8> {
        let strips = height / rows_per_strip;
        let strip_bytes = width * rows_per_strip;
        let ifd_offset = 8u32;
        let ifd_bytes = 2 + 9 * 12 + 4;
        let strip_offsets_offset = ifd_offset + ifd_bytes;
        let strip_counts_offset = strip_offsets_offset + strips * 4;
        let strip_offset = strip_counts_offset + strips * 4;

        let entries: [(u16, u16, u32, u32); 9] = [
            (256, 4, 1, width),
            (257, 4, 1, height),
            (258, 3, 1, 8),
            (259, 3, 1, 1),
            (262, 3, 1, 1),
            (273, 4, strips, strip_offsets_offset),
            (277, 3, 1, 1),
            (278, 4, 1, rows_per_strip),
            (279, 4, strips, strip_counts_offset),
        ];

        let mut bytes = Vec::new();
        bytes.extend_from_slice(b"II");
        bytes.extend_from_slice(&42u16.to_le_bytes());
        bytes.extend_from_slice(&ifd_offset.to_le_bytes());
        bytes.extend_from_slice(&(entries.len() as u16).to_le_bytes());
        for (tag, field_type, count, value) in entries {
            bytes.extend_from_slice(&tag.to_le_bytes());
            bytes.extend_from_slice(&field_type.to_le_bytes());
            bytes.extend_from_slice(&count.to_le_bytes());
            bytes.extend_from_slice(&value.to_le_bytes());
        }
        bytes.extend_from_slice(&0u32.to_le_bytes());
        for strip in 0..strips {
            bytes.extend_from_slice(&(strip_offset + strip * strip_bytes).to_le_bytes());
        }
        for _ in 0..strips {
            bytes.extend_from_slice(&strip_bytes.to_le_bytes());
        }
        bytes
    }

    fn header_only_rgba16_tiff(width: u32, height: u32) -> Vec<u8> {
        let ifd_offset = 8u32;
        let ifd_bytes = 2 + 9 * 12 + 4;
        let bits_offset = ifd_offset + ifd_bytes;
        let strip_offset = bits_offset + 8;

        let entries: [(u16, u16, u32, u32); 9] = [
            (256, 4, 1, width),
            (257, 4, 1, height),
            (258, 3, 4, bits_offset),
            (259, 3, 1, 1),
            (262, 3, 1, 2),
            (273, 4, 1, strip_offset),
            (277, 3, 1, 4),
            (279, 4, 1, width * height * 8),
            (338, 3, 1, 0),
        ];

        let mut bytes = Vec::new();
        bytes.extend_from_slice(b"II");
        bytes.extend_from_slice(&42u16.to_le_bytes());
        bytes.extend_from_slice(&ifd_offset.to_le_bytes());
        bytes.extend_from_slice(&(entries.len() as u16).to_le_bytes());
        for (tag, field_type, count, value) in entries {
            bytes.extend_from_slice(&tag.to_le_bytes());
            bytes.extend_from_slice(&field_type.to_le_bytes());
            bytes.extend_from_slice(&count.to_le_bytes());
            bytes.extend_from_slice(&value.to_le_bytes());
        }
        bytes.extend_from_slice(&0u32.to_le_bytes());
        for _ in 0..4 {
            bytes.extend_from_slice(&16u16.to_le_bytes());
        }
        bytes
    }

    fn planar_rgba16_header_only_tiff(width: u32, height: u32, rows_per_strip: u32) -> Vec<u8> {
        let strips_per_plane = height / rows_per_strip;
        let strips = 4 * strips_per_plane;
        let strip_bytes = width * rows_per_strip * 2;
        let ifd_offset = 8u32;
        let ifd_bytes = 2 + 11 * 12 + 4;
        let bits_offset = ifd_offset + ifd_bytes;
        let strip_offsets_offset = bits_offset + 8;
        let strip_counts_offset = strip_offsets_offset + strips * 4;
        let strip_offset = strip_counts_offset + strips * 4;

        let entries: [(u16, u16, u32, u32); 11] = [
            (256, 4, 1, width),
            (257, 4, 1, height),
            (258, 3, 4, bits_offset),
            (259, 3, 1, 1),
            (262, 3, 1, 2),
            (273, 4, strips, strip_offsets_offset),
            (277, 3, 1, 4),
            (278, 4, 1, rows_per_strip),
            (279, 4, strips, strip_counts_offset),
            (284, 3, 1, 2),
            (338, 3, 1, 0),
        ];

        let mut bytes = Vec::new();
        bytes.extend_from_slice(b"II");
        bytes.extend_from_slice(&42u16.to_le_bytes());
        bytes.extend_from_slice(&ifd_offset.to_le_bytes());
        bytes.extend_from_slice(&(entries.len() as u16).to_le_bytes());
        for (tag, field_type, count, value) in entries {
            bytes.extend_from_slice(&tag.to_le_bytes());
            bytes.extend_from_slice(&field_type.to_le_bytes());
            bytes.extend_from_slice(&count.to_le_bytes());
            bytes.extend_from_slice(&value.to_le_bytes());
        }
        bytes.extend_from_slice(&0u32.to_le_bytes());
        for _ in 0..4 {
            bytes.extend_from_slice(&16u16.to_le_bytes());
        }
        for strip in 0..strips {
            bytes.extend_from_slice(&(strip_offset + strip * strip_bytes).to_le_bytes());
        }
        for _ in 0..strips {
            bytes.extend_from_slice(&strip_bytes.to_le_bytes());
        }
        bytes
    }

    #[test]
    fn registers_jxl_decoder_hook() {
        init_image_decoders();

        assert!(decoding_hook_registered(OsStr::new("jxl")));
    }

    #[test]
    fn registers_heif_family_decoder_hooks() {
        init_image_decoders();

        assert!(decoding_hook_registered(OsStr::new("heic")));
        assert!(decoding_hook_registered(OsStr::new("heif")));
        assert!(decoding_hook_registered(OsStr::new("avif")));
    }

    #[test]
    fn decode_applies_embedded_png_display_p3_profile() {
        let display_p3_icc = ColorProfile::new_display_p3().encode().unwrap();
        let png = encode_rgb8_png_with_icc([128, 0, 0], display_p3_icc);

        let decoded = decode_image_from_bytes(&png).unwrap();

        assert_eq!(decoded.dimensions.width, 1);
        assert_eq!(decoded.dimensions.height, 1);
        assert!(
            decoded.rgb[0] > 128,
            "expected red channel to move into sRGB"
        );
        assert_eq!(decoded.rgb[1], 0);
        assert_eq!(decoded.rgb[2], 0);
    }

    #[test]
    fn decode_leaves_embedded_png_srgb_profile_unchanged() {
        let srgb_icc = ColorProfile::new_srgb().encode().unwrap();
        let png = encode_rgb8_png_with_icc([128, 64, 32], srgb_icc);

        let decoded = decode_image_from_bytes(&png).unwrap();

        assert_eq!(decoded.rgb, vec![128, 64, 32]);
    }

    #[test]
    fn detects_jxl_signatures() {
        assert!(super::bytes_look_like_jxl(&[0xFF, 0x0A, 0x00]));
        assert!(super::bytes_look_like_jxl(&[
            0x00, 0x00, 0x00, 0x0C, b'J', b'X', b'L', b' ', 0x0D, 0x0A, 0x87, 0x0A, 0x00
        ]));
        assert!(!super::bytes_look_like_jxl(b"not an image"));
    }

    #[test]
    fn decode_applies_orientation_reported_by_png_decoder() {
        let mut encoded = Vec::new();
        let mut encoder = PngEncoder::new(&mut encoded);
        encoder.set_exif_metadata(exif_orientation(6)).unwrap();
        encoder
            .write_image(&[255, 0, 0, 0, 255, 0], 2, 1, ColorType::Rgb8.into())
            .unwrap();

        let decoded = decode_image_from_bytes(&encoded).unwrap();

        assert_eq!(decoded.dimensions.width, 1);
        assert_eq!(decoded.dimensions.height, 2);
        assert_eq!(decoded.rgb, vec![255, 0, 0, 0, 255, 0]);
    }

    #[test]
    fn orientation_fallback_reads_exif_from_path_and_bytes() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("image.png");
        let pixels = [255, 0, 0, 0, 255, 0];
        for (orientation, dimensions) in [(Some(6), (1, 2)), (Some(262), (2, 1)), (None, (2, 1))] {
            let mut encoded = Vec::new();
            let mut encoder = PngEncoder::new(&mut encoded);
            if let Some(orientation) = orientation {
                encoder
                    .set_exif_metadata(exif_orientation(orientation))
                    .unwrap();
            }
            encoder
                .write_image(&pixels, 2, 1, ColorType::Rgb8.into())
                .unwrap();
            std::fs::write(&path, &encoded).unwrap();

            let image = decode_bytes_with_image_crate(&encoded).unwrap().image;
            let from_path =
                orient_decoded_image(image.clone(), &path, Some(ImageFormat::Png), None);
            let from_bytes = orient_decoded_image_from_bytes(image, &encoded, None);
            for oriented in [from_path, from_bytes] {
                assert_eq!((oriented.width(), oriented.height()), dimensions);
                assert_eq!(oriented.into_rgb8().into_raw(), pixels);
            }
        }
    }

    #[test]
    fn progressive_jpeg_orientation_is_preserved_with_a_heic_extension() {
        let pixels = [[255, 0, 0].repeat(24 * 8), [0, 255, 0].repeat(24 * 8)].concat();
        let mut encoded = Vec::new();
        let mut encoder = jpeg_encoder::Encoder::new(&mut encoded, 90);
        encoder.set_progressive(true);
        encoder.add_exif_metadata(&exif_orientation(6)).unwrap();
        encoder
            .encode(&pixels, 24, 16, jpeg_encoder::ColorType::Rgb)
            .unwrap();

        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("image.heic");
        std::fs::write(&path, &encoded).unwrap();
        let path = path.to_str().unwrap();
        assert!(matches!(
            crate::decode_bounded(crate::ImageInput::Path(path), Default::default()),
            Err(crate::ImageError::Decode(_))
        ));

        let expected = decode_image_from_bytes(&encoded).unwrap();
        assert_eq!(
            (expected.dimensions.width, expected.dimensions.height),
            (16, 24)
        );
        let decoded = decode_image_from_path(path).unwrap();
        assert_eq!(decoded.dimensions, expected.dimensions);
        assert_eq!(decoded.rgb, expected.rgb);
    }

    #[test]
    fn decode_applies_orientation_to_grayscale_before_rgb_expansion() {
        let mut encoded = Vec::new();
        let mut encoder = PngEncoder::new(&mut encoded);
        encoder.set_exif_metadata(exif_orientation(6)).unwrap();
        encoder
            .write_image(&[255, 0], 2, 1, ColorType::L8.into())
            .unwrap();

        let decoded = decode_image_from_bytes(&encoded).unwrap();

        assert_eq!(decoded.dimensions.width, 1);
        assert_eq!(decoded.dimensions.height, 2);
        assert_eq!(decoded.rgb, vec![255, 255, 255, 0, 0, 0]);
    }

    fn encode_rgb8_png_with_icc(pixel: [u8; 3], icc_profile: Vec<u8>) -> Vec<u8> {
        let mut encoded = Vec::new();
        let mut encoder = PngEncoder::new(&mut encoded);
        encoder.set_icc_profile(icc_profile).unwrap();
        encoder
            .write_image(&pixel, 1, 1, ColorType::Rgb8.into())
            .unwrap();
        encoded
    }

    fn exif_orientation(orientation: u16) -> Vec<u8> {
        // Little-endian TIFF with one inline SHORT orientation and no next IFD.
        let mut exif = vec![
            b'I', b'I', 42, 0, 8, 0, 0, 0, 1, 0, 0x12, 0x01, 3, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
            0,
        ];
        exif[18..20].copy_from_slice(&orientation.to_le_bytes());
        exif
    }

    fn jxl_container(codestream: &[u8]) -> Vec<u8> {
        let mut container = crate::jxl::CONTAINER_SIGNATURE.to_vec();
        container.extend_from_slice(&20u32.to_be_bytes());
        container.extend_from_slice(b"ftypjxl \0\0\0\0jxl ");
        container.extend_from_slice(&(8 + codestream.len() as u32).to_be_bytes());
        container.extend_from_slice(b"jxlc");
        container.extend_from_slice(codestream);
        container
    }

    #[test]
    fn decodes_jxl_codestreams_and_containers_to_exact_pixels() {
        let codestream = crate::jxl::RGB_2X2_CODESTREAM.to_vec();
        let container = jxl_container(&codestream);
        let temp = tempfile::Builder::new().suffix(".jxl").tempfile().unwrap();
        std::fs::write(temp.path(), &container).unwrap();

        for decoded in [
            decode_image_from_bytes(&codestream).unwrap(),
            decode_image_from_bytes(&container).unwrap(),
            decode_image_from_path(temp.path().to_str().unwrap()).unwrap(),
        ] {
            assert_eq!(decoded.dimensions.width, 2);
            assert_eq!(decoded.dimensions.height, 2);
            assert_eq!(
                decoded.rgb,
                [255, 0, 0, 0, 255, 0, 0, 0, 255, 255, 255, 255]
            );
        }
    }

    #[test]
    fn decodes_dci_jxl_with_a_pure_gamma_transfer() {
        const RGB_DCI_2X1_CODESTREAM: [u8; 35] = [
            0xFF, 0x0A, 0x00, 0x70, 0x10, 0x50, 0xFC, 0x08, 0x08, 0x00, 0x01, 0x00, 0x54, 0x00,
            0x4B, 0x18, 0x8B, 0x15, 0xC2, 0x09, 0x63, 0x9C, 0x87, 0xFE, 0x02, 0x21, 0x00, 0x1C,
            0xD0, 0xBF, 0x3F, 0xD9, 0xC4, 0xAA, 0x00,
        ];

        let decoded = decode_image_from_bytes(&RGB_DCI_2X1_CODESTREAM).unwrap();

        let libjxl_rgb = [113, 114, 113, 184, 46, 14];
        assert_eq!(decoded.rgb.len(), libjxl_rgb.len());
        for (actual, expected) in decoded.rgb.iter().zip(libjxl_rgb) {
            assert!(
                actual.abs_diff(expected) <= 1,
                "decoded {actual}, expected {expected} ±1"
            );
        }
    }

    #[test]
    fn decodes_pq_jxl_without_transforming_its_samples() {
        const GRAY_PQ_2X1_CODESTREAM: [u8; 31] = [
            0xFF, 0x0A, 0x00, 0x70, 0x01, 0x04, 0x45, 0x8F, 0x38, 0x1C, 0x00, 0x00, 0x00, 0x00,
            0x02, 0x08, 0x00, 0x01, 0x00, 0x28, 0x00, 0x4B, 0x18, 0x8B, 0x15, 0xC2, 0x49, 0x61,
            0x0E, 0x40, 0x00,
        ];
        const RGB_PQ_WHITE_POINT_E_2X1_CODESTREAM: [u8; 48] = [
            0xFF, 0x0A, 0x00, 0x70, 0x01, 0x04, 0x88, 0xD1, 0x23, 0x0E, 0x07, 0x00, 0x00, 0x00,
            0x80, 0x08, 0x00, 0x01, 0x00, 0x6C, 0x00, 0x4B, 0x18, 0x8B, 0x15, 0xC2, 0x09, 0xEC,
            0x98, 0x28, 0x13, 0x42, 0x04, 0x8C, 0x2B, 0x9A, 0x79, 0x0B, 0x84, 0x00, 0x30, 0xC0,
            0x01, 0xA8, 0x21, 0x52, 0x99, 0x0C,
        ];

        for codestream in [
            &GRAY_PQ_2X1_CODESTREAM[..],
            &RGB_PQ_WHITE_POINT_E_2X1_CODESTREAM[..],
        ] {
            let decoded = decode_image_from_bytes(codestream).unwrap();

            assert_eq!(decoded.rgb, [64, 64, 64, 192, 192, 192]);
        }
    }

    #[test]
    fn decodes_high_bit_depth_jxl_without_banding() {
        const RGB16_GAMMA_0_9_2X1_CODESTREAM: [u8; 45] = [
            0xFF, 0x0A, 0x00, 0x70, 0xFC, 0x00, 0x54, 0x20, 0xAA, 0xC4, 0x08, 0x08, 0x00, 0x01,
            0x00, 0x70, 0x00, 0x4B, 0x18, 0x8B, 0x15, 0xC2, 0x11, 0xEC, 0x98, 0xA4, 0x4C, 0x08,
            0x11, 0x30, 0xAE, 0x68, 0xE6, 0x2D, 0x10, 0x02, 0xC0, 0x00, 0x0E, 0x80, 0x34, 0x88,
            0xAC, 0x98, 0x0C,
        ];
        const RGB16_GAMMA_0_001_2X1_CODESTREAM: [u8; 38] = [
            0xFF, 0x0A, 0x00, 0x70, 0xFC, 0x00, 0x54, 0x88, 0x13, 0x80, 0x08, 0x08, 0x00, 0x01,
            0x00, 0x54, 0x00, 0x4B, 0x18, 0x8B, 0x15, 0x42, 0x8A, 0x4E, 0x40, 0xC4, 0x17, 0x08,
            0x01, 0xE0, 0x28, 0xFE, 0x20, 0x3D, 0xE6, 0x11, 0x64, 0x03,
        ];
        const RGB16_BT709_2X1_CODESTREAM: [u8; 42] = [
            0xFF, 0x0A, 0x00, 0x70, 0xFC, 0x00, 0x94, 0x22, 0x08, 0x00, 0x01, 0x00, 0x70, 0x00,
            0x4B, 0x18, 0x8B, 0x15, 0xC2, 0x11, 0xEC, 0x98, 0xA8, 0x46, 0x08, 0x11, 0x30, 0xAE,
            0x68, 0xE6, 0x2D, 0x10, 0x02, 0xC0, 0x35, 0xCC, 0xAC, 0x75, 0x90, 0x84, 0x27, 0x03,
        ];
        const RGB16_LINEAR_ICC_2X1_CODESTREAM: [u8; 102] = [
            0xFF, 0x0A, 0x00, 0x70, 0xFC, 0x80, 0xD0, 0xDB, 0x01, 0x09, 0xF3, 0x00, 0x05, 0xDC,
            0x3C, 0x06, 0x9F, 0x6B, 0xD4, 0x16, 0x6D, 0xDA, 0xB1, 0x70, 0x8B, 0xB0, 0x63, 0x4E,
            0x18, 0x6A, 0x5A, 0xB4, 0xF4, 0xEC, 0x1A, 0x1F, 0x3C, 0x4F, 0xFE, 0x0D, 0x7E, 0x5A,
            0xF6, 0xAC, 0x86, 0xA7, 0xE9, 0x69, 0xDC, 0x37, 0x12, 0x07, 0x67, 0x67, 0xEE, 0xC1,
            0x15, 0xB3, 0xD0, 0xAD, 0x03, 0x1B, 0xE3, 0x72, 0x48, 0x22, 0xD6, 0x1B, 0x90, 0xAD,
            0xA7, 0x07, 0x08, 0x00, 0x01, 0x00, 0x60, 0x00, 0x4B, 0x18, 0x8B, 0x15, 0x42, 0x11,
            0x6E, 0x4C, 0x67, 0x21, 0x44, 0xC0, 0xB8, 0xA2, 0x99, 0xB7, 0x40, 0x08, 0x00, 0x81,
            0xC0, 0x43, 0x20, 0x18,
        ];

        for (codestream, rgb) in [
            (
                &crate::jxl::RGB16_SRGB_2X1_CODESTREAM[..],
                [255, 128, 0, 17, 34, 51],
            ),
            (
                &crate::jxl::RGB_F32_LINEAR_2X1_CODESTREAM[..],
                [1, 1, 1, 2, 2, 2],
            ),
            (
                &crate::jxl::RGB_F8_LINEAR_2X1_CODESTREAM[..],
                [1, 1, 1, 2, 2, 2],
            ),
            (&RGB16_GAMMA_0_9_2X1_CODESTREAM[..], [3, 3, 3, 11, 11, 11]),
            (
                &RGB16_GAMMA_0_001_2X1_CODESTREAM[..],
                [46, 46, 46, 201, 201, 201],
            ),
            (&RGB16_BT709_2X1_CODESTREAM[..], [3, 3, 3, 5, 5, 5]),
            (&RGB16_LINEAR_ICC_2X1_CODESTREAM[..], [1, 1, 1, 2, 2, 2]),
        ] {
            assert_eq!(decode_image_from_bytes(codestream).unwrap().rgb, rgb);
        }
    }

    #[test]
    fn rejects_jxl_inputs_exceeding_the_production_cap_through_the_public_path() {
        let temp = tempfile::Builder::new().suffix(".jxl").tempfile().unwrap();
        std::fs::write(temp.path(), [0xFF, 0x0A]).unwrap();
        let file = std::fs::OpenOptions::new()
            .write(true)
            .open(temp.path())
            .unwrap();
        file.set_len(128 * 1024 * 1024 + 1).unwrap();
        drop(file);

        assert!(matches!(
            decode_image_from_path(temp.path().to_str().unwrap()),
            Err(ImageError::TooLarge(_))
        ));
    }

    const ANIMATED_8192X8192_JXL_PREFIX: [u8; 128] = [
        0xFF, 0x0A, 0xFA, 0xFF, 0x11, 0x0C, 0x20, 0x26, 0x08, 0x06, 0xD3, 0x07, 0x00, 0x00, 0x08,
        0x00, 0x00, 0x20, 0x00, 0x00, 0x00, 0x80, 0x14, 0x48, 0x81, 0x14, 0x48, 0x81, 0x14, 0x48,
        0x81, 0x14, 0x48, 0x81, 0x14, 0x48, 0x81, 0x14, 0x48, 0x81, 0x14, 0x48, 0x81, 0x14, 0x48,
        0x81, 0x14, 0x48, 0x81, 0x14, 0x48, 0x81, 0x14, 0x48, 0x81, 0x14, 0x48, 0x81, 0x14, 0x48,
        0x81, 0x14, 0x48, 0x81, 0x14, 0x48, 0x81, 0x14, 0x48, 0x81, 0x14, 0x48, 0x81, 0x14, 0x48,
        0x81, 0x14, 0x48, 0x81, 0x14, 0x48, 0x81, 0x14, 0x48, 0x81, 0x14, 0x48, 0x81, 0x14, 0x48,
        0x81, 0x14, 0x48, 0x81, 0x14, 0x48, 0x81, 0x14, 0x48, 0x81, 0x14, 0x48, 0x81, 0x14, 0x48,
        0x81, 0x14, 0x48, 0x81, 0x14, 0x48, 0x81, 0x14, 0x48, 0x81, 0x14, 0x48, 0x01, 0x19, 0x00,
        0x49, 0xA2, 0x54, 0xA8, 0x90, 0x04, 0xA2, 0x64,
    ];

    #[test]
    fn rejects_jxl_decodes_exceeding_the_memory_budget_through_the_public_path() {
        assert!(matches!(
            decode_image_from_bytes(&ANIMATED_8192X8192_JXL_PREFIX),
            Err(ImageError::TooLarge(_))
        ));
    }

    #[test]
    fn decode_image_from_path_on_white_composites_alpha_without_changing_shared_decode() {
        let rgba: [u8; 12] = [12, 34, 56, 0, 0, 0, 0, 128, 20, 80, 200, 255];
        let mut png = Vec::new();
        PngEncoder::new(&mut png)
            .write_image(&rgba, 3, 1, ColorType::Rgba8.into())
            .unwrap();
        let temp = tempfile::NamedTempFile::new().unwrap();
        std::fs::write(temp.path(), &png).unwrap();

        let on_white = super::decode_image_from_path_on_white(temp.path()).unwrap();
        assert_eq!(on_white.rgb, [255, 255, 255, 127, 127, 127, 20, 80, 200]);

        let shared = decode_image_from_path(temp.path().to_str().unwrap()).unwrap();
        assert_eq!(shared.rgb, [12, 34, 56, 0, 0, 0, 20, 80, 200]);
    }

    #[test]
    fn unsupported_cfa_tiff_returns_unsupported_while_corrupt_jpeg_stays_decode_error() {
        const CFA_TIFF: [u8; 74] = [
            0x49, 0x49, 0x2A, 0x00, 0x08, 0x00, 0x00, 0x00, // II* + IFD offset 8
            0x05, 0x00, // 5 IFD entries
            0x00, 0x01, 0x03, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00,
            0x00, // ImageWidth=1
            0x01, 0x01, 0x03, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00,
            0x00, // ImageLength=1
            0x02, 0x01, 0x03, 0x00, 0x01, 0x00, 0x00, 0x00, 0x08, 0x00, 0x00,
            0x00, // BitsPerSample=8
            0x03, 0x01, 0x03, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00,
            0x00, // Compression=1
            0x06, 0x01, 0x03, 0x00, 0x01, 0x00, 0x00, 0x00, 0x23, 0x80, 0x00,
            0x00, // Photometric=32803 (CFA)
            0x00, 0x00, 0x00, 0x00, // next IFD = 0
        ];
        assert!(matches!(
            decode_image_from_bytes(&CFA_TIFF),
            Err(ImageError::Unsupported(_))
        ));

        const CORRUPT_JPEG: [u8; 6] = [0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x02];
        assert!(matches!(
            decode_image_from_bytes(&CORRUPT_JPEG),
            Err(ImageError::Decode(_))
        ));

        let empty = tempfile::NamedTempFile::new().unwrap();
        assert!(matches!(
            decode_image_from_path(empty.path().to_str().unwrap()),
            Err(ImageError::Decode(_))
        ));
    }

    fn build_classic_tiff(
        little_endian: bool,
        entries: &[(u16, u16, u32, [u8; 4])],
        next_ifd_offset: u32,
        trailing_bytes: usize,
    ) -> Vec<u8> {
        let mut out = Vec::new();
        let push_u16 = |buf: &mut Vec<u8>, v: u16| {
            buf.extend_from_slice(&if little_endian {
                v.to_le_bytes()
            } else {
                v.to_be_bytes()
            });
        };
        let push_u32 = |buf: &mut Vec<u8>, v: u32| {
            buf.extend_from_slice(&if little_endian {
                v.to_le_bytes()
            } else {
                v.to_be_bytes()
            });
        };
        out.extend_from_slice(if little_endian { b"II" } else { b"MM" });
        push_u16(&mut out, 42);
        push_u32(&mut out, 8);
        push_u16(&mut out, entries.len() as u16);
        for &(tag, field_type, count, value) in entries {
            push_u16(&mut out, tag);
            push_u16(&mut out, field_type);
            push_u32(&mut out, count);
            out.extend_from_slice(&value);
        }
        push_u32(&mut out, next_ifd_offset);
        out.resize(out.len() + trailing_bytes, 0);
        out
    }

    #[test]
    fn tiff_containers_without_ifd0_dimensions_return_unsupported_while_incomplete_tiffs_stay_decode_error()
     {
        let sub_ifds_tiff = build_classic_tiff(true, &[(0x014A, 4, 1, 26u32.to_le_bytes())], 0, 0);
        assert!(matches!(
            decode_image_from_bytes(&sub_ifds_tiff),
            Err(ImageError::Unsupported(_))
        ));

        let dng_version_tiff = build_classic_tiff(true, &[(0xC612, 1, 4, [1, 4, 0, 0])], 0, 0);
        assert!(matches!(
            decode_image_from_bytes(&dng_version_tiff),
            Err(ImageError::Unsupported(_))
        ));

        let jpeg_preview_be_tiff =
            build_classic_tiff(false, &[(0x0201, 4, 1, 26u32.to_be_bytes())], 0, 0);
        assert!(matches!(
            decode_image_from_bytes(&jpeg_preview_be_tiff),
            Err(ImageError::Unsupported(_))
        ));

        let multi_ifd_tiff = build_classic_tiff(true, &[(0x0112, 3, 1, [1, 0, 0, 0])], 26, 6);
        assert!(matches!(
            decode_image_from_bytes(&multi_ifd_tiff),
            Err(ImageError::Unsupported(_))
        ));

        let arw_tiff = build_classic_tiff(
            true,
            &[
                (0x014A, 4, 1, 38u32.to_le_bytes()),
                (0x0201, 4, 1, 38u32.to_le_bytes()),
            ],
            0,
            0,
        );
        let temp_arw = tempfile::Builder::new().suffix(".arw").tempfile().unwrap();
        std::fs::write(temp_arw.path(), &arw_tiff).unwrap();
        assert!(matches!(
            decode_image_from_path(temp_arw.path().to_str().unwrap()),
            Err(ImageError::Unsupported(_))
        ));

        let missing_length_tiff = build_classic_tiff(
            true,
            &[
                (0x0100, 3, 1, [1, 0, 0, 0]),
                (0x014A, 4, 1, 38u32.to_le_bytes()),
            ],
            0,
            0,
        );
        assert!(matches!(
            decode_image_from_bytes(&missing_length_tiff),
            Err(ImageError::Unsupported(_))
        ));

        let header_next_ifd_tiff = build_classic_tiff(true, &[(0x0103, 3, 1, [1, 0, 0, 0])], 4, 0);
        assert!(matches!(
            decode_image_from_bytes(&header_next_ifd_tiff),
            Err(ImageError::Decode(_))
        ));

        let truncated_next_ifd_tiff =
            build_classic_tiff(true, &[(0x0103, 3, 1, [1, 0, 0, 0])], 26, 2);
        assert!(matches!(
            decode_image_from_bytes(&truncated_next_ifd_tiff),
            Err(ImageError::Decode(_))
        ));

        let incomplete_tiff = build_classic_tiff(true, &[(0x0103, 3, 1, [1, 0, 0, 0])], 0, 0);
        assert!(matches!(
            decode_image_from_bytes(&incomplete_tiff),
            Err(ImageError::Decode(_))
        ));

        let oob_next_ifd_tiff =
            build_classic_tiff(true, &[(0x0103, 3, 1, [1, 0, 0, 0])], 0xFFFF_FFFF, 0);
        assert!(matches!(
            decode_image_from_bytes(&oob_next_ifd_tiff),
            Err(ImageError::Decode(_))
        ));

        let empty_ifd_tiff = build_classic_tiff(true, &[], 0, 0);
        assert!(matches!(
            decode_image_from_bytes(&empty_ifd_tiff),
            Err(ImageError::Decode(_))
        ));
    }
}
