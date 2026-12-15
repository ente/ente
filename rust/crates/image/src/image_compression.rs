use std::{
    fs,
    io::Cursor,
    path::{Path, PathBuf},
};

use fast_image_resize::{
    FilterType, PixelType, ResizeAlg, ResizeOptions, Resizer,
    images::{Image as FirImage, ImageRef as FirImageRef},
};
use image::{
    AnimationDecoder, ColorType, ImageEncoder,
    codecs::{
        gif::GifDecoder, jpeg::JpegEncoder, png::PngDecoder, png::PngEncoder, webp::WebPDecoder,
    },
};

use crate::{
    decode::{decode_image_from_bytes, decode_image_from_bytes_on_white},
    error::{ImageError, ImageResult},
    types::DecodedImage,
};

pub const FACE_THUMBNAIL_JPEG_QUALITY: u8 = 90;
pub const FACE_THUMBNAIL_MIN_DIMENSION: u32 = 512;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum EncodedImageFormat {
    Jpeg { quality: u8 },
    Png,
}

pub fn compress_image_bytes_to_jpeg(
    image_bytes: &[u8],
    max_long_edge: u32,
    quality: u8,
) -> ImageResult<Vec<u8>> {
    let decoded = decode_image_from_bytes(image_bytes)?;
    compress_decoded_to_jpeg(&decoded, max_long_edge, quality)
}

pub fn prepare_photo_without_metadata(
    input: &Path,
    output_dir: &Path,
    stem: &str,
    jpeg_quality: u8,
) -> ImageResult<PathBuf> {
    if stem.is_empty() || stem == "." || stem == ".." || stem.contains('/') || stem.contains('\\') {
        return Err(ImageError::Postprocess(
            "invalid output file stem".to_string(),
        ));
    }

    if let Some(ext) = ente_exif::strip_extension(input).map_err(|e| {
        ImageError::Decode(format!(
            "failed to inspect input image '{}': {e}",
            input.display()
        ))
    })? {
        let output = output_dir.join(format!("{stem}{ext}"));
        ente_exif::strip_file(input, &output)
            .map_err(|e| ImageError::Postprocess(format!("failed to strip metadata: {e}")))?;
        return Ok(output);
    }

    let output = output_dir.join(format!("{stem}.jpg"));
    convert_file_to_jpeg(input, &output, None, jpeg_quality)?;
    Ok(output)
}

pub fn convert_file_to_jpeg(
    input: &Path,
    output: &Path,
    max_long_edge: Option<u32>,
    quality: u8,
) -> ImageResult<()> {
    if same_path(input, output) {
        return Err(ImageError::Postprocess(
            "input and output paths must differ".to_string(),
        ));
    }
    let bytes = fs::read(input).map_err(|e| {
        ImageError::Decode(format!(
            "failed to read input image '{}': {e}",
            input.display()
        ))
    })?;
    let jpeg = convert_to_jpeg_bytes(&bytes, max_long_edge, quality)?;
    if let Err(e) = fs::write(output, &jpeg) {
        let _ = fs::remove_file(output);
        return Err(ImageError::Postprocess(format!(
            "failed to write output JPEG '{}': {e}",
            output.display()
        )));
    }
    Ok(())
}

fn same_path(input: &Path, output: &Path) -> bool {
    input == output
        || matches!(
            (fs::canonicalize(input), fs::canonicalize(output)),
            (Ok(a), Ok(b)) if a == b
        )
}

pub fn convert_to_jpeg_bytes(
    bytes: &[u8],
    max_long_edge: Option<u32>,
    quality: u8,
) -> ImageResult<Vec<u8>> {
    reject_animated_image(bytes)?;
    let decoded = decode_image_from_bytes_on_white(bytes)?;
    let jpeg = match max_long_edge {
        Some(max_long_edge) => compress_decoded_to_jpeg(&decoded, max_long_edge, quality)?,
        None => encode_rgb(
            &decoded.rgb,
            decoded.dimensions.width,
            decoded.dimensions.height,
            EncodedImageFormat::Jpeg { quality },
        )?,
    };
    ente_exif::verify_clean(&mut Cursor::new(&jpeg))
        .map_err(|e| ImageError::Postprocess(format!("converted JPEG failed verification: {e}")))?;
    Ok(jpeg)
}

fn reject_animated_image(bytes: &[u8]) -> ImageResult<()> {
    if bytes.starts_with(b"\x89PNG\r\n\x1a\n") {
        let decoder = PngDecoder::new(Cursor::new(bytes))?;
        if decoder.is_apng()? {
            return Err(ImageError::Decode(
                "animated PNG cannot be converted to JPEG".to_string(),
            ));
        }
    } else if bytes.starts_with(b"RIFF") && bytes.get(8..12) == Some(b"WEBP") {
        let decoder = WebPDecoder::new(Cursor::new(bytes))?;
        if decoder.has_animation() {
            return Err(ImageError::Decode(
                "animated WebP cannot be converted to JPEG".to_string(),
            ));
        }
    } else if bytes.starts_with(b"GIF87a") || bytes.starts_with(b"GIF89a") {
        let decoder = GifDecoder::new(Cursor::new(bytes))?;
        let mut frames = decoder.into_frames();
        if let Some(first) = frames.next() {
            first?;
        }
        if let Some(second) = frames.next() {
            second?;
            return Err(ImageError::Decode(
                "animated GIF cannot be converted to JPEG".to_string(),
            ));
        }
    }
    Ok(())
}

pub fn compress_decoded_to_jpeg(
    decoded: &DecodedImage,
    max_long_edge: u32,
    quality: u8,
) -> ImageResult<Vec<u8>> {
    if max_long_edge == 0 {
        return Err(ImageError::Postprocess(
            "max long edge must be greater than zero".to_string(),
        ));
    }
    if decoded.dimensions.width == 0 || decoded.dimensions.height == 0 {
        return Err(ImageError::Postprocess(
            "cannot compress image with zero width or height".to_string(),
        ));
    }

    let (width, height) = target_dimensions(
        decoded.dimensions.width,
        decoded.dimensions.height,
        max_long_edge,
    )?;

    if width == decoded.dimensions.width && height == decoded.dimensions.height {
        return encode_rgb(
            &decoded.rgb,
            width,
            height,
            EncodedImageFormat::Jpeg { quality },
        );
    }

    let resized = resize_rgb(decoded, width, height)?;
    encode_rgb(
        resized.buffer(),
        width,
        height,
        EncodedImageFormat::Jpeg { quality },
    )
}

pub fn encode_rgb(
    rgb_bytes: &[u8],
    width: u32,
    height: u32,
    format: EncodedImageFormat,
) -> ImageResult<Vec<u8>> {
    if width == 0 || height == 0 {
        return Err(ImageError::Postprocess(
            "cannot encode image with zero width or height".to_string(),
        ));
    }

    let expected_len = width as usize * height as usize * 3;
    if rgb_bytes.len() != expected_len {
        return Err(ImageError::Postprocess(format!(
            "invalid RGB buffer length {}, expected {} for {}x{}",
            rgb_bytes.len(),
            expected_len,
            width,
            height
        )));
    }

    let mut encoded = Vec::new();
    match format {
        EncodedImageFormat::Jpeg { quality } => {
            JpegEncoder::new_with_quality(&mut encoded, quality)
                .write_image(rgb_bytes, width, height, ColorType::Rgb8.into())
                .map_err(|e| ImageError::Postprocess(format!("failed to encode JPEG: {e}")))?;
        }
        EncodedImageFormat::Png => {
            PngEncoder::new(&mut encoded)
                .write_image(rgb_bytes, width, height, ColorType::Rgb8.into())
                .map_err(|e| ImageError::Postprocess(format!("failed to encode PNG: {e}")))?;
        }
    }
    Ok(encoded)
}

fn target_dimensions(width: u32, height: u32, max_long_edge: u32) -> ImageResult<(u32, u32)> {
    if width == 0 || height == 0 || max_long_edge == 0 {
        return Err(ImageError::Postprocess(
            "cannot compute resize dimensions with zero input".to_string(),
        ));
    }

    let long_edge = width.max(height);
    if long_edge <= max_long_edge {
        return Ok((width, height));
    }

    let scaled_width = scaled_dimension(width, long_edge, max_long_edge)?;
    let scaled_height = scaled_dimension(height, long_edge, max_long_edge)?;
    Ok((scaled_width, scaled_height))
}

fn scaled_dimension(
    value: u32,
    original_long_edge: u32,
    target_long_edge: u32,
) -> ImageResult<u32> {
    if original_long_edge == 0 {
        return Err(ImageError::Postprocess(
            "cannot scale with zero long edge".to_string(),
        ));
    }

    let numerator = u128::from(value) * u128::from(target_long_edge);
    let denominator = u128::from(original_long_edge);
    let rounded = (numerator + (denominator / 2)) / denominator;
    u32::try_from(rounded.max(1))
        .map_err(|_| ImageError::Postprocess("scaled dimension exceeds u32".to_string()))
}

fn resize_rgb(
    decoded: &DecodedImage,
    target_width: u32,
    target_height: u32,
) -> ImageResult<FirImage<'static>> {
    let source = FirImageRef::new(
        decoded.dimensions.width,
        decoded.dimensions.height,
        decoded.rgb.as_slice(),
        PixelType::U8x3,
    )
    .map_err(|e| ImageError::Postprocess(format!("failed to create resize source image: {e}")))?;

    let mut resized = FirImage::new(target_width, target_height, PixelType::U8x3);
    let mut resizer = Resizer::new();
    let options = ResizeOptions::new().resize_alg(ResizeAlg::Convolution(FilterType::Lanczos3));
    resizer
        .resize(&source, &mut resized, Some(&options))
        .map_err(|e| ImageError::Postprocess(format!("failed to resize image: {e}")))?;

    Ok(resized)
}

#[cfg(test)]
mod tests {
    use std::{fs, io::Cursor};

    use image::{
        ColorType, DynamicImage, ImageEncoder, ImageFormat, RgbImage,
        codecs::{png::PngEncoder, webp::WebPEncoder},
    };
    use tempfile::tempdir;

    use super::{
        EncodedImageFormat, FACE_THUMBNAIL_JPEG_QUALITY, compress_image_bytes_to_jpeg,
        convert_file_to_jpeg, convert_to_jpeg_bytes, encode_rgb, prepare_photo_without_metadata,
        target_dimensions,
    };
    use crate::decode::decode_image_from_bytes;

    #[test]
    fn encode_rgb_jpeg_produces_valid_jpeg() {
        let rgb = vec![255, 0, 0, 0, 255, 0, 0, 0, 255, 255, 255, 255];
        let encoded = encode_rgb(
            &rgb,
            2,
            2,
            EncodedImageFormat::Jpeg {
                quality: FACE_THUMBNAIL_JPEG_QUALITY,
            },
        )
        .expect("jpeg encoding should succeed");

        assert!(!encoded.is_empty());
        image::load_from_memory_with_format(&encoded, ImageFormat::Jpeg)
            .expect("encoded bytes should be valid JPEG");
    }

    #[test]
    fn encode_rgb_rejects_invalid_buffer_size() {
        let invalid_rgb = vec![0, 1, 2];
        let result = encode_rgb(
            &invalid_rgb,
            2,
            2,
            EncodedImageFormat::Jpeg {
                quality: FACE_THUMBNAIL_JPEG_QUALITY,
            },
        );

        assert!(result.is_err());
    }

    #[test]
    fn target_dimensions_cap_long_edge_without_upscaling() {
        assert_eq!(target_dimensions(2000, 1000, 1080).unwrap(), (1080, 540));
        assert_eq!(target_dimensions(400, 200, 1080).unwrap(), (400, 200));
    }

    #[test]
    fn compress_image_bytes_to_jpeg_caps_long_edge() {
        let input = png_bytes(2000, 1000);
        let encoded =
            compress_image_bytes_to_jpeg(&input, 1080, 85).expect("compression should succeed");
        let decoded = image::load_from_memory_with_format(&encoded, ImageFormat::Jpeg)
            .expect("compressed bytes should be valid JPEG");

        assert_eq!(decoded.width(), 1080);
        assert_eq!(decoded.height(), 540);
    }

    #[test]
    fn compress_image_bytes_to_jpeg_does_not_upscale() {
        let input = png_bytes(64, 32);
        let encoded =
            compress_image_bytes_to_jpeg(&input, 1080, 85).expect("compression should succeed");
        let decoded = image::load_from_memory_with_format(&encoded, ImageFormat::Jpeg)
            .expect("compressed bytes should be valid JPEG");

        assert_eq!(decoded.width(), 64);
        assert_eq!(decoded.height(), 32);
    }

    #[test]
    fn compress_image_bytes_to_jpeg_rejects_invalid_input() {
        let result = compress_image_bytes_to_jpeg(b"not an image", 1080, 85);

        assert!(result.is_err());
    }

    fn png_bytes(width: u32, height: u32) -> Vec<u8> {
        let image = RgbImage::from_fn(width, height, |x, y| {
            image::Rgb([(x % 255) as u8, (y % 255) as u8, ((x + y) % 255) as u8])
        });
        let mut encoded = Cursor::new(Vec::new());
        DynamicImage::ImageRgb8(image)
            .write_to(&mut encoded, ImageFormat::Png)
            .expect("test PNG encoding should succeed");
        encoded.into_inner()
    }

    fn minimal_gif(frames: usize, xmp_packet: Option<&[u8]>) -> Vec<u8> {
        let mut bytes = b"GIF89a".to_vec();
        bytes.extend_from_slice(&1u16.to_le_bytes());
        bytes.extend_from_slice(&1u16.to_le_bytes());
        bytes.push(0x80);
        bytes.push(0);
        bytes.push(0);
        bytes.extend_from_slice(&[0, 0, 0, 255, 255, 255]);
        if let Some(xmp) = xmp_packet {
            bytes.extend_from_slice(&[0x21, 0xff, 11]);
            bytes.extend_from_slice(b"XMP DataXMP");
            bytes.extend_from_slice(xmp);
            bytes.push(0x01);
            bytes.extend((0u8..=255).rev());
            bytes.push(0x00);
        }
        for _ in 0..frames {
            bytes.push(0x2c);
            bytes.extend_from_slice(&0u16.to_le_bytes());
            bytes.extend_from_slice(&0u16.to_le_bytes());
            bytes.extend_from_slice(&1u16.to_le_bytes());
            bytes.extend_from_slice(&1u16.to_le_bytes());
            bytes.push(0);
            bytes.push(2);
            bytes.extend_from_slice(&[2, 0x4c, 0x01, 0]);
        }
        bytes.push(0x3b);
        bytes
    }

    fn animated_webp_bytes() -> Vec<u8> {
        let mut single_webp = Vec::new();
        WebPEncoder::new_lossless(&mut single_webp)
            .write_image(&[10, 20, 30, 255], 1, 1, ColorType::Rgba8.into())
            .unwrap();
        let vp8l_chunk = &single_webp[12..];

        let mut anmf_payload = Vec::new();
        anmf_payload.extend_from_slice(&[0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 100, 0, 0, 0]);
        anmf_payload.extend_from_slice(vp8l_chunk);

        let mut body = b"WEBP".to_vec();
        body.extend_from_slice(b"VP8X");
        body.extend_from_slice(&10u32.to_le_bytes());
        body.extend_from_slice(&[0x02, 0, 0, 0, 0, 0, 0, 0, 0, 0]);

        body.extend_from_slice(b"ANIM");
        body.extend_from_slice(&6u32.to_le_bytes());
        body.extend_from_slice(&[0, 0, 0, 0, 0, 0]);

        for _ in 0..2 {
            body.extend_from_slice(b"ANMF");
            body.extend_from_slice(&(anmf_payload.len() as u32).to_le_bytes());
            body.extend_from_slice(&anmf_payload);
            if anmf_payload.len() % 2 == 1 {
                body.push(0);
            }
        }

        let mut bytes = b"RIFF".to_vec();
        bytes.extend_from_slice(&(body.len() as u32).to_le_bytes());
        bytes.extend_from_slice(&body);
        bytes
    }

    fn animated_png_bytes() -> Vec<u8> {
        let mut out = Vec::new();
        {
            let mut encoder = png::Encoder::new(&mut out, 1, 1);
            encoder.set_color(png::ColorType::Rgba);
            encoder.set_depth(png::BitDepth::Eight);
            encoder.set_animated(2, 0).unwrap();
            let mut writer = encoder.write_header().unwrap();
            writer.write_image_data(&[10, 20, 30, 255]).unwrap();
            writer.write_image_data(&[40, 50, 60, 255]).unwrap();
        }
        out
    }

    #[test]
    fn convert_file_to_jpeg_resizes_and_strips_metadata() {
        let dir = tempdir().unwrap();
        let input = dir.path().join("in.png");
        let output = dir.path().join("out.jpg");
        fs::write(&input, png_bytes(32, 16)).unwrap();

        convert_file_to_jpeg(&input, &output, Some(16), 85).unwrap();

        let out_bytes = fs::read(&output).unwrap();
        ente_exif::verify_clean(&mut Cursor::new(&out_bytes)).unwrap();
        let meta = ente_exif::read(
            &mut Cursor::new(&out_bytes),
            ente_exif::Mode::Details,
            ente_exif::Limits::default(),
        )
        .unwrap();
        assert_eq!(meta.format, ente_exif::Format::Jpeg);
        let dims = meta.dimensions.unwrap();
        assert_eq!((dims.width, dims.height), (16, 8));
    }

    #[test]
    fn convert_to_jpeg_bytes_full_size_applies_orientation_and_strips_exif() {
        let clean_jpeg = encode_rgb(
            &vec![120u8; 32 * 16 * 3],
            32,
            16,
            EncodedImageFormat::Jpeg { quality: 90 },
        )
        .unwrap();
        let mut tiff = b"II*\0\x08\0\0\0".to_vec();
        tiff.extend_from_slice(&2u16.to_le_bytes());
        tiff.extend_from_slice(&0x010fu16.to_le_bytes());
        tiff.extend_from_slice(&2u16.to_le_bytes());
        tiff.extend_from_slice(&6u32.to_le_bytes());
        tiff.extend_from_slice(&(8u32 + 2 + 24 + 4).to_le_bytes());
        tiff.extend_from_slice(&0x0112u16.to_le_bytes());
        tiff.extend_from_slice(&3u16.to_le_bytes());
        tiff.extend_from_slice(&1u32.to_le_bytes());
        tiff.extend_from_slice(&6u16.to_le_bytes());
        tiff.extend_from_slice(&0u16.to_le_bytes());
        tiff.extend_from_slice(&0u32.to_le_bytes());
        tiff.extend_from_slice(b"Canon\0");
        let mut payload = b"Exif\0\0".to_vec();
        payload.extend_from_slice(&tiff);
        let mut src = Vec::new();
        src.extend_from_slice(&clean_jpeg[..2]);
        src.extend_from_slice(&[0xff, 0xe1]);
        src.extend_from_slice(&((payload.len() + 2) as u16).to_be_bytes());
        src.extend_from_slice(&payload);
        src.extend_from_slice(&clean_jpeg[2..]);

        let out_bytes = convert_to_jpeg_bytes(&src, None, 92).unwrap();
        ente_exif::verify_clean(&mut Cursor::new(&out_bytes)).unwrap();
        assert!(!out_bytes.windows(5).any(|w| w == b"Canon"));

        let meta = ente_exif::read(
            &mut Cursor::new(&out_bytes),
            ente_exif::Mode::Details,
            ente_exif::Limits::default(),
        )
        .unwrap();
        assert_eq!(meta.orientation(), None);
        assert!(meta.tags.is_empty());
        let dims = meta.dimensions.unwrap();
        assert_eq!((dims.width, dims.height), (16, 32));
    }

    #[test]
    fn convert_to_jpeg_bytes_composites_transparent_pixels_onto_white() {
        let rgba = [10u8, 20, 30, 0].repeat(16);
        let mut png = Vec::new();
        PngEncoder::new(&mut png)
            .write_image(&rgba, 4, 4, ColorType::Rgba8.into())
            .unwrap();

        let out_bytes = convert_to_jpeg_bytes(&png, None, 92).unwrap();
        ente_exif::verify_clean(&mut Cursor::new(&out_bytes)).unwrap();
        let decoded = decode_image_from_bytes(&out_bytes).unwrap();
        assert_eq!(
            (decoded.dimensions.width, decoded.dimensions.height),
            (4, 4)
        );
        assert!(
            decoded
                .rgb
                .as_chunks::<3>()
                .0
                .iter()
                .all(|p| p[0] >= 254 && p[1] >= 254 && p[2] >= 254)
        );
    }

    #[test]
    fn convert_to_jpeg_bytes_rejects_animated_gif_webp_and_apng() {
        let err = convert_to_jpeg_bytes(&minimal_gif(2, None), Some(2048), 85).unwrap_err();
        assert!(err.to_string().contains("animated GIF"));

        let err = convert_to_jpeg_bytes(&animated_webp_bytes(), Some(2048), 85).unwrap_err();
        assert!(err.to_string().contains("animated WebP"));

        let err = convert_to_jpeg_bytes(&animated_png_bytes(), Some(2048), 85).unwrap_err();
        assert!(err.to_string().contains("animated PNG"));
    }

    #[test]
    fn convert_to_jpeg_bytes_accepts_static_gif_with_xmp_trailer() {
        let gif = minimal_gif(1, Some(b"<x:xmpmeta/>"));
        let out_bytes = convert_to_jpeg_bytes(&gif, Some(2048), 85).unwrap();
        ente_exif::verify_clean(&mut Cursor::new(&out_bytes)).unwrap();
        assert!(!out_bytes.windows(9).any(|w| w == b"x:xmpmeta"));
    }

    #[test]
    fn convert_file_to_jpeg_rejects_same_input_and_output_without_modifying_file() {
        let dir = tempdir().unwrap();
        let file = dir.path().join("in.png");
        let original = png_bytes(8, 8);
        fs::write(&file, &original).unwrap();

        let err = convert_file_to_jpeg(&file, &file, Some(4), 85).unwrap_err();
        assert!(
            err.to_string()
                .contains("input and output paths must differ")
        );
        assert_eq!(fs::read(&file).unwrap(), original);
    }

    #[test]
    fn prepare_photo_without_metadata_strips_png_losslessly_and_converts_static_gif() {
        let dir = tempdir().unwrap();
        let out_dir = dir.path().join("out");
        fs::create_dir_all(&out_dir).unwrap();

        let png_in = dir.path().join("photo.png");
        fs::write(&png_in, png_bytes(16, 12)).unwrap();
        let png_out = prepare_photo_without_metadata(&png_in, &out_dir, "Photo 1", 92).unwrap();
        assert_eq!(png_out, out_dir.join("Photo 1.png"));
        ente_exif::verify_clean(&mut Cursor::new(fs::read(&png_out).unwrap())).unwrap();

        let gif_in = dir.path().join("still.gif");
        fs::write(&gif_in, minimal_gif(1, Some(b"<x:xmpmeta/>"))).unwrap();
        let gif_out = prepare_photo_without_metadata(&gif_in, &out_dir, "Photo 2", 92).unwrap();
        assert_eq!(gif_out, out_dir.join("Photo 2.jpg"));
        let gif_bytes = fs::read(&gif_out).unwrap();
        ente_exif::verify_clean(&mut Cursor::new(&gif_bytes)).unwrap();
        assert!(!gif_bytes.windows(9).any(|w| w == b"x:xmpmeta"));

        let err = prepare_photo_without_metadata(&png_in, &out_dir, "../bad", 92).unwrap_err();
        assert!(err.to_string().contains("invalid output file stem"));
    }
}
