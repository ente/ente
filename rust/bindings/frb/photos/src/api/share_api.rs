use std::fs::{self, File};
use std::io::{BufReader, BufWriter, Cursor, Write};
use std::path::Path;

use ente_image::decode::decode_image_from_bytes_on_white;
use ente_image::image_compression::compress_decoded_to_jpeg;

const VP8X_FLAG_ANIMATION: u8 = 0x02;

pub fn strip_image_metadata(input_path: String, output_path: String) -> Result<(), String> {
    validate_distinct_paths(&input_path, &output_path)?;

    let input_file =
        File::open(&input_path).map_err(|e| format!("failed to open input image: {e}"))?;
    let mut reader = BufReader::new(input_file);

    let output_file =
        File::create(&output_path).map_err(|e| format!("failed to create output image: {e}"))?;
    let mut writer = BufWriter::new(output_file);

    if let Err(e) = ente_exif::strip(&mut reader, &mut writer) {
        drop(writer);
        let _ = fs::remove_file(&output_path);
        return Err(format!("failed to strip metadata: {e}"));
    }

    if let Err(e) = writer.flush() {
        drop(writer);
        let _ = fs::remove_file(&output_path);
        return Err(format!("failed to flush stripped image: {e}"));
    }
    drop(writer);
    drop(reader);

    let verify_file = File::open(&output_path).map_err(|e| {
        let _ = fs::remove_file(&output_path);
        format!("failed to reopen output image: {e}")
    })?;
    let mut verify_reader = BufReader::new(verify_file);
    if let Err(e) = ente_exif::verify_clean(&mut verify_reader) {
        drop(verify_reader);
        let _ = fs::remove_file(&output_path);
        return Err(format!("stripped image failed verification: {e}"));
    }

    Ok(())
}

pub fn convert_to_jpeg(
    input_path: String,
    output_path: String,
    max_long_edge: u32,
    quality: u8,
) -> Result<(), String> {
    validate_distinct_paths(&input_path, &output_path)?;
    if max_long_edge == 0 {
        return Err("max_long_edge must be greater than zero".to_string());
    }
    if !(1..=100).contains(&quality) {
        return Err("quality must be between 1 and 100".to_string());
    }

    let bytes = fs::read(&input_path).map_err(|e| format!("failed to read input image: {e}"))?;
    reject_animated_gif_or_webp(&bytes)?;

    let decoded = decode_image_from_bytes_on_white(&bytes)
        .map_err(|e| format!("failed to decode image: {e}"))?;
    let jpeg = compress_decoded_to_jpeg(&decoded, max_long_edge, quality)
        .map_err(|e| format!("failed to convert image: {e}"))?;

    ente_exif::verify_clean(&mut Cursor::new(&jpeg))
        .map_err(|e| format!("converted JPEG failed verification: {e}"))?;

    if let Err(e) = fs::write(&output_path, &jpeg) {
        let _ = fs::remove_file(&output_path);
        return Err(format!("failed to write output JPEG: {e}"));
    }

    Ok(())
}

fn validate_distinct_paths(input_path: &str, output_path: &str) -> Result<(), String> {
    if input_path.is_empty() || output_path.is_empty() {
        return Err("input_path and output_path must be non-empty".to_string());
    }
    let input = Path::new(input_path);
    let output = Path::new(output_path);
    if input == output {
        return Err("output_path must differ from input_path".to_string());
    }
    if let (Ok(cin), Ok(cout)) = (fs::canonicalize(input), fs::canonicalize(output))
        && cin == cout
    {
        return Err("output_path must differ from input_path".to_string());
    }
    Ok(())
}

fn reject_animated_gif_or_webp(bytes: &[u8]) -> Result<(), String> {
    if bytes.starts_with(b"GIF87a") || bytes.starts_with(b"GIF89a") {
        if is_animated_gif(bytes)? {
            return Err("animated GIF cannot be converted to JPEG".to_string());
        }
        return Ok(());
    }
    if bytes.starts_with(b"RIFF") && bytes.get(8..12) == Some(b"WEBP") {
        if is_animated_webp(bytes)? {
            return Err("animated WebP cannot be converted to JPEG".to_string());
        }
        return Ok(());
    }
    Ok(())
}

fn is_animated_gif(bytes: &[u8]) -> Result<bool, String> {
    if bytes.len() < 13 {
        return Err("malformed GIF header".to_string());
    }
    let packed = bytes[10];
    let mut pos = 13usize;
    if packed & 0x80 != 0 {
        let gct_size = 3usize << ((packed & 0x07) + 1);
        pos = pos
            .checked_add(gct_size)
            .ok_or_else(|| "GIF global color table overflow".to_string())?;
        if pos > bytes.len() {
            return Err("truncated GIF global color table".to_string());
        }
    }

    let mut frames = 0u32;
    while pos < bytes.len() {
        match bytes[pos] {
            0x2c => {
                frames += 1;
                if frames >= 2 {
                    return Ok(true);
                }
                if pos + 10 > bytes.len() {
                    return Err("truncated GIF image descriptor".to_string());
                }
                let local_packed = bytes[pos + 9];
                pos += 10;
                if local_packed & 0x80 != 0 {
                    let lct_size = 3usize << ((local_packed & 0x07) + 1);
                    pos = pos
                        .checked_add(lct_size)
                        .ok_or_else(|| "GIF local color table overflow".to_string())?;
                }
                // LZW minimum code size byte.
                pos = pos
                    .checked_add(1)
                    .ok_or_else(|| "GIF image data overflow".to_string())?;
                if pos > bytes.len() {
                    return Err("truncated GIF image data".to_string());
                }
                pos = skip_gif_subblocks(bytes, pos)?;
            }
            0x21 => {
                if pos + 2 > bytes.len() {
                    return Err("truncated GIF extension".to_string());
                }
                pos = skip_gif_subblocks(bytes, pos + 2)?;
            }
            0x3b => return Ok(false),
            0x00 => {
                pos += 1;
            }
            _ => return Err("malformed GIF block".to_string()),
        }
    }

    if frames == 0 {
        return Err("GIF has no image frames".to_string());
    }
    Ok(false)
}

fn skip_gif_subblocks(bytes: &[u8], mut pos: usize) -> Result<usize, String> {
    loop {
        let Some(&len) = bytes.get(pos) else {
            return Err("truncated GIF subblock".to_string());
        };
        pos += 1;
        if len == 0 {
            return Ok(pos);
        }
        pos = pos
            .checked_add(usize::from(len))
            .ok_or_else(|| "GIF subblock overflow".to_string())?;
        if pos > bytes.len() {
            return Err("truncated GIF subblock payload".to_string());
        }
    }
}

fn is_animated_webp(bytes: &[u8]) -> Result<bool, String> {
    if bytes.len() < 12 {
        return Err("malformed WebP header".to_string());
    }
    let riff_size = u32::from_le_bytes([bytes[4], bytes[5], bytes[6], bytes[7]]) as usize;
    let end = riff_size
        .checked_add(8)
        .ok_or_else(|| "WebP RIFF size overflow".to_string())?;
    if end < 12 || end > bytes.len() {
        return Err("malformed WebP RIFF size".to_string());
    }

    let mut pos = 12usize;
    while pos < end {
        if end - pos < 8 {
            return Err("truncated WebP chunk header".to_string());
        }
        let kind = &bytes[pos..pos + 4];
        let chunk_len = u32::from_le_bytes([
            bytes[pos + 4],
            bytes[pos + 5],
            bytes[pos + 6],
            bytes[pos + 7],
        ]) as usize;
        let padded_total = 8usize
            .checked_add(chunk_len)
            .and_then(|v| v.checked_add(chunk_len & 1))
            .ok_or_else(|| "WebP chunk length overflow".to_string())?;
        if padded_total > end - pos {
            return Err("truncated WebP chunk".to_string());
        }
        if kind == b"VP8X" {
            if chunk_len != 10 {
                return Err("malformed WebP VP8X chunk".to_string());
            }
            if bytes[pos + 8] & VP8X_FLAG_ANIMATION != 0 {
                return Ok(true);
            }
        } else if matches!(kind, b"ANIM" | b"ANMF") {
            return Ok(true);
        }
        pos += padded_total;
    }

    Ok(false)
}

#[cfg(test)]
mod tests {
    use super::*;
    use ente_image::decode::decode_image_from_bytes;
    use ente_image::image_compression::{EncodedImageFormat, encode_rgb};
    use tempfile::tempdir;

    fn jpeg_segment(marker: u8, payload: &[u8]) -> Vec<u8> {
        let mut seg = Vec::with_capacity(4 + payload.len());
        seg.extend_from_slice(&[0xff, marker]);
        seg.extend_from_slice(&((payload.len() + 2) as u16).to_be_bytes());
        seg.extend_from_slice(payload);
        seg
    }

    fn exif_segment(orientation: Option<u16>) -> Vec<u8> {
        let count: u16 = if orientation.is_some() { 2 } else { 1 };
        let value_offset = 8u32 + 2 + u32::from(count) * 12 + 4;
        let mut tiff = Vec::new();
        tiff.extend_from_slice(b"II*\0\x08\0\0\0");
        tiff.extend_from_slice(&count.to_le_bytes());
        tiff.extend_from_slice(&0x010fu16.to_le_bytes());
        tiff.extend_from_slice(&2u16.to_le_bytes());
        tiff.extend_from_slice(&6u32.to_le_bytes());
        tiff.extend_from_slice(&value_offset.to_le_bytes());
        if let Some(orient) = orientation {
            tiff.extend_from_slice(&0x0112u16.to_le_bytes());
            tiff.extend_from_slice(&3u16.to_le_bytes());
            tiff.extend_from_slice(&1u32.to_le_bytes());
            tiff.extend_from_slice(&orient.to_le_bytes());
            tiff.extend_from_slice(&0u16.to_le_bytes());
        }
        tiff.extend_from_slice(&0u32.to_le_bytes());
        tiff.extend_from_slice(b"Canon\0");

        let mut payload = b"Exif\0\0".to_vec();
        payload.extend_from_slice(&tiff);
        jpeg_segment(0xe1, &payload)
    }

    fn sample_jpeg_with_exif(width: u32, height: u32, orientation: Option<u16>) -> Vec<u8> {
        let rgb = vec![120u8; (width * height * 3) as usize];
        let clean_jpeg = encode_rgb(
            &rgb,
            width,
            height,
            EncodedImageFormat::Jpeg { quality: 90 },
        )
        .unwrap();
        let mut with_exif = Vec::new();
        with_exif.extend_from_slice(&clean_jpeg[..2]);
        with_exif.extend_from_slice(&exif_segment(orientation));
        with_exif.extend_from_slice(&clean_jpeg[2..]);
        with_exif
    }

    fn minimal_gif(frames: usize) -> Vec<u8> {
        let mut bytes = b"GIF89a".to_vec();
        bytes.extend_from_slice(&1u16.to_le_bytes());
        bytes.extend_from_slice(&1u16.to_le_bytes());
        bytes.push(0x80); // 2-entry GCT
        bytes.push(0);
        bytes.push(0);
        bytes.extend_from_slice(&[0, 0, 0, 255, 255, 255]);
        for _ in 0..frames {
            bytes.push(0x2c);
            bytes.extend_from_slice(&0u16.to_le_bytes());
            bytes.extend_from_slice(&0u16.to_le_bytes());
            bytes.extend_from_slice(&1u16.to_le_bytes());
            bytes.extend_from_slice(&1u16.to_le_bytes());
            bytes.push(0);
            bytes.push(2); // LZW min code size
            bytes.extend_from_slice(&[2, 0x4c, 0x01, 0]);
        }
        bytes.push(0x3b);
        bytes
    }

    fn animated_webp_bytes() -> Vec<u8> {
        let vp8x_payload = [VP8X_FLAG_ANIMATION, 0, 0, 0, 0, 0, 0, 0, 0, 0];
        let mut body = b"WEBP".to_vec();
        body.extend_from_slice(b"VP8X");
        body.extend_from_slice(&10u32.to_le_bytes());
        body.extend_from_slice(&vp8x_payload);
        let mut bytes = b"RIFF".to_vec();
        bytes.extend_from_slice(&(body.len() as u32).to_le_bytes());
        bytes.extend_from_slice(&body);
        bytes
    }

    #[test]
    fn strip_image_metadata_removes_exif_and_verifies() {
        let dir = tempdir().unwrap();
        let input = dir.path().join("in.jpg");
        let output = dir.path().join("out.jpg");
        fs::write(&input, sample_jpeg_with_exif(4, 4, None)).unwrap();

        strip_image_metadata(
            input.to_string_lossy().into_owned(),
            output.to_string_lossy().into_owned(),
        )
        .unwrap();

        let cleaned = fs::read(&output).unwrap();
        assert!(!cleaned.windows(5).any(|w| w == b"Canon"));
        ente_exif::verify_clean(&mut Cursor::new(&cleaned)).unwrap();
    }

    #[test]
    fn strip_image_metadata_ultra_hdr_drops_gain_map_and_still_decodes() {
        let dir = tempdir().unwrap();
        let input = dir.path().join("ultrahdr.jpg");
        let output = dir.path().join("out.jpg");

        let primary = encode_rgb(
            &[120u8; 8 * 6 * 3],
            8,
            6,
            EncodedImageFormat::Jpeg { quality: 90 },
        )
        .unwrap();
        let gain_map = encode_rgb(
            &[200u8; 4 * 4 * 3],
            4,
            4,
            EncodedImageFormat::Jpeg { quality: 85 },
        )
        .unwrap();
        let icc_payload = [b"ICC_PROFILE\0\x01\x01".as_slice(), b"dummy-icc-data"].concat();
        let xmp_xml = format!(
            r#"<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description xmlns:hdrgm="http://ns.adobe.com/hdr-gain-map/1.0/" xmlns:Container="http://ns.google.com/photos/1.0/container/" xmlns:Item="http://ns.google.com/photos/1.0/container/item/" hdrgm:Version="1.0"><Container:Directory><rdf:Seq><rdf:li rdf:parseType="Resource"><Container:Item Item:Semantic="Primary" Item:Mime="image/jpeg"/></rdf:li><rdf:li rdf:parseType="Resource"><Container:Item Item:Semantic="GainMap" Item:Mime="image/jpeg" Item:Length="{}"/></rdf:li></rdf:Seq></Container:Directory></rdf:Description></rdf:RDF></x:xmpmeta>"#,
            gain_map.len()
        );
        let xmp_payload = [
            b"http://ns.adobe.com/xap/1.0/\0".as_slice(),
            xmp_xml.as_bytes(),
        ]
        .concat();
        let mpf_payload = b"MPF\0MM\0*\0\0\0\x08\0\0\0\0\0\0";

        let mut ultra_hdr = Vec::new();
        ultra_hdr.extend_from_slice(&primary[..2]);
        ultra_hdr.extend_from_slice(&exif_segment(Some(6)));
        ultra_hdr.extend_from_slice(&jpeg_segment(0xe1, &xmp_payload));
        ultra_hdr.extend_from_slice(&jpeg_segment(0xe2, &icc_payload));
        ultra_hdr.extend_from_slice(&jpeg_segment(0xe2, mpf_payload));
        ultra_hdr.extend_from_slice(&jpeg_segment(0xe2, b"urn:iso:std:iso:ts:21496:-1\0\0\0"));
        ultra_hdr.extend_from_slice(&primary[2..]);
        ultra_hdr.extend_from_slice(&gain_map);
        fs::write(&input, ultra_hdr).unwrap();

        strip_image_metadata(
            input.to_string_lossy().into_owned(),
            output.to_string_lossy().into_owned(),
        )
        .unwrap();

        let cleaned = fs::read(&output).unwrap();
        ente_exif::verify_clean(&mut Cursor::new(&cleaned)).unwrap();
        assert!(cleaned.ends_with(b"\xff\xd9"));
        assert!(!cleaned.windows(4).any(|w| w == b"MPF\0"));
        assert!(!cleaned.windows(5).any(|w| w == b"hdrgm"));
        assert!(!cleaned.windows(10).any(|w| w == b"urn:iso:st"));
        assert!(!cleaned.windows(5).any(|w| w == b"Canon"));
        assert!(cleaned.windows(icc_payload.len()).any(|w| w == icc_payload));

        let meta = ente_exif::read(
            &mut Cursor::new(&cleaned),
            ente_exif::Mode::Details,
            ente_exif::Limits::default(),
        )
        .unwrap();
        assert_eq!(meta.orientation(), Some(6));
        assert!(meta.xmp.is_empty());

        let decoded = decode_image_from_bytes(&cleaned).unwrap();
        assert_eq!(
            (decoded.dimensions.width, decoded.dimensions.height),
            (6, 8)
        );
    }

    #[test]
    fn strip_image_metadata_fails_closed_on_unsupported_format() {
        let dir = tempdir().unwrap();
        let input = dir.path().join("in.gif");
        let output = dir.path().join("out.gif");
        fs::write(&input, minimal_gif(1)).unwrap();

        let err = strip_image_metadata(
            input.to_string_lossy().into_owned(),
            output.to_string_lossy().into_owned(),
        )
        .unwrap_err();
        assert!(err.contains("unsupported"));
        assert!(!output.exists());
    }

    #[test]
    fn convert_to_jpeg_resizes_and_strips_metadata() {
        let dir = tempdir().unwrap();
        let input = dir.path().join("in.png");
        let output = dir.path().join("out.jpg");
        let rgb = vec![64u8; 32 * 16 * 3];
        let png = encode_rgb(&rgb, 32, 16, EncodedImageFormat::Png).unwrap();
        fs::write(&input, png).unwrap();

        convert_to_jpeg(
            input.to_string_lossy().into_owned(),
            output.to_string_lossy().into_owned(),
            16,
            85,
        )
        .unwrap();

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
    fn convert_to_jpeg_full_size_keeps_dimensions_applies_orientation_and_verifies_clean() {
        let dir = tempdir().unwrap();
        let input = dir.path().join("rotated.jpg");
        let output = dir.path().join("out.jpg");
        let src = sample_jpeg_with_exif(32, 16, Some(6));
        let src_meta = ente_exif::read(
            &mut Cursor::new(&src),
            ente_exif::Mode::Details,
            ente_exif::Limits::default(),
        )
        .unwrap();
        assert_eq!(src_meta.orientation(), Some(6));
        fs::write(&input, src).unwrap();

        convert_to_jpeg(
            input.to_string_lossy().into_owned(),
            output.to_string_lossy().into_owned(),
            u32::from(u16::MAX),
            92,
        )
        .unwrap();

        let out_bytes = fs::read(&output).unwrap();
        ente_exif::verify_clean(&mut Cursor::new(&out_bytes)).unwrap();
        assert!(!out_bytes.windows(5).any(|w| w == b"Canon"));

        let meta = ente_exif::read(
            &mut Cursor::new(&out_bytes),
            ente_exif::Mode::Details,
            ente_exif::Limits::default(),
        )
        .unwrap();
        assert_eq!(meta.format, ente_exif::Format::Jpeg);
        assert_eq!(meta.orientation(), None);
        assert!(meta.tags.is_empty());
        let dims = meta.dimensions.unwrap();
        assert_eq!((dims.width, dims.height), (16, 32));

        let decoded = decode_image_from_bytes(&out_bytes).unwrap();
        assert_eq!(
            (decoded.dimensions.width, decoded.dimensions.height),
            (16, 32)
        );
    }

    #[test]
    fn convert_to_jpeg_composites_transparent_pixels_onto_white() {
        use image::{ColorType, ImageEncoder, codecs::png::PngEncoder};

        let dir = tempdir().unwrap();
        let input = dir.path().join("transparent.png");
        let output = dir.path().join("out.jpg");
        let rgba = [10u8, 20, 30, 0].repeat(16);
        let mut png = Vec::new();
        PngEncoder::new(&mut png)
            .write_image(&rgba, 4, 4, ColorType::Rgba8.into())
            .unwrap();
        fs::write(&input, png).unwrap();

        convert_to_jpeg(
            input.to_string_lossy().into_owned(),
            output.to_string_lossy().into_owned(),
            u32::from(u16::MAX),
            92,
        )
        .unwrap();

        let out_bytes = fs::read(&output).unwrap();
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
    fn convert_to_jpeg_rejects_animated_gif() {
        let dir = tempdir().unwrap();
        let input = dir.path().join("anim.gif");
        let output = dir.path().join("out.jpg");
        fs::write(&input, minimal_gif(2)).unwrap();

        let err = convert_to_jpeg(
            input.to_string_lossy().into_owned(),
            output.to_string_lossy().into_owned(),
            2048,
            85,
        )
        .unwrap_err();
        assert!(err.contains("animated GIF"));
        assert!(!output.exists());
    }

    #[test]
    fn convert_to_jpeg_rejects_animated_webp() {
        let dir = tempdir().unwrap();
        let input = dir.path().join("anim.webp");
        let output = dir.path().join("out.jpg");
        fs::write(&input, animated_webp_bytes()).unwrap();

        let err = convert_to_jpeg(
            input.to_string_lossy().into_owned(),
            output.to_string_lossy().into_owned(),
            2048,
            85,
        )
        .unwrap_err();
        assert!(err.contains("animated WebP"));
        assert!(!output.exists());
    }
}
