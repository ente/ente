use std::{
    borrow::Cow,
    fs::File,
    io::{BufRead, Read, Seek},
    mem,
    sync::{
        LazyLock,
        atomic::{AtomicUsize, Ordering},
    },
};

use image::{DynamicImage, ImageBuffer, metadata::Orientation};
use rayon::{ThreadPool, ThreadPoolBuilder};
use zune_jpeg::{
    JpegDecoder, ScanlineDecodeSession, ScanlineReadStatus,
    errors::DecodeErrors,
    zune_core::{bytestream::ZCursor, colorspace::ColorSpace, options::DecoderOptions},
};

use crate::{
    BoundedDecodeOptions, BoundedDecodedImage, Dimensions, ImageError, ImageInput, ImageResult,
    bounded::{
        MAX_SOURCE_PIXELS, OrientedOutput, OrientedRows, Placement, oriented_output, output_buffer,
        target_dimensions, too_large,
    },
    color_management::IccConverter,
    memory_budget::MemoryBudget,
    resample::Downsampler,
};

mod bands;
mod prescan;

pub(crate) const SIGNATURE: &[u8] = b"\xff\xd8\xff";
pub(crate) const MULTIBAND_UNSUPPORTED: &str =
    "JPEG MultiBand channels have no defined RGB mapping";
const START_OF_IMAGE: &[u8] = b"\xff\xd8";
const END_OF_IMAGE: &[u8] = b"\xff\xd9";
const MAX_STRIPE_ROWS: usize = 36;
const HEADER_PARSING_BYTES: u64 = 16 * 1024 * 1024;
const DECODER_BYTES: u64 = 1024 * 1024;
const DECODER_BYTES_PER_COLUMN: u64 = 1024;
const METADATA_COPIES: u64 = 16;
const MARKER_SEARCH_CHUNK: usize = 64;
const MAX_RESTART_MARKERS: usize = u16::MAX as usize / 8 + 1;
const CHUNK_ROWS: usize = 64;
const MAX_FINISHING_TASKS: usize = 4;

static FINISHING_POOL: LazyLock<Option<ThreadPool>> = LazyLock::new(|| {
    MemoryBudget::suspend(|| {
        ThreadPoolBuilder::new()
            .num_threads(1)
            .thread_name(|_| "jpeg-finishing".to_owned())
            .build()
            .ok()
    })
});

#[cfg(test)]
thread_local! {
    static MOST_FINISHING_TASKS: std::cell::Cell<usize> = const { std::cell::Cell::new(0) };
}

#[derive(Clone, Copy)]
struct ScanHeader {
    components: u8,
    end: usize,
}

struct Scan {
    header: ScanHeader,
    data_end: usize,
    restarts: Vec<usize>,
}

pub(crate) fn decode(
    input: ImageInput<'_>,
    options: BoundedDecodeOptions,
    reusable: Vec<u8>,
) -> ImageResult<BoundedDecodedImage> {
    match input {
        ImageInput::Bytes(bytes) => {
            let scan = read_scan(bytes)?;
            let end = scan.data_end;
            if bytes[end..].starts_with(END_OF_IMAGE) {
                return decode_bytes(
                    &bytes[..end + END_OF_IMAGE.len()],
                    &scan,
                    0,
                    options,
                    reusable,
                );
            }
            let reusable =
                within_budget(reusable, input_bytes(end as u64), options.max_memory_bytes);
            let mut terminated = input_buffer(end as u64, options.max_memory_bytes)?;
            terminated.extend_from_slice(&bytes[..end]);
            terminated.extend_from_slice(END_OF_IMAGE);
            decode_bytes(
                &terminated,
                &scan,
                terminated.capacity() as u64,
                options,
                reusable,
            )
        }
        ImageInput::Path(path) => {
            let read_error =
                |error| ImageError::Decode(format!("failed to read image file '{path}': {error}"));
            let file = File::open(path).map_err(read_error)?;
            let length = file.metadata().map_err(read_error)?.len();
            let reusable = within_budget(reusable, input_bytes(length), options.max_memory_bytes);
            let mut bytes = input_buffer(length, options.max_memory_bytes)?;
            file.take(length)
                .read_to_end(&mut bytes)
                .map_err(read_error)?;
            let scan = read_scan(&bytes)?;
            bytes.truncate(scan.data_end);
            bytes.extend_from_slice(END_OF_IMAGE);
            decode_bytes(&bytes, &scan, bytes.capacity() as u64, options, reusable)
        }
    }
}

// Only synthesize an end marker for an unterminated scan, never for a
// complete JPEG with trailing data or a JPEG with multiple scans.
pub(crate) fn repair_missing_end_marker(bytes: &mut Vec<u8>) -> bool {
    if !bytes.starts_with(SIGNATURE)
        || !read_scan(bytes).is_ok_and(|scan| scan.data_end == bytes.len())
    {
        return false;
    }
    bytes.extend_from_slice(END_OF_IMAGE);
    true
}

fn input_bytes(file_bytes: u64) -> u64 {
    file_bytes
        .saturating_add(END_OF_IMAGE.len() as u64)
        .saturating_add(HEADER_PARSING_BYTES)
}

fn within_budget(reusable: Vec<u8>, other_bytes: u64, max_memory_bytes: u64) -> Vec<u8> {
    if other_bytes.saturating_add(reusable.capacity() as u64) > max_memory_bytes {
        return Vec::new();
    }
    reusable
}

fn input_buffer(file_bytes: u64, max_memory_bytes: u64) -> ImageResult<Vec<u8>> {
    if input_bytes(file_bytes) > max_memory_bytes {
        return Err(too_large());
    }
    let length = file_bytes.saturating_add(END_OF_IMAGE.len() as u64);
    let mut buffer = Vec::new();
    buffer
        .try_reserve_exact(usize::try_from(length).map_err(|_| too_large())?)
        .map_err(|_| too_large())?;
    Ok(buffer)
}

fn first_scan(bytes: &[u8]) -> ImageResult<ScanHeader> {
    next_scan(bytes, START_OF_IMAGE.len()).ok_or_else(|| unsupported("malformed header segments"))
}

fn read_scan(bytes: &[u8]) -> ImageResult<Scan> {
    scan_data(bytes, first_scan(bytes)?)
}

// Inspect headers without requesting an RGB decode or reading the whole file.
pub(crate) fn has_multiband_colorspace(input: impl BufRead + Seek) -> bool {
    let mut decoder = JpegDecoder::new_with_options(input, decoder_options());
    decoder.decode_headers().is_ok()
        && matches!(decoder.input_colorspace(), Some(ColorSpace::MultiBand(_)))
}

fn scan_data(bytes: &[u8], header: ScanHeader) -> ImageResult<Scan> {
    let (data_end, restarts) = entropy_data(bytes, header.end);
    if next_scan(bytes, data_end).is_some() {
        return Err(unsupported("more than one scan"));
    }
    Ok(Scan {
        header,
        data_end,
        restarts,
    })
}

fn entropy_data(bytes: &[u8], mut position: usize) -> (usize, Vec<usize>) {
    let mut restarts = Vec::new();
    while let Some(marker) = next_marker_prefix(bytes, position) {
        match bytes.get(marker + 1) {
            None => break,
            Some(0xd0..=0xd7) if restarts.len() < MAX_RESTART_MARKERS => restarts.push(marker),
            Some(0x00 | 0xd0..=0xd7 | 0xff) => {}
            Some(_) => return (marker, restarts),
        }
        position = marker + 1;
    }
    (bytes.len(), restarts)
}

fn next_marker_prefix(bytes: &[u8], from: usize) -> Option<usize> {
    let rest = bytes.get(from..)?;
    let skipped = rest
        .as_chunks::<MARKER_SEARCH_CHUNK>()
        .0
        .iter()
        .take_while(|chunk| {
            !chunk
                .iter()
                .fold(false, |found, &byte| found | (byte == 0xff))
        })
        .count()
        * MARKER_SEARCH_CHUNK;
    rest[skipped..]
        .iter()
        .position(|&byte| byte == 0xff)
        .map(|position| from + skipped + position)
}

fn decode_bytes(
    bytes: &[u8],
    scan: &Scan,
    owned_input_bytes: u64,
    options: BoundedDecodeOptions,
    reusable: Vec<u8>,
) -> ImageResult<BoundedDecodedImage> {
    let retained_bytes = owned_input_bytes
        .saturating_add(METADATA_COPIES.saturating_mul(scan.header.end as u64))
        .saturating_add(HEADER_PARSING_BYTES);
    if retained_bytes > options.max_memory_bytes {
        return Err(too_large());
    }
    let mut reusable = within_budget(reusable, retained_bytes, options.max_memory_bytes);
    let mut decoder = JpegDecoder::new_with_options(ZCursor::new(bytes), decoder_options());
    decoder.decode_headers().map_err(jpeg_error)?;
    if decoder.inner_reader().position().ok() != Some(scan.header.end as u64) {
        return Err(unsupported("malformed header segments"));
    }
    let info = decoder
        .info()
        .ok_or_else(|| ImageError::Decode("JPEG headers were not decoded".into()))?;
    let input_color = decoder
        .input_colorspace()
        .ok_or_else(|| ImageError::Decode("JPEG headers were not decoded".into()))?;
    if matches!(input_color, ColorSpace::MultiBand(_)) {
        return Err(ImageError::Unsupported(MULTIBAND_UNSUPPORTED.into()));
    }
    if !info.sof.is_sequential_dct() {
        return Err(unsupported(&format!("{:?}", info.sof)));
    }
    if scan.header.components != info.components {
        return Err(unsupported("components are in separate scans"));
    }
    let source = Dimensions {
        width: u32::from(info.width),
        height: u32::from(info.height),
    };
    if u64::from(source.width) * u64::from(source.height) > MAX_SOURCE_PIXELS {
        return Err(too_large());
    }
    let color = match input_color {
        color @ (ColorSpace::RGB | ColorSpace::RGBA | ColorSpace::Luma | ColorSpace::LumaA) => {
            color
        }
        _ => ColorSpace::RGB,
    };
    decoder.set_options(decoder.options().jpeg_set_out_colorspace(color));
    let target = target_dimensions(&source, options.max_side);
    let required = required_bytes(retained_bytes, &source, &target);
    if required > options.max_memory_bytes {
        return Err(too_large());
    }
    if source.height == 0 {
        return Err(unsupported("height defined by a DNL marker"));
    }
    let orientation = decoder
        .exif()
        .and_then(|exif| Orientation::from_exif_chunk(exif))
        .unwrap_or(Orientation::NoTransforms);
    let profile = decoder.icc_profile();
    let placement = Placement::new(orientation);
    let spare_bytes = options.max_memory_bytes - required;
    let band_output = bands::Output {
        dimensions: &target,
        placement,
    };
    if let Some(rgb) = bands::decode(
        bytes,
        scan,
        &source,
        band_output,
        bands::Colors {
            space: color,
            profile: profile.as_deref(),
        },
        spare_bytes,
        &mut reusable,
    ) {
        return Ok(placement.image(rgb, &source, &target));
    }
    if color == ColorSpace::RGB && target == source && finishing_bytes(&source) <= spare_bytes {
        let rgb = decode_full_size(
            &mut decoder.scanline_output(),
            &source,
            profile.as_deref(),
            placement,
            reusable,
        )?;
        return Ok(placement.image(rgb, &source, &target));
    }
    drop(reusable);
    let downscaled_rgb = color == ColorSpace::RGB && target != source;
    let mut row_converter = IccConverter::new(profile.as_deref().filter(|_| !downscaled_rgb));
    let mut output_converter = IccConverter::new(profile.as_deref().filter(|_| downscaled_rgb));
    let mut output = Downsampler::new(source.clone(), target.clone())?;
    let mut session = decoder.scanline_output();
    decode_rows(
        &mut session,
        source.width as usize * color.num_components(),
        source.height,
        MAX_STRIPE_ROWS,
        |y, rows| {
            let rgb = rows_rgb(rows, source.width, color, &mut row_converter)?;
            for (row, y) in rgb.chunks_exact(source.width as usize * 3).zip(y..) {
                output.push_row(row, y);
            }
            Ok(())
        },
    )?;
    let mut pixels = output.finish();
    output_converter.apply_to_rgb8(&mut pixels);
    oriented_output(pixels, source, target, orientation)
}

fn decode_full_size(
    session: &mut ScanlineDecodeSession<'_, ZCursor<&[u8]>>,
    source: &Dimensions,
    profile: Option<&[u8]>,
    placement: Placement,
    reusable: Vec<u8>,
) -> ImageResult<Vec<u8>> {
    let row_bytes = source.width as usize * 3;
    let length = row_bytes * source.height as usize;
    let (mut rgb, mut transposed) = if placement.transposes() {
        let transposed = output_buffer(reusable, length);
        (vec![0; length], Some(transposed))
    } else {
        (output_buffer(reusable, length), None)
    };
    let mut converter = IccConverter::new(profile);
    let mut rest = rgb.as_mut_slice();
    if converter.is_active() || transposed.is_some() {
        let output = transposed
            .as_deref_mut()
            .map(|transposed| OrientedOutput::new(transposed, source, placement));
        finish_chunks(session, &mut rest, row_bytes, &mut converter, output)?;
    } else {
        while next_chunk(session, &mut rest, row_bytes)?.is_some() {}
    }
    session.finish().map_err(jpeg_error)?;
    if let Some(transposed) = transposed {
        return Ok(transposed);
    }
    placement.flip(&mut rgb, source.width as usize, source.height as usize);
    Ok(rgb)
}

fn next_chunk<'a>(
    session: &mut ScanlineDecodeSession<'_, ZCursor<&[u8]>>,
    rest: &mut &'a mut [u8],
    row_bytes: usize,
) -> ImageResult<Option<&'a mut [u8]>> {
    let mut decoded = 0;
    while decoded < rest.len() && decoded < CHUNK_ROWS * row_bytes {
        match session
            .read_scanlines(&mut rest[decoded..], row_bytes)
            .map_err(jpeg_error)?
        {
            ScanlineReadStatus::RowsProcessed { rows } if rows > 0 => {
                decoded += rows * row_bytes;
            }
            _ => return Err(ended_early()),
        }
    }
    if decoded == 0 {
        return Ok(None);
    }
    let (rows, tail) = mem::take(rest).split_at_mut(decoded);
    *rest = tail;
    Ok(Some(rows))
}

fn finish_chunks(
    session: &mut ScanlineDecodeSession<'_, ZCursor<&[u8]>>,
    rest: &mut &mut [u8],
    row_bytes: usize,
    converter: &mut IccConverter<'_>,
    mut output: Option<OrientedOutput<'_>>,
) -> ImageResult<()> {
    let Some(pool) = FINISHING_POOL.as_ref() else {
        while let Some(rows) = next_chunk(session, rest, row_bytes)? {
            let lines = rows.len() / row_bytes;
            finish_rows(
                converter,
                rows,
                output.as_mut().map(|output| output.take(lines)),
            );
        }
        return Ok(());
    };
    let running = AtomicUsize::new(0);
    let mut spawn_tasks = false;
    pool.in_place_scope(|scope| {
        while let Some(rows) = next_chunk(session, rest, row_bytes)? {
            let lines = rows.len() / row_bytes;
            if spawn_tasks && running.load(Ordering::Relaxed) < MAX_FINISHING_TASKS {
                running.fetch_add(1, Ordering::Relaxed);
                #[cfg(test)]
                MOST_FINISHING_TASKS.set(
                    MOST_FINISHING_TASKS
                        .get()
                        .max(running.load(Ordering::Relaxed)),
                );
                let running = &running;
                MemoryBudget::suspend(|| {
                    let mut converter = converter.clone();
                    let region = output.as_mut().map(|output| output.take(lines));
                    scope.spawn(move |_| {
                        finish_rows(&mut converter, rows, region);
                        running.fetch_sub(1, Ordering::Relaxed);
                    });
                });
            } else {
                finish_rows(
                    converter,
                    rows,
                    output.as_mut().map(|output| output.take(lines)),
                );
                spawn_tasks = converter.is_active() || output.is_some();
            }
        }
        Ok(())
    })
}

fn finish_rows(
    converter: &mut IccConverter<'_>,
    rows: &mut [u8],
    output: Option<OrientedRows<'_>>,
) {
    converter.apply_to_rgb8(rows);
    if let Some(mut output) = output {
        output.write(0, rows);
    }
}

fn decoder_options() -> DecoderOptions {
    DecoderOptions::default()
        .set_strict_mode(false)
        .set_max_width(usize::from(u16::MAX))
        .set_max_height(usize::from(u16::MAX))
}

fn decode_rows(
    session: &mut ScanlineDecodeSession<'_, ZCursor<&[u8]>>,
    row_bytes: usize,
    expected_rows: u32,
    stripe_rows: usize,
    mut sink: impl FnMut(u32, &mut [u8]) -> ImageResult<()>,
) -> ImageResult<()> {
    let capacity = stripe_rows.max(MAX_STRIPE_ROWS);
    let mut rows_buffer = vec![0; row_bytes * capacity];
    let mut y = 0;
    let mut filled = 0;
    loop {
        match session
            .read_scanlines(&mut rows_buffer[filled * row_bytes..], row_bytes)
            .map_err(jpeg_error)?
        {
            ScanlineReadStatus::RowsProcessed { rows } => {
                filled += rows;
                if capacity - filled < MAX_STRIPE_ROWS {
                    sink(y, &mut rows_buffer[..filled * row_bytes])?;
                    y += filled as u32;
                    filled = 0;
                }
            }
            ScanlineReadStatus::Complete => break,
            _ => return Err(ended_early()),
        }
    }
    if filled > 0 {
        sink(y, &mut rows_buffer[..filled * row_bytes])?;
        y += filled as u32;
    }
    drop(rows_buffer);
    if y != expected_rows {
        return Err(ended_early());
    }
    session.finish().map_err(jpeg_error)?;
    Ok(())
}

fn ended_early() -> ImageError {
    ImageError::Decode("JPEG ended before all rows were decoded".into())
}

fn required_bytes(retained_bytes: u64, source: &Dimensions, target: &Dimensions) -> u64 {
    let oriented_copy = u64::from(target.width) * u64::from(target.height) * 3;
    retained_bytes
        .saturating_add(Downsampler::bytes(source, target))
        .saturating_add(oriented_copy)
        .saturating_add(DECODER_BYTES + u64::from(source.width) * DECODER_BYTES_PER_COLUMN)
}

fn finishing_bytes(source: &Dimensions) -> u64 {
    let width = u64::from(source.width);
    let chunk_rows = (CHUNK_ROWS + MAX_STRIPE_ROWS) as u64;
    (MAX_FINISHING_TASKS as u64 + 1)
        * (chunk_rows * width * 3 + width * size_of::<&mut [[u8; 3]]>() as u64)
}

fn next_scan(bytes: &[u8], mut offset: usize) -> Option<ScanHeader> {
    loop {
        if *bytes.get(offset)? != 0xff {
            return None;
        }
        while *bytes.get(offset)? == 0xff {
            offset += 1;
        }
        let marker = bytes[offset];
        let length = usize::from(u16::from_be_bytes([
            *bytes.get(offset + 1)?,
            *bytes.get(offset + 2)?,
        ]));
        if length < 2 || matches!(marker, 0x00 | 0x01 | 0xd0..=0xd9) {
            return None;
        }
        let end = offset + 1 + length;
        if marker == 0xda {
            return Some(ScanHeader {
                components: *bytes.get(offset + 3)?,
                end,
            });
        }
        offset = end;
    }
}

fn rows_rgb<'a>(
    bytes: &'a mut [u8],
    width: u32,
    color: ColorSpace,
    converter: &mut IccConverter<'_>,
) -> ImageResult<Cow<'a, [u8]>> {
    let invalid = || ImageError::Decode("invalid JPEG row layout".into());
    let rows = (bytes.len() / (width as usize * color.num_components())) as u32;
    let image = match color {
        ColorSpace::RGB => {
            converter.apply_to_rgb8(bytes);
            return Ok(Cow::Borrowed(bytes));
        }
        ColorSpace::Luma => DynamicImage::ImageLuma8(
            ImageBuffer::from_raw(width, rows, bytes.to_vec()).ok_or_else(invalid)?,
        ),
        ColorSpace::LumaA => DynamicImage::ImageLumaA8(
            ImageBuffer::from_raw(width, rows, bytes.to_vec()).ok_or_else(invalid)?,
        ),
        ColorSpace::RGBA => DynamicImage::ImageRgba8(
            ImageBuffer::from_raw(width, rows, bytes.to_vec()).ok_or_else(invalid)?,
        ),
        _ => return Err(invalid()),
    };
    Ok(Cow::Owned(converter.apply(image).into_rgb8().into_raw()))
}

fn unsupported(reason: &str) -> ImageError {
    ImageError::Decode(format!("unsupported JPEG for bounded decoding: {reason}"))
}

fn jpeg_error(error: DecodeErrors) -> ImageError {
    ImageError::Decode(error.to_string())
}

#[cfg(test)]
mod tests {
    use image::ExtendedColorType;
    use jpeg_encoder::{ColorType, Encoder, JpegColorType, SamplingFactor};

    use super::*;
    use crate::{
        bounded::tests::{fixtures_dir, options},
        color_management::tests::{
            localized_text, lookup_table, lookup_table_with_inputs, profile_with_tag,
        },
        decode::decode_image_from_bytes,
        decode_bounded, decode_bounded_reusing,
        memory_budget::MemoryBudget,
        resample::tests::area_reference,
        test_support::encode_jpeg,
    };

    fn encode_layout(
        pixels: &[u8],
        width: u16,
        height: u16,
        color: ColorType,
        configure: impl FnOnce(&mut Encoder<&mut Vec<u8>>),
    ) -> Vec<u8> {
        let mut bytes = Vec::new();
        let mut encoder = Encoder::new(&mut bytes, 90);
        configure(&mut encoder);
        encoder.encode(pixels, width, height, color).unwrap();
        bytes
    }

    fn rgb(width: u32, height: u32) -> Vec<u8> {
        (0..width * height * 3)
            .map(|i| ((i * 37 + 11) % 256) as u8)
            .collect()
    }

    fn assert_matches_full_decoder(bytes: &[u8], max_side: u32, label: &str) {
        let full = decode_image_from_bytes(bytes).unwrap();
        let bounded = decode_bounded(ImageInput::Bytes(bytes), options(max_side)).unwrap();
        assert_eq!(bounded.original_dimensions, full.dimensions, "{label}");
        assert_eq!(
            bounded.image.dimensions,
            target_dimensions(&full.dimensions, max_side),
            "{label}"
        );
        if bounded.image.dimensions == full.dimensions {
            assert_eq!(bounded.image.rgb, full.rgb, "{label}");
            return;
        }
        let expected = area_reference(
            &full.rgb,
            full.dimensions.width,
            full.dimensions.height,
            &bounded.image.dimensions,
        );
        assert_eq!(bounded.image.rgb.len(), expected.len(), "{label}");
        for (actual, expected) in bounded.image.rgb.iter().zip(expected) {
            assert!(
                actual.abs_diff(expected) <= 1,
                "{label}, max {max_side}: {actual} != {expected}"
            );
        }
    }

    fn converted(mut rgb: Vec<u8>, profile: &[u8]) -> Vec<u8> {
        let unconverted = rgb.clone();
        IccConverter::new(Some(profile)).apply_to_rgb8(&mut rgb);
        assert_ne!(rgb, unconverted);
        rgb
    }

    fn marker(bytes: &[u8], marker: u8) -> usize {
        bytes
            .windows(2)
            .position(|window| window == [0xff, marker])
            .unwrap()
    }

    fn with_separate_scans(bytes: &[u8]) -> Vec<u8> {
        let sos = marker(bytes, 0xda);
        let components = usize::from(bytes[sos + 4]);
        let mut separate = bytes[..sos + 2].to_vec();
        separate.extend_from_slice(&[0, 8, 1]);
        separate.extend_from_slice(&bytes[sos + 5..sos + 7]);
        separate.extend_from_slice(&bytes[sos + 5 + 2 * components..]);
        separate
    }

    fn with_dimensions(bytes: &[u8], width: u16, height: u16) -> Vec<u8> {
        let mut patched = bytes.to_vec();
        let sof = patched
            .windows(2)
            .rposition(|window| window == [0xff, 0xc0])
            .unwrap();
        patched[sof + 5..sof + 7].copy_from_slice(&height.to_be_bytes());
        patched[sof + 7..sof + 9].copy_from_slice(&width.to_be_bytes());
        patched
    }

    #[test]
    fn streamed_rows_match_the_full_decoder_for_rgb_and_grayscale() {
        for (width, height) in [(1, 19), (19, 1), (2, 3), (13, 17), (31, 23), (40, 70)] {
            let pixels = rgb(width, height);
            let gray = pixels.iter().step_by(3).copied().collect::<Vec<_>>();
            for (color, data) in [
                (ExtendedColorType::Rgb8, &pixels),
                (ExtendedColorType::L8, &gray),
            ] {
                let bytes = encode_jpeg(data, width, height, color, None, None);
                for max_side in [1, 2, 7, 13, 40, 6000] {
                    assert_matches_full_decoder(
                        &bytes,
                        max_side,
                        &format!("{width}x{height} {color:?}"),
                    );
                }
            }
        }
    }

    #[test]
    fn sides_longer_than_16384_match_the_full_decoder() {
        for (width, height) in [(16_400, 8), (8, 16_400)] {
            let bytes = encode_jpeg(
                &rgb(width, height),
                width,
                height,
                ExtendedColorType::Rgb8,
                None,
                None,
            );
            assert_matches_full_decoder(&bytes, 6000, &format!("{width}x{height}"));
        }
    }

    #[test]
    fn subsampled_cmyk_and_restart_layouts_match_the_full_decoder() {
        let samplings = [
            SamplingFactor::F_1_1,
            SamplingFactor::F_2_1,
            SamplingFactor::F_1_2,
            SamplingFactor::F_2_2,
        ];
        for (width, height) in [(1, 19), (19, 1), (13, 17), (37, 53), (70, 41)] {
            let pixels = rgb(u32::from(width), u32::from(height));
            let cmyk = (0..usize::from(width) * usize::from(height) * 4)
                .map(|i| ((i * 53 + 7) % 256) as u8)
                .collect::<Vec<_>>();
            for sampling in samplings {
                let bytes = encode_layout(&pixels, width, height, ColorType::Rgb, |encoder| {
                    encoder.set_sampling_factor(sampling)
                });
                for max_side in [7, 6000] {
                    assert_matches_full_decoder(
                        &bytes,
                        max_side,
                        &format!("{width}x{height} {sampling:?}"),
                    );
                }
            }
            for (label, bytes) in [
                (
                    "CMYK",
                    encode_layout(&cmyk, width, height, ColorType::Cmyk, |_| {}),
                ),
                (
                    "YCCK",
                    encode_layout(&cmyk, width, height, ColorType::CmykAsYcck, |encoder| {
                        encoder.set_sampling_factor(SamplingFactor::F_2_2)
                    }),
                ),
                (
                    "restart interval",
                    encode_layout(&pixels, width, height, ColorType::Rgb, |encoder| {
                        encoder.set_sampling_factor(SamplingFactor::F_2_2);
                        encoder.set_restart_interval(1);
                    }),
                ),
            ] {
                for max_side in [7, 6000] {
                    assert_matches_full_decoder(
                        &bytes,
                        max_side,
                        &format!("{width}x{height} {label}"),
                    );
                }
            }
        }
    }

    #[test]
    fn data_after_the_end_marker_is_ignored() {
        let bytes = encode_layout(&rgb(37, 53), 37, 53, ColorType::Rgb, |encoder| {
            encoder.set_sampling_factor(SamplingFactor::F_2_2)
        });
        let mut trailed = bytes.clone();
        trailed.extend_from_slice(&encode_jpeg(
            &rgb(5, 5),
            5,
            5,
            ExtendedColorType::Rgb8,
            None,
            None,
        ));
        trailed.extend_from_slice(b"\0\0\0\x18ftypmp42 trailing video");
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("image.jpg");
        std::fs::write(&path, &trailed).unwrap();
        let expected = decode_bounded(ImageInput::Bytes(&bytes), options(6000)).unwrap();
        for input in [
            ImageInput::Bytes(&trailed),
            ImageInput::Path(path.to_str().unwrap()),
        ] {
            assert_eq!(
                decode_bounded(input, options(6000)).unwrap().image.rgb,
                expected.image.rgb
            );
        }
        assert_matches_full_decoder(&trailed, 6000, "trailing data");
    }

    #[test]
    fn icc_profiles_match_the_full_decoder() {
        let pixels = rgb(21, 13);
        let gray = pixels.iter().step_by(3).copied().collect::<Vec<_>>();
        for (color, data, profile) in [
            (
                ExtendedColorType::Rgb8,
                &pixels,
                moxcms::ColorProfile::new_display_p3(),
            ),
            (
                ExtendedColorType::L8,
                &gray,
                moxcms::ColorProfile::new_gray_with_gamma(1.8),
            ),
        ] {
            let bytes = encode_jpeg(data, 21, 13, color, Some(profile.encode().unwrap()), None);
            assert_ne!(
                decode_image_from_bytes(&bytes).unwrap().rgb,
                decode_image_from_bytes(&encode_jpeg(data, 21, 13, color, None, None))
                    .unwrap()
                    .rgb
            );
            assert_matches_full_decoder(&bytes, 6000, &format!("{color:?}"));
        }
    }

    #[test]
    fn rgb_profiles_are_applied_after_downsampling() {
        let pixels = rgb(21, 13);
        let profile = moxcms::ColorProfile::new_display_p3().encode().unwrap();
        let downsampled = |profile| {
            let bytes = encode_jpeg(&pixels, 21, 13, ExtendedColorType::Rgb8, profile, None);
            decode_bounded(ImageInput::Bytes(&bytes), options(5))
                .unwrap()
                .image
                .rgb
        };
        assert_eq!(
            downsampled(Some(profile.clone())),
            converted(downsampled(None), &profile)
        );
    }

    #[test]
    fn gray_profiles_are_applied_before_downsampling() {
        let gray = rgb(21, 13).into_iter().step_by(3).collect::<Vec<_>>();
        let profile = moxcms::ColorProfile::new_gray_with_gamma(1.8)
            .encode()
            .unwrap();
        let bytes = encode_jpeg(&gray, 21, 13, ExtendedColorType::L8, Some(profile), None);
        assert_matches_full_decoder(&bytes, 5, "gray");
    }

    #[test]
    fn profiles_that_expand_when_parsed_are_skipped_within_the_budget() {
        let pixels = rgb(64, 64);
        let unprofiled = decode_image_from_bytes(&encode_jpeg(
            &pixels,
            64,
            64,
            ExtendedColorType::Rgb8,
            None,
            None,
        ))
        .unwrap();
        let lookup_tables = [
            *b"A2B0", *b"A2B1", *b"A2B2", *b"B2A0", *b"B2A1", *b"B2A2", *b"gamt",
        ];
        for profile in [
            profile_with_tag(&[*b"desc"], &localized_text(4096, 65_536)),
            profile_with_tag(&lookup_tables, &lookup_table(96, 4_000)),
            profile_with_tag(&lookup_tables, &lookup_table_with_inputs(96, 4_000)),
        ] {
            let bytes = encode_jpeg(
                &pixels,
                64,
                64,
                ExtendedColorType::Rgb8,
                Some(profile),
                None,
            );
            let budget = MemoryBudget::new(4 * 1024 * 1024);
            let bounded =
                budget.enter(|| decode_bounded(ImageInput::Bytes(&bytes), options(6000)).unwrap());
            assert!(!budget.is_exceeded());
            assert_eq!(bounded.image.rgb, unprofiled.rgb);
            let budget = MemoryBudget::new(4 * 1024 * 1024);
            let full = budget.enter(|| decode_image_from_bytes(&bytes).unwrap());
            assert!(!budget.is_exceeded());
            assert_eq!(full.rgb, unprofiled.rgb);
        }
    }

    #[test]
    fn applies_all_exif_orientations_after_downsampling() {
        let pixels = rgb(16, 8);
        for orientation in 1..=8 {
            let mut exif = b"II\x2a\0\x08\0\0\0\x01\0\x12\x01\x03\0\x01\0\0\0".to_vec();
            exif.extend_from_slice(&[orientation, 0, 0, 0, 0, 0, 0, 0]);
            let bytes = encode_jpeg(&pixels, 16, 8, ExtendedColorType::Rgb8, None, Some(exif));
            for max_side in [4, 6000] {
                assert_matches_full_decoder(
                    &bytes,
                    max_side,
                    &format!("orientation {orientation}"),
                );
            }
        }
    }

    #[test]
    fn path_reads_match_bytes() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("image.png");
        let bytes = encode_jpeg(&rgb(33, 18), 33, 18, ExtendedColorType::Rgb8, None, None);
        std::fs::write(&path, &bytes).unwrap();
        let from_path =
            decode_bounded(ImageInput::Path(path.to_str().unwrap()), options(10)).unwrap();
        let from_bytes = decode_bounded(ImageInput::Bytes(&bytes), options(10)).unwrap();
        assert_eq!(from_path.image.rgb, from_bytes.image.rgb);
        assert_eq!(from_path.image.dimensions, from_bytes.image.dimensions);
    }

    #[test]
    fn progressive_and_separate_scan_jpegs_are_rejected() {
        let pixels = rgb(24, 24);
        let progressive = encode_layout(&pixels, 24, 24, ColorType::Rgb, |encoder| {
            encoder.set_progressive(true)
        });
        let separate = with_separate_scans(&encode_jpeg(
            &pixels,
            24,
            24,
            ExtendedColorType::Rgb8,
            None,
            None,
        ));
        let optimized = encode_layout(&pixels, 24, 24, ColorType::Rgb, |encoder| {
            encoder.set_optimized_huffman_tables(true)
        });
        let quadruple = encode_layout(&pixels, 24, 24, ColorType::Rgb, |encoder| {
            encoder.set_sampling_factor(SamplingFactor::F_4_1)
        });
        for bytes in [progressive, separate, optimized, quadruple] {
            assert!(matches!(
                decode_bounded(ImageInput::Bytes(&bytes), options(8)),
                Err(ImageError::Decode(message)) if message.contains("unsupported JPEG")
            ));
        }
    }

    #[test]
    fn jpegs_with_heights_from_dnl_markers_are_rejected() {
        let bytes = encode_jpeg(&rgb(16, 16), 16, 16, ExtendedColorType::Rgb8, None, None);
        for width in [16, 7000] {
            let result = decode_bounded(
                ImageInput::Bytes(&with_dimensions(&bytes, width, 0)),
                options(6000),
            );
            assert!(
                matches!(&result, Err(ImageError::Decode(message)) if message.contains("DNL")),
                "{width}: {result:?}"
            );
        }
    }

    #[test]
    fn progressive_jpegs_with_one_scan_are_rejected_before_buffering() {
        let mut bytes = with_dimensions(&plain_64(), 4000, 4000);
        let sof = marker(&bytes, 0xc0);
        bytes[sof + 1] = 0xc2;
        let sos = marker(&bytes, 0xda);
        let components = usize::from(bytes[sos + 4]);
        bytes[sos + 6 + 2 * components] = 0;
        let budget = MemoryBudget::new(4 * 1024 * 1024);
        let result = budget.enter(|| decode_bounded(ImageInput::Bytes(&bytes), options(8)));
        assert!(
            matches!(&result, Err(ImageError::Decode(message)) if message.contains("Progressive DCT")),
            "{result:?}"
        );
        assert!(!budget.is_exceeded());
    }

    #[test]
    fn separate_scan_jpegs_behind_unusual_header_bytes_are_rejected_before_buffering() {
        let large = with_dimensions(
            &with_separate_scans(&encode_jpeg(
                &rgb(24, 24),
                24,
                24,
                ExtendedColorType::Rgb8,
                None,
                None,
            )),
            4000,
            4000,
        );
        let mut after_start = large[..2].to_vec();
        after_start.extend_from_slice(b"\xff\x01\x00\x07\xff\xda\x00\x0c\x03");
        after_start.extend_from_slice(&large[2..]);
        let sos = marker(&large, 0xda);
        let mut before_scan = large[..sos].to_vec();
        before_scan.extend_from_slice(b"\xff\x00\xda\x00\x08\x03");
        before_scan.extend_from_slice(&large[sos..]);
        for bytes in [large, after_start, before_scan] {
            let budget = MemoryBudget::new(4 * 1024 * 1024);
            let result = budget.enter(|| decode_bounded(ImageInput::Bytes(&bytes), options(6000)));
            assert!(
                matches!(&result, Err(ImageError::Decode(message)) if message.contains("unsupported JPEG")),
                "{result:?}"
            );
            assert!(!budget.is_exceeded());
        }
    }

    #[test]
    fn next_scan_accepts_only_contiguous_header_segments() {
        let bytes = encode_jpeg(&rgb(8, 8), 8, 8, ExtendedColorType::Rgb8, None, None);
        let sos = marker(&bytes, 0xda);
        let scan = first_scan(&bytes).unwrap();
        assert_eq!(scan.components, 3);
        assert_eq!(scan.end, sos + 2 + 12);
        let gray = encode_jpeg(&[90; 64], 8, 8, ExtendedColorType::L8, None, None);
        assert_eq!(first_scan(&gray).unwrap().components, 1);
        let filled =
            first_scan(b"\xff\xd8\xff\xe0\0\x04ab\xff\xff\xda\0\x0a\x02\x01\0\x02\x11\0\x3f\0")
                .unwrap();
        assert_eq!((filled.components, filled.end), (2, 21));
        for header in [
            &b"\xff\xd8\xff\xe0\0\x04ab\x12\xff\xda\0\x08\x01"[..],
            b"\xff\xd8\xff\0\xda\0\x08\x01",
            b"\xff\xd8\xff\x01\0\x07\xff\xda\0\x08\x01",
            b"\xff\xd8\xff\xd0\0\x04ab\xff\xda\0\x08\x01",
            b"\xff\xd8\xff\xd9\xff\xda\0\x08\x01",
            b"\xff\xd8\xff\xe0\0\x01\xff\xda\0\x08\x01",
            b"\xff\xd8\xff\xe0\0\x10\xff\xda",
            b"\xff\xd8\xff\xda\0\x08",
        ] {
            assert!(
                next_scan(header, START_OF_IMAGE.len()).is_none(),
                "{header:x?}"
            );
        }
    }

    #[test]
    fn missing_end_markers_decode_like_the_intact_jpeg() {
        let bytes = encode_jpeg(&rgb(40, 70), 40, 70, ExtendedColorType::Rgb8, None, None);
        let intact = decode_image_from_bytes(&bytes).unwrap();
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("image.jpg");
        for length in [bytes.len() - 2, bytes.len() - 1] {
            let truncated = &bytes[..length];
            std::fs::write(&path, truncated).unwrap();
            let from_bytes = decode_image_from_bytes(truncated).unwrap();
            let from_path = crate::decode::decode_image_from_path(path.to_str().unwrap()).unwrap();
            for full in [&from_bytes, &from_path] {
                assert_eq!(full.dimensions, intact.dimensions);
                assert!(full.rgb == intact.rgb, "full decode at length {length}");
            }
            for input in [
                ImageInput::Bytes(truncated),
                ImageInput::Path(path.to_str().unwrap()),
            ] {
                let bounded = decode_bounded(input, options(6000)).unwrap().image;
                assert_eq!(bounded.dimensions, intact.dimensions);
                assert!(
                    bounded.rgb == intact.rgb,
                    "bounded decode at length {length}"
                );
            }
        }
        let mut trailing = bytes;
        trailing.extend_from_slice(b"trailing metadata");
        let before = trailing.clone();
        assert!(!repair_missing_end_marker(&mut trailing));
        assert_eq!(trailing, before);
    }

    #[test]
    fn truncated_scans_decode_like_the_full_decoder_given_an_end_marker() {
        let bytes = encode_jpeg(&rgb(40, 70), 40, 70, ExtendedColorType::Rgb8, None, None);
        for length in [marker(&bytes, 0xda) + 20, bytes.len() / 2, bytes.len() - 20] {
            let truncated = &bytes[..length];
            let terminated = [truncated, END_OF_IMAGE].concat();
            assert_eq!(
                decode_bounded(ImageInput::Bytes(truncated), options(6000))
                    .unwrap()
                    .image
                    .rgb,
                decode_image_from_bytes(&terminated).unwrap().rgb,
                "length {length}"
            );
        }
    }

    #[test]
    fn truncated_headers_and_invalid_jpegs_fail() {
        let bytes = encode_jpeg(&rgb(40, 70), 40, 70, ExtendedColorType::Rgb8, None, None);
        for length in [3, 20, marker(&bytes, 0xda)] {
            assert!(
                matches!(
                    decode_bounded(ImageInput::Bytes(&bytes[..length]), options(8)),
                    Err(ImageError::Decode(_))
                ),
                "length {length}"
            );
        }
        assert!(matches!(
            decode_bounded(ImageInput::Bytes(b"\xff\xd8\xff\xe0garbage"), options(8)),
            Err(ImageError::Decode(_))
        ));
    }

    #[test]
    fn oversized_sources_and_budgets_are_too_large() {
        let bytes = encode_jpeg(&rgb(16, 16), 16, 16, ExtendedColorType::Rgb8, None, None);
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("image.jpg");
        let oversized = with_dimensions(&bytes, 22_361, 22_361);
        std::fs::write(&path, &oversized).unwrap();
        for input in [
            ImageInput::Bytes(&oversized),
            ImageInput::Path(path.to_str().unwrap()),
        ] {
            assert!(matches!(
                decode_bounded(input, options(6000)),
                Err(ImageError::TooLarge(_))
            ));
        }
        let large = with_dimensions(&bytes, 22_360, 22_360);
        let small_budget = BoundedDecodeOptions {
            max_memory_bytes: 64 * 1024 * 1024,
            ..BoundedDecodeOptions::default()
        };
        assert!(matches!(
            decode_bounded(ImageInput::Bytes(&large), small_budget),
            Err(ImageError::TooLarge(_))
        ));
        std::fs::write(&path, &bytes).unwrap();
        assert!(matches!(
            decode_bounded(
                ImageInput::Path(path.to_str().unwrap()),
                BoundedDecodeOptions {
                    max_memory_bytes: bytes.len() as u64 - 1,
                    ..BoundedDecodeOptions::default()
                }
            ),
            Err(ImageError::TooLarge(_))
        ));
    }

    #[test]
    fn files_close_to_the_budget_are_rejected_before_reading() {
        let max_memory_bytes = 1024 * 1024;
        let mut bytes = encode_jpeg(&rgb(16, 16), 16, 16, ExtendedColorType::Rgb8, None, None);
        bytes.resize(max_memory_bytes - END_OF_IMAGE.len(), 0);
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("padded.jpg");
        std::fs::write(&path, &bytes).unwrap();
        let budget = MemoryBudget::new(max_memory_bytes);
        let result = budget.enter(|| {
            decode_bounded(
                ImageInput::Path(path.to_str().unwrap()),
                BoundedDecodeOptions {
                    max_memory_bytes: max_memory_bytes as u64,
                    ..BoundedDecodeOptions::default()
                },
            )
        });
        assert!(matches!(result, Err(ImageError::TooLarge(_))));
        assert!(!budget.is_exceeded());
    }

    #[test]
    fn memory_estimate_covers_the_decode() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("image.jpg");
        let profile = moxcms::ColorProfile::new_display_p3().encode().unwrap();
        let wide = rgb(4000, 40);
        let mut files = [(1, 1, 1), (640, 480, 6000), (1200, 900, 300)]
            .map(|(width, height, max_side)| {
                let bytes = encode_jpeg(
                    &rgb(width, height),
                    width,
                    height,
                    ExtendedColorType::Rgb8,
                    Some(profile.clone()),
                    None,
                );
                (bytes, max_side)
            })
            .to_vec();
        for sampling in [
            SamplingFactor::F_1_1,
            SamplingFactor::F_2_1,
            SamplingFactor::F_1_2,
            SamplingFactor::F_2_2,
        ] {
            files.push((
                encode_layout(&wide, 4000, 40, ColorType::Rgb, |encoder| {
                    encoder.set_sampling_factor(sampling)
                }),
                300,
            ));
        }
        for (bytes, max_side) in files {
            std::fs::write(&path, &bytes).unwrap();
            let mut decoder = JpegDecoder::new(ZCursor::new(&bytes));
            decoder.decode_headers().unwrap();
            let (width, height) = decoder.dimensions().unwrap();
            let source = Dimensions {
                width: width as u32,
                height: height as u32,
            };
            let target = target_dimensions(&source, max_side);
            let retained = bytes.len() as u64
                + END_OF_IMAGE.len() as u64
                + METADATA_COPIES * first_scan(&bytes).unwrap().end as u64;
            let budget = MemoryBudget::new(required_bytes(retained, &source, &target) as usize);
            let decoded = budget
                .enter(|| {
                    decode_bounded(ImageInput::Path(path.to_str().unwrap()), options(max_side))
                })
                .unwrap();
            assert_eq!(decoded.image.dimensions, target);
            assert!(!budget.is_exceeded(), "{source:?}");
        }
    }

    #[test]
    fn large_metadata_counts_towards_the_budget() {
        let profile = (0..2 * 1024 * 1024)
            .map(|i| (i * 31 % 251) as u8)
            .collect::<Vec<_>>();
        let bytes = encode_jpeg(
            &[10, 20, 30],
            1,
            1,
            ExtendedColorType::Rgb8,
            Some(profile),
            None,
        );
        assert!(bytes.ends_with(END_OF_IMAGE));
        let source = Dimensions {
            width: 1,
            height: 1,
        };
        let retained = METADATA_COPIES * first_scan(&bytes).unwrap().end as u64;
        let estimate = required_bytes(retained, &source, &source);
        let budget = MemoryBudget::new(estimate as usize);
        assert!(
            budget
                .enter(|| decode_bounded(
                    ImageInput::Bytes(&bytes),
                    BoundedDecodeOptions::default()
                ))
                .is_ok()
        );
        assert!(!budget.is_exceeded());
        assert!(matches!(
            decode_bounded(
                ImageInput::Bytes(&bytes),
                BoundedDecodeOptions {
                    max_memory_bytes: 2 * 1024 * 1024,
                    ..BoundedDecodeOptions::default()
                }
            ),
            Err(ImageError::TooLarge(_))
        ));
    }

    fn plain_64() -> Vec<u8> {
        encode_layout(&rgb(64, 64), 64, 64, ColorType::Rgb, |encoder| {
            encoder.set_sampling_factor(SamplingFactor::F_2_2)
        })
    }

    #[test]
    fn scan_data_ends_at_the_first_marker_after_the_scan() {
        let scan = ScanHeader {
            components: 3,
            end: 0,
        };
        let data_end = |bytes: &[u8], header| scan_data(bytes, header).map(|scan| scan.data_end);
        let data = b"\x12\xff\x00\x34\xff\xd3\x56\xff\xff\xd9\xff\xe1";
        assert_eq!(data_end(data, scan).unwrap(), 8);
        assert_eq!(data_end(b"\x12\x34\xff", scan).unwrap(), 3);
        assert_eq!(data_end(b"\x12\x34", scan).unwrap(), 2);
        assert_eq!(data_end(b"\x12\xff\xe1\0\x04ab\xff\xd9", scan).unwrap(), 1);
        assert_eq!(
            data_end(b"\x12\xff\xe1\0\x04ab\x99\xff\xda\0\x08\x01", scan).unwrap(),
            1
        );
        for later_scan in [
            &b"\x12\xff\xda\0\x08\x01\x01\0\0\x3f\0"[..],
            b"\x12\xff\xe1\0\x04ab\xff\xff\xda\0\x08\x01\x01\0\0\x3f\0",
        ] {
            assert!(matches!(
                data_end(later_scan, scan),
                Err(ImageError::Decode(message)) if message.contains("more than one scan")
            ));
        }
        let beyond = ScanHeader {
            components: 3,
            end: 9,
        };
        assert_eq!(data_end(b"\xff\xd8", beyond).unwrap(), 2);
    }

    #[test]
    fn entropy_data_matches_a_byte_by_byte_scan() {
        const SPECIAL: [u8; 8] = [0xff, 0x00, 0xd0, 0xd7, 0xd9, 0xe1, 0x12, 0xfe];
        let mut state = 7u32;
        let mut random = move || {
            state = state.wrapping_mul(1_103_515_245).wrapping_add(12_345);
            (state >> 16) as u8
        };
        for length in [0, 1, 2, 63, 64, 65, 128, 129, 1000] {
            for density in [0, 4, 64, 255] {
                let bytes = (0..length)
                    .map(|_| {
                        if random() < density {
                            SPECIAL[usize::from(random() % 8)]
                        } else {
                            random() % 0xff
                        }
                    })
                    .collect::<Vec<_>>();
                for start in [0, 1, 5, 70] {
                    let end = bytes
                        .get(start..)
                        .and_then(|data| {
                            data.windows(2).position(|pair| {
                                pair[0] == 0xff && !matches!(pair[1], 0x00 | 0xd0..=0xd7 | 0xff)
                            })
                        })
                        .map_or(bytes.len(), |position| start + position);
                    let restarts = (start..end)
                        .filter(|&index| {
                            bytes[index] == 0xff
                                && matches!(bytes.get(index + 1), Some(0xd0..=0xd7))
                        })
                        .collect::<Vec<_>>();
                    assert_eq!(
                        entropy_data(&bytes, start),
                        (end, restarts),
                        "{length} bytes, density {density}, from {start}"
                    );
                }
            }
        }
    }

    #[test]
    fn restart_positions_are_capped() {
        let mut bytes = (0..2 * MAX_RESTART_MARKERS)
            .flat_map(|index| [0xff, 0xd0 + (index % 8) as u8])
            .collect::<Vec<_>>();
        bytes.extend_from_slice(END_OF_IMAGE);
        let (end, restarts) = entropy_data(&bytes, 0);
        assert_eq!(end, bytes.len() - END_OF_IMAGE.len());
        assert_eq!(restarts.len(), MAX_RESTART_MARKERS);
        assert_eq!(
            restarts[MAX_RESTART_MARKERS - 1],
            2 * (MAX_RESTART_MARKERS - 1)
        );
    }

    fn tall_height() -> u32 {
        ((MAX_FINISHING_TASKS + 2) * (CHUNK_ROWS + MAX_STRIPE_ROWS)) as u32
    }

    fn tall_rotated_jpeg(width: u32, icc_profile: Option<Vec<u8>>) -> Vec<u8> {
        let mut exif = b"II\x2a\0\x08\0\0\0\x01\0\x12\x01\x03\0\x01\0\0\0".to_vec();
        exif.extend_from_slice(&[6, 0, 0, 0, 0, 0, 0, 0]);
        encode_jpeg(
            &rgb(width, tall_height()),
            width,
            tall_height(),
            ExtendedColorType::Rgb8,
            icc_profile,
            Some(exif),
        )
    }

    #[test]
    fn full_size_decodes_fill_every_byte_of_a_reused_buffer() {
        for bytes in [plain_64(), tall_rotated_jpeg(24, None)] {
            let expected = decode_bounded(ImageInput::Bytes(&bytes), options(6000))
                .unwrap()
                .image
                .rgb;
            let reusable = vec![0xa5; expected.len()];
            let allocation = reusable.as_ptr();
            let decoded =
                decode_bounded_reusing(ImageInput::Bytes(&bytes), options(6000), reusable)
                    .unwrap()
                    .image
                    .rgb;
            assert_eq!(decoded.as_ptr(), allocation);
            assert_eq!(decoded, expected);
        }
    }

    #[test]
    fn buffers_of_another_size_are_not_reused() {
        let bytes = plain_64();
        let expected = decode_bounded(ImageInput::Bytes(&bytes), options(6000))
            .unwrap()
            .image
            .rgb;
        for capacity in [expected.len() - 1, expected.len() + 1, 2 * expected.len()] {
            let reusable = Vec::with_capacity(capacity);
            let decoded =
                decode_bounded_reusing(ImageInput::Bytes(&bytes), options(6000), reusable)
                    .unwrap()
                    .image
                    .rgb;
            assert_eq!(decoded.capacity(), expected.len(), "{capacity}");
            assert_eq!(decoded, expected);
        }
    }

    #[test]
    fn reusable_buffers_that_do_not_fit_beside_the_input_are_dropped_before_reading() {
        let bytes = encode_layout(&rgb(512, 512), 512, 512, ColorType::Rgb, |encoder| {
            encoder.set_sampling_factor(SamplingFactor::F_2_2)
        });
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("image.jpg");
        std::fs::write(&path, &bytes).unwrap();
        let source = Dimensions {
            width: 512,
            height: 512,
        };
        let owned = (bytes.len() + END_OF_IMAGE.len()) as u64;
        let retained =
            owned + METADATA_COPIES * first_scan(&bytes).unwrap().end as u64 + HEADER_PARSING_BYTES;
        let max_memory_bytes = required_bytes(retained, &source, &source);
        let budget = MemoryBudget::new(max_memory_bytes as usize);
        let decoded = budget
            .enter(|| {
                decode_bounded_reusing(
                    ImageInput::Path(path.to_str().unwrap()),
                    BoundedDecodeOptions {
                        max_memory_bytes,
                        ..options(6000)
                    },
                    vec![0xa5; (max_memory_bytes - owned / 2) as usize],
                )
            })
            .unwrap();
        assert!(!budget.is_exceeded());
        assert_eq!(
            decoded.image.rgb,
            decode_bounded(ImageInput::Bytes(&bytes), options(6000))
                .unwrap()
                .image
                .rgb
        );
    }

    #[test]
    fn full_size_decodes_keep_the_admission_threshold() {
        let profile = moxcms::ColorProfile::new_display_p3().encode().unwrap();
        for (bytes, width, height) in [
            (plain_64(), 64, 64),
            (tall_rotated_jpeg(24, Some(profile)), 24, tall_height()),
        ] {
            let roomy = decode_bounded(ImageInput::Bytes(&bytes), options(6000)).unwrap();
            let source = Dimensions { width, height };
            let retained = METADATA_COPIES * first_scan(&bytes).unwrap().end as u64;
            let threshold = required_bytes(retained + HEADER_PARSING_BYTES, &source, &source);
            let decode = |max_memory_bytes| {
                decode_bounded(
                    ImageInput::Bytes(&bytes),
                    BoundedDecodeOptions {
                        max_memory_bytes,
                        ..options(6000)
                    },
                )
            };
            assert!(matches!(
                decode(threshold - 1),
                Err(ImageError::TooLarge(_))
            ));
            assert_eq!(decode(threshold).unwrap().image.rgb, roomy.image.rgb);
        }
    }

    #[test]
    fn rotated_lookup_table_decodes_at_the_finishing_allowance_match_the_stripes() {
        let width = 1024;
        let bytes = tall_rotated_jpeg(width, Some(lookup_table_profile()));
        let unprofiled = decode_bounded(
            ImageInput::Bytes(&tall_rotated_jpeg(width, None)),
            options(6000),
        )
        .unwrap();
        let source = Dimensions {
            width,
            height: tall_height(),
        };
        let retained = METADATA_COPIES * first_scan(&bytes).unwrap().end as u64;
        let required = required_bytes(retained + HEADER_PARSING_BYTES, &source, &source);
        let decode = |max_memory_bytes: u64, context: &str| {
            let budget = MemoryBudget::new(max_memory_bytes as usize);
            let decoded = budget
                .enter(|| {
                    decode_bounded(
                        ImageInput::Bytes(&bytes),
                        BoundedDecodeOptions {
                            max_memory_bytes,
                            ..options(6000)
                        },
                    )
                })
                .unwrap();
            assert!(!budget.is_exceeded(), "{max_memory_bytes}, {context}");
            decoded.image.rgb
        };
        let stripes = decode(required, "row stripes");
        assert_ne!(stripes, unprofiled.image.rgb);
        in_each_decoding_context(|context| {
            assert_eq!(
                decode(required + finishing_bytes(&source), context),
                stripes,
                "{context}"
            );
        });
    }

    #[test]
    fn a_finishing_task_fits_its_share_of_the_allowance() {
        let width = 1024;
        let rows = CHUNK_ROWS + MAX_STRIPE_ROWS - 1;
        let source = Dimensions {
            width,
            height: rows as u32,
        };
        let profile = lookup_table_profile();
        let mut converter = IccConverter::new(Some(&profile));
        converter.apply_to_rgb8(&mut rgb(width, 1));
        assert!(converter.is_active());
        let mut chunk = rgb(width, source.height);
        let mut transposed = vec![0; chunk.len()];
        let mut output = OrientedOutput::new(
            &mut transposed,
            &source,
            Placement::new(Orientation::Rotate90),
        );
        let budget = MemoryBudget::new(
            (finishing_bytes(&source) / (MAX_FINISHING_TASKS as u64 + 1)) as usize,
        );
        budget.enter(|| finish_rows(&mut converter.clone(), &mut chunk, Some(output.take(rows))));
        assert!(!budget.is_exceeded());
        assert_ne!(chunk, rgb(width, source.height));
    }

    fn lookup_table_profile() -> Vec<u8> {
        let lookup_tables = [
            *b"A2B0", *b"A2B1", *b"A2B2", *b"B2A0", *b"B2A1", *b"B2A2", *b"gamt",
        ];
        profile_with_tag(
            &lookup_tables,
            &tag(&eight_bit_lookup_table_profile(17, 0x6b), *b"A2B0"),
        )
    }

    #[test]
    fn finishing_tasks_are_capped_while_the_finishing_thread_is_busy() {
        let bytes = tall_rotated_jpeg(24, None);
        let most = FINISHING_POOL.as_ref().unwrap().install(|| {
            MOST_FINISHING_TASKS.set(0);
            drop(decode_bounded(ImageInput::Bytes(&bytes), options(6000)).unwrap());
            MOST_FINISHING_TASKS.get()
        });
        assert_eq!(most, MAX_FINISHING_TASKS);
    }

    fn in_each_finishing_context(test: impl Fn(&str) + Sync) {
        FINISHING_POOL
            .as_ref()
            .unwrap()
            .install(|| test("on the finishing thread"));
        in_each_decoding_context(test);
    }

    fn in_each_decoding_context(test: impl Fn(&str) + Sync) {
        test("on the calling thread");
        rayon::ThreadPoolBuilder::new()
            .num_threads(2)
            .build()
            .unwrap()
            .install(|| test("on another pool"));
    }

    #[test]
    fn full_size_rows_are_converted_and_oriented_in_chunks() {
        let (width, height) = (24, tall_height());
        let pixels = rgb(width, height);
        let profile = moxcms::ColorProfile::new_display_p3().encode().unwrap();
        for exif_orientation in 1..=8 {
            for profile in [None, Some(profile.clone())] {
                let mut exif = b"II\x2a\0\x08\0\0\0\x01\0\x12\x01\x03\0\x01\0\0\0".to_vec();
                exif.extend_from_slice(&[exif_orientation, 0, 0, 0, 0, 0, 0, 0]);
                let label = format!(
                    "orientation {exif_orientation}, profile {}",
                    profile.is_some()
                );
                let bytes = encode_jpeg(
                    &pixels,
                    width,
                    height,
                    ExtendedColorType::Rgb8,
                    profile,
                    Some(exif),
                );
                in_each_finishing_context(|context| {
                    assert_matches_full_decoder(&bytes, 6000, &format!("{label}, {context}"))
                });
            }
        }
    }

    #[test]
    fn metadata_after_the_scan_is_not_kept_by_the_decoder() {
        let plain = plain_64();
        let mut bytes = plain[..plain.len() - END_OF_IMAGE.len()].to_vec();
        for sequence in 1..=64 {
            let mut chunk = b"ICC_PROFILE\0".to_vec();
            chunk.extend_from_slice(&[sequence, 64]);
            chunk.extend(std::iter::repeat_n(sequence, 65_000));
            bytes.extend_from_slice(&[0xff, 0xe2]);
            bytes.extend_from_slice(&u16::try_from(chunk.len() + 2).unwrap().to_be_bytes());
            bytes.extend_from_slice(&chunk);
        }
        bytes.extend_from_slice(END_OF_IMAGE);
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("image.jpg");
        std::fs::write(&path, &bytes).unwrap();
        let expected = decode_bounded(ImageInput::Bytes(&plain), options(6000)).unwrap();
        let source = Dimensions {
            width: 64,
            height: 64,
        };
        let header = METADATA_COPIES * first_scan(&bytes).unwrap().end as u64;
        for (file, owned) in [
            (None, plain.len() as u64),
            (
                Some(path.to_str().unwrap()),
                (bytes.len() + END_OF_IMAGE.len()) as u64,
            ),
        ] {
            let input = || file.map_or(ImageInput::Bytes(&bytes), ImageInput::Path);
            let estimate = required_bytes(owned + header, &source, &source);
            let admitted = estimate + HEADER_PARSING_BYTES;
            let limit = |max_memory_bytes| BoundedDecodeOptions {
                max_memory_bytes,
                ..BoundedDecodeOptions::default()
            };
            let budget = MemoryBudget::new(estimate as usize);
            let decoded = budget
                .enter(|| decode_bounded(input(), limit(admitted)))
                .unwrap();
            assert!(!budget.is_exceeded());
            assert_eq!(decoded.image.rgb, expected.image.rgb);
            assert!(matches!(
                decode_bounded(input(), limit(admitted - 1)),
                Err(ImageError::TooLarge(_))
            ));
        }
    }

    #[test]
    fn later_scans_are_rejected() {
        let plain = plain_64();
        let sos = marker(&plain, 0xda);
        let scan = &plain[sos..plain.len() - END_OF_IMAGE.len()];
        let mut repeated = plain[..plain.len() - END_OF_IMAGE.len()].to_vec();
        repeated.extend_from_slice(scan);
        repeated.extend_from_slice(END_OF_IMAGE);
        let mut behind_segment = plain[..plain.len() - END_OF_IMAGE.len()].to_vec();
        behind_segment.extend_from_slice(b"\xff\xfe\0\x05abc");
        behind_segment.extend_from_slice(scan);
        behind_segment.extend_from_slice(END_OF_IMAGE);
        for bytes in [repeated, behind_segment] {
            assert!(matches!(
                decode_bounded(ImageInput::Bytes(&bytes), options(6000)),
                Err(ImageError::Decode(message)) if message.contains("more than one scan")
            ));
        }
    }

    #[test]
    fn huffman_table_expansion_fits_the_header_allowance() {
        let plain = plain_64();
        let mut segment = Vec::new();
        for _ in 0..65_533 / 17 {
            segment.push(0x10);
            segment.extend_from_slice(&[0; 16]);
        }
        let mut bytes = plain[..START_OF_IMAGE.len()].to_vec();
        bytes.extend_from_slice(&[0xff, 0xc4]);
        bytes.extend_from_slice(&u16::try_from(segment.len() + 2).unwrap().to_be_bytes());
        bytes.extend_from_slice(&segment);
        bytes.extend_from_slice(&plain[START_OF_IMAGE.len()..]);
        let allowance =
            METADATA_COPIES * first_scan(&bytes).unwrap().end as u64 + HEADER_PARSING_BYTES;
        let budget = MemoryBudget::new(allowance as usize);
        let decoded = budget
            .enter(|| decode_bounded(ImageInput::Bytes(&bytes), BoundedDecodeOptions::default()))
            .unwrap();
        assert!(!budget.is_exceeded());
        assert_eq!(
            decoded.image.rgb,
            decode_bounded(ImageInput::Bytes(&plain), options(6000))
                .unwrap()
                .image
                .rgb
        );
        let budget = MemoryBudget::new(1024 * 1024);
        let result = budget.enter(|| {
            decode_bounded(
                ImageInput::Bytes(&bytes),
                BoundedDecodeOptions {
                    max_memory_bytes: allowance - 1,
                    ..BoundedDecodeOptions::default()
                },
            )
        });
        assert!(matches!(result, Err(ImageError::TooLarge(_))));
        assert!(!budget.is_exceeded());
    }

    pub(super) fn eight_bit_lookup_table_profile(grid: usize, marker_value: u8) -> Vec<u8> {
        use moxcms::{
            ColorProfile, LutMultidimensionalType, LutStore, LutWarehouse, Matrix3d, ToneReprCurve,
            Vector3d,
        };
        let identity = || ToneReprCurve::Lut(vec![0, u16::MAX]);
        let mut table = Vec::with_capacity(grid * grid * grid * 3);
        for red in 0..grid {
            for green in 0..grid {
                for blue in 0..grid {
                    for value in [red, green, blue] {
                        table.push((value * 255 / (grid - 1)) as u8);
                    }
                }
            }
        }
        table[1] = marker_value;
        let mut grid_points = [0; 16];
        grid_points[..3].fill(grid as u8);
        let mut profile = ColorProfile::new_display_p3();
        profile.red_trc = None;
        profile.green_trc = None;
        profile.blue_trc = None;
        profile.lut_a_to_b_perceptual =
            Some(LutWarehouse::Multidimensional(LutMultidimensionalType {
                num_input_channels: 3,
                num_output_channels: 3,
                grid_points,
                clut: Some(LutStore::Store8(table)),
                a_curves: vec![identity(), identity(), identity()],
                b_curves: vec![identity(), identity(), identity()],
                m_curves: Vec::new(),
                matrix: Matrix3d::IDENTITY,
                bias: Vector3d::default(),
            }));
        profile.encode().unwrap()
    }

    pub(super) fn tag(profile: &[u8], signature: [u8; 4]) -> Vec<u8> {
        let count = u32::from_be_bytes(profile[128..132].try_into().unwrap()) as usize;
        let entry = profile[132..132 + 12 * count]
            .as_chunks::<12>()
            .0
            .iter()
            .find(|entry| entry[..4] == signature)
            .unwrap();
        let offset = u32::from_be_bytes(entry[4..8].try_into().unwrap()) as usize;
        let size = u32::from_be_bytes(entry[8..12].try_into().unwrap()) as usize;
        profile[offset..offset + size].to_vec()
    }

    fn two_component_jpeg(width: u16, height: u16, icc_profile: Option<&[u8]>) -> Vec<u8> {
        let mut jpeg = START_OF_IMAGE.to_vec();
        if let Some(profile) = icc_profile {
            jpeg.extend_from_slice(&[0xff, 0xe2]);
            jpeg.extend_from_slice(&u16::try_from(16 + profile.len()).unwrap().to_be_bytes());
            jpeg.extend_from_slice(b"ICC_PROFILE\0\x01\x01");
            jpeg.extend_from_slice(profile);
        }
        jpeg.extend_from_slice(&[0xff, 0xdb, 0, 67, 0]);
        jpeg.extend_from_slice(&[1; 64]);
        jpeg.extend_from_slice(&[0xff, 0xc0, 0, 14, 8]);
        jpeg.extend_from_slice(&height.to_be_bytes());
        jpeg.extend_from_slice(&width.to_be_bytes());
        jpeg.extend_from_slice(&[2, 1, 0x11, 0, 2, 0x11, 0]);
        for (class, symbol) in [(0x00, 4), (0x10, 0)] {
            jpeg.extend_from_slice(&[0xff, 0xc4, 0, 20, class, 1]);
            jpeg.extend_from_slice(&[0; 15]);
            jpeg.push(symbol);
        }
        jpeg.extend_from_slice(&[0xff, 0xda, 0, 10, 2, 1, 0, 2, 0, 0, 63, 0]);
        let blocks = usize::from(width / 8) * usize::from(height / 8);
        for _ in 0..blocks / 2 {
            jpeg.extend_from_slice(&[0x78, 0x07, 0x80]);
        }
        jpeg.extend_from_slice(END_OF_IMAGE);
        jpeg
    }

    #[test]
    fn two_component_jpegs_return_unsupported_with_or_without_icc() {
        use std::io::Write as _;

        use crate::decode::decode_image_from_path;

        let profile = lookup_table_profile();
        for icc in [None, Some(profile.as_slice())] {
            let bytes = two_component_jpeg(32, 40, icc);
            let mut file = tempfile::Builder::new().suffix(".jpg").tempfile().unwrap();
            file.write_all(&bytes).unwrap();
            let path = file.path().to_str().unwrap();
            let assert_unsupported = |error| {
                assert!(
                    matches!(error, ImageError::Unsupported(ref reason)
                        if reason.contains(MULTIBAND_UNSUPPORTED)),
                    "expected an unsupported JPEG color layout, got {error:?}"
                );
            };
            assert_unsupported(decode_image_from_bytes(&bytes).unwrap_err());
            assert_unsupported(decode_image_from_path(path).unwrap_err());
            for input in [ImageInput::Bytes(&bytes), ImageInput::Path(path)] {
                assert_unsupported(decode_bounded(input, options(6000)).unwrap_err());
            }
        }
    }

    #[test]
    fn uncached_lookup_table_profiles_fit_the_estimate() {
        let lookup_tables = [
            *b"A2B0", *b"A2B1", *b"A2B2", *b"B2A0", *b"B2A1", *b"B2A2", *b"gamt",
        ];
        let shared = profile_with_tag(
            &lookup_tables,
            &tag(&eight_bit_lookup_table_profile(85, 0x6b), *b"A2B0"),
        );
        let pixels = rgb(64, 64);
        let unprofiled = decode_bounded(
            ImageInput::Bytes(&encode_layout(&pixels, 64, 64, ColorType::Rgb, |encoder| {
                encoder.set_sampling_factor(SamplingFactor::F_2_2);
            })),
            options(6000),
        )
        .unwrap();
        for profile in [eight_bit_lookup_table_profile(60, 0x5a), shared] {
            let bytes = encode_layout(&pixels, 64, 64, ColorType::Rgb, |encoder| {
                encoder.set_sampling_factor(SamplingFactor::F_2_2);
                encoder.add_icc_profile(&profile).unwrap();
            });
            let source = Dimensions {
                width: 64,
                height: 64,
            };
            let retained = METADATA_COPIES * first_scan(&bytes).unwrap().end as u64;
            let estimate = required_bytes(retained, &source, &source);
            let budget = MemoryBudget::new(estimate as usize);
            let decoded = budget
                .enter(|| {
                    decode_bounded(
                        ImageInput::Bytes(&bytes),
                        BoundedDecodeOptions {
                            max_memory_bytes: estimate + HEADER_PARSING_BYTES,
                            ..BoundedDecodeOptions::default()
                        },
                    )
                })
                .unwrap();
            assert!(!budget.is_exceeded());
            assert_ne!(decoded.image.rgb, unprofiled.image.rgb);
        }
    }

    #[test]
    fn rotated_images_with_expanding_profiles_fit_the_admitted_budget() {
        let lookup_tables = [
            *b"A2B0", *b"A2B1", *b"A2B2", *b"B2A0", *b"B2A1", *b"B2A2", *b"gamt",
        ];
        let mut exif = b"II\x2a\0\x08\0\0\0\x01\0\x12\x01\x03\0\x01\0\0\0".to_vec();
        exif.extend_from_slice(&[6, 0, 0, 0, 0, 0, 0, 0]);
        let image = |profile| {
            with_dimensions(
                &encode_jpeg(
                    &rgb(16, 16),
                    16,
                    16,
                    ExtendedColorType::Rgb8,
                    profile,
                    Some(exif.clone()),
                ),
                500,
                5200,
            )
        };
        let unprofiled = decode_bounded(ImageInput::Bytes(&image(None)), options(6000)).unwrap();
        let bytes = image(Some(profile_with_tag(
            &lookup_tables,
            &lookup_table(4, 40_000),
        )));
        let source = Dimensions {
            width: 500,
            height: 5200,
        };
        let retained = METADATA_COPIES * first_scan(&bytes).unwrap().end as u64;
        let estimate = required_bytes(retained, &source, &source);
        let decode = |max_memory_bytes: u64| {
            let budget = MemoryBudget::new(max_memory_bytes as usize);
            let result = budget.enter(|| {
                decode_bounded(
                    ImageInput::Bytes(&bytes),
                    BoundedDecodeOptions {
                        max_memory_bytes,
                        ..BoundedDecodeOptions::default()
                    },
                )
            });
            assert!(!budget.is_exceeded(), "{max_memory_bytes}");
            result
        };
        assert!(matches!(decode(estimate), Err(ImageError::TooLarge(_))));
        let decoded = decode(estimate + HEADER_PARSING_BYTES).unwrap();
        assert_eq!(
            decoded.image.dimensions,
            Dimensions {
                width: 5200,
                height: 500
            }
        );
        assert_ne!(decoded.image.rgb, unprofiled.image.rgb);
    }

    #[test]
    fn downscaled_lookup_table_conversions_fit_the_estimate() {
        let profile = eight_bit_lookup_table_profile(9, 0x5a);
        let image = |profile| {
            with_dimensions(
                &encode_jpeg(&rgb(16, 16), 16, 16, ExtendedColorType::Rgb8, profile, None),
                600,
                9000,
            )
        };
        let bytes = image(Some(profile.clone()));
        let source = Dimensions {
            width: 600,
            height: 9000,
        };
        let target = target_dimensions(&source, 4500);
        let retained = METADATA_COPIES * first_scan(&bytes).unwrap().end as u64;
        let estimate = required_bytes(retained, &source, &target);
        let budget = MemoryBudget::new(estimate as usize);
        let decoded = budget
            .enter(|| {
                decode_bounded(
                    ImageInput::Bytes(&bytes),
                    BoundedDecodeOptions {
                        max_side: 4500,
                        max_memory_bytes: estimate + HEADER_PARSING_BYTES,
                    },
                )
            })
            .unwrap();
        assert!(!budget.is_exceeded());
        let unprofiled = decode_bounded(ImageInput::Bytes(&image(None)), options(4500)).unwrap();
        assert_eq!(decoded.image.dimensions, target);
        assert_eq!(decoded.image.rgb, converted(unprofiled.image.rgb, &profile));
    }

    #[test]
    fn jpeg_fixtures_match_the_full_decoder_when_present() {
        let Some(directory) = fixtures_dir().filter(|path| path.exists()) else {
            eprintln!("Skipping: external JPEG fixtures not present");
            return;
        };
        for name in [
            "ml/indexing/v1/files/people.jpeg",
            "ml/indexing/v1/files/man.jpeg",
            "ml/indexing/v1/files/singapore.jpg",
            "ml/indexing/v1/files/1343_rotate_90_cw.jpg",
            "ml/indexing/v1/files/IMG_pano.jpg",
            "media/motion-photos/v1/files/motionphoto.jpg",
            "media/motion-photos/v1/files/pixel_8.jpg",
        ] {
            let bytes = std::fs::read(directory.join(name)).unwrap();
            for max_side in [6000, 97] {
                assert_matches_full_decoder(&bytes, max_side, name);
            }
        }
        let progressive =
            std::fs::read(directory.join("ml/indexing/v1/files/starwatchers.jpg")).unwrap();
        assert!(matches!(
            decode_bounded(ImageInput::Bytes(&progressive), options(6000)),
            Err(ImageError::Decode(_))
        ));
    }

    struct Pattern {
        width: u16,
        height: u16,
    }

    impl jpeg_encoder::ImageBuffer for Pattern {
        fn get_jpeg_color_type(&self) -> JpegColorType {
            JpegColorType::Ycbcr
        }

        fn width(&self) -> u16 {
            self.width
        }

        fn height(&self) -> u16 {
            self.height
        }

        fn fill_buffers(&self, y: u16, buffers: &mut [Vec<u8>; 4]) {
            for x in 0..self.width {
                buffers[0].push((x % 251) as u8);
                buffers[1].push((y % 241) as u8);
                buffers[2].push(((x / 7 + y / 5) % 239) as u8);
            }
        }
    }

    #[test]
    #[ignore = "200 MP streaming memory regression; run in release mode"]
    fn streams_200_megapixels() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("large.jpg");
        let mut bytes = Vec::new();
        let mut encoder = Encoder::new(&mut bytes, 90);
        encoder.set_sampling_factor(SamplingFactor::F_2_2);
        encoder
            .encode_image(Pattern {
                width: 16_320,
                height: 12_240,
            })
            .unwrap();
        std::fs::write(&path, &bytes).unwrap();
        let limit = bytes.len() + 100 * 1024 * 1024;
        drop(bytes);
        let budget = MemoryBudget::new(limit);
        let output = budget
            .enter(|| decode_bounded(ImageInput::Path(path.to_str().unwrap()), options(6000)))
            .unwrap();
        assert!(!budget.is_exceeded());
        assert_eq!(
            output.image.dimensions,
            Dimensions {
                width: 6000,
                height: 4500
            }
        );
    }
}
