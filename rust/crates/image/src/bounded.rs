use std::{
    fs::File,
    io::{BufRead, BufReader, Cursor, Seek},
    mem,
};

use image::metadata::Orientation;

use crate::{DecodedImage, Dimensions, ImageError, ImageResult};

pub(crate) const MAX_SIDE: u32 = 6000;
pub(crate) const MAX_SOURCE_PIXELS: u64 = 500_000_000;
const TRANSPOSE_TILE: usize = 16;

pub enum ImageInput<'a> {
    Path(&'a str),
    Bytes(&'a [u8]),
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct BoundedDecodeOptions {
    pub max_side: u32,
    pub max_memory_bytes: u64,
}

impl Default for BoundedDecodeOptions {
    fn default() -> Self {
        Self {
            max_side: MAX_SIDE,
            max_memory_bytes: 512 * 1024 * 1024,
        }
    }
}

#[derive(Clone, Debug)]
pub struct BoundedDecodedImage {
    pub image: DecodedImage,
    pub original_dimensions: Dimensions,
}

pub(crate) enum Format {
    Png,
    Heif,
    Jpeg,
}

pub fn decode_bounded(
    input: ImageInput<'_>,
    options: BoundedDecodeOptions,
) -> ImageResult<BoundedDecodedImage> {
    decode_bounded_reusing(input, options, Vec::new())
}

pub fn decode_bounded_reusing(
    input: ImageInput<'_>,
    options: BoundedDecodeOptions,
    reusable: Vec<u8>,
) -> ImageResult<BoundedDecodedImage> {
    if !(1..=MAX_SIDE).contains(&options.max_side) {
        return Err(ImageError::Postprocess(format!(
            "maximum side must be between 1 and {MAX_SIDE}"
        )));
    }
    match input {
        ImageInput::Path(path) => {
            let file = File::open(path).map_err(|error| {
                ImageError::Decode(format!("failed to open image file '{path}': {error}"))
            })?;
            let mut reader = BufReader::new(file);
            let header = reader
                .fill_buf()
                .map_err(|error| ImageError::Decode(error.to_string()))?;
            decode_format(sniff(header), reader, input, options, reusable)
        }
        ImageInput::Bytes(bytes) => {
            decode_format(sniff(bytes), Cursor::new(bytes), input, options, reusable)
        }
    }
}

pub(crate) fn sniff(header: &[u8]) -> Option<Format> {
    if header.starts_with(crate::png::SIGNATURE) {
        Some(Format::Png)
    } else if has_heif_brand(header) {
        Some(Format::Heif)
    } else if header.starts_with(crate::jpeg::SIGNATURE) {
        Some(Format::Jpeg)
    } else {
        None
    }
}

fn has_heif_brand(header: &[u8]) -> bool {
    let Some((size, rest)) = header.split_first_chunk::<4>() else {
        return false;
    };
    let Some((kind, rest)) = rest.split_first_chunk::<4>() else {
        return false;
    };
    if kind != b"ftyp" {
        return false;
    }
    let (box_size, header_size, brands) = if *size == [0, 0, 0, 1] {
        let Some((large_size, brands)) = rest.split_first_chunk::<8>() else {
            return false;
        };
        (u64::from_be_bytes(*large_size), 16, brands)
    } else {
        (u64::from(u32::from_be_bytes(*size)), 8, rest)
    };
    let length = usize::try_from(box_size.saturating_sub(header_size))
        .unwrap_or(usize::MAX)
        .min(brands.len());
    brands[..length]
        .as_chunks::<4>()
        .0
        .iter()
        .enumerate()
        .any(|(index, brand)| index != 1 && matches!(brand, b"heic" | b"heix" | b"mif1"))
}

fn decode_format<R: BufRead + Seek>(
    format: Option<Format>,
    reader: R,
    input: ImageInput<'_>,
    options: BoundedDecodeOptions,
    reusable: Vec<u8>,
) -> ImageResult<BoundedDecodedImage> {
    match format {
        Some(Format::Png) => {
            drop(reusable);
            crate::png::decode(reader, options)
        }
        Some(Format::Heif) => {
            drop(reusable);
            crate::heif::decode(input, options)
        }
        Some(Format::Jpeg) => crate::jpeg::decode(input, options, reusable),
        None => Err(ImageError::Decode(
            "unsupported format for bounded decoding: only PNG, HEIC and JPEG are supported".into(),
        )),
    }
}

pub(crate) fn output_buffer(mut reusable: Vec<u8>, length: usize) -> Vec<u8> {
    if (length..=2 * length).contains(&reusable.capacity()) {
        reusable.resize(length, 0);
        return reusable;
    }
    drop(reusable);
    vec![0; length]
}

pub(crate) fn target_dimensions(source: &Dimensions, max_side: u32) -> Dimensions {
    let longest = source.width.max(source.height);
    if longest <= max_side {
        return source.clone();
    }
    let scale = |side| ((u64::from(side) * u64::from(max_side)) / u64::from(longest)).max(1) as u32;
    Dimensions {
        width: scale(source.width),
        height: scale(source.height),
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct Placement {
    transpose: bool,
    reverse_rows: bool,
    reverse_columns: bool,
}

impl Placement {
    pub(crate) fn new(orientation: Orientation) -> Self {
        let (transpose, reverse_rows, reverse_columns) = match orientation {
            Orientation::NoTransforms => (false, false, false),
            Orientation::FlipHorizontal => (false, false, true),
            Orientation::FlipVertical => (false, true, false),
            Orientation::Rotate180 => (false, true, true),
            Orientation::Rotate90 => (true, false, true),
            Orientation::Rotate270 => (true, true, false),
            Orientation::Rotate90FlipH => (true, false, false),
            Orientation::Rotate270FlipH => (true, true, true),
        };
        Self {
            transpose,
            reverse_rows,
            reverse_columns,
        }
    }

    pub(crate) fn transposes(self) -> bool {
        self.transpose
    }

    pub(crate) fn flip(self, rgb: &mut [u8], width: usize, height: usize) {
        let pixels = rgb.as_chunks_mut::<3>().0;
        match (self.reverse_rows, self.reverse_columns) {
            (false, false) => {}
            (true, true) => pixels.reverse(),
            (false, true) => {
                for row in pixels.chunks_exact_mut(width) {
                    row.reverse();
                }
            }
            (true, false) => {
                let (top, bottom) = pixels.split_at_mut(height / 2 * width);
                for (upper, lower) in top
                    .chunks_exact_mut(width)
                    .zip(bottom.rchunks_exact_mut(width))
                {
                    upper.swap_with_slice(lower);
                }
            }
        }
    }

    pub(crate) fn image(
        self,
        rgb: Vec<u8>,
        source: &Dimensions,
        target: &Dimensions,
    ) -> BoundedDecodedImage {
        BoundedDecodedImage {
            image: DecodedImage {
                dimensions: self.oriented(target),
                rgb,
            },
            original_dimensions: self.oriented(source),
        }
    }

    fn oriented(self, dimensions: &Dimensions) -> Dimensions {
        if self.transpose {
            Dimensions {
                width: dimensions.height,
                height: dimensions.width,
            }
        } else {
            dimensions.clone()
        }
    }

    fn reverses_source_rows(self) -> bool {
        if self.transpose {
            self.reverse_columns
        } else {
            self.reverse_rows
        }
    }
}

pub(crate) struct OrientedOutput<'a> {
    lines: Vec<&'a mut [[u8; 3]]>,
    width: usize,
    placement: Placement,
}

impl<'a> OrientedOutput<'a> {
    pub(crate) fn new(rgb: &'a mut [u8], dimensions: &Dimensions, placement: Placement) -> Self {
        let line_length = if placement.transpose {
            dimensions.height
        } else {
            dimensions.width
        };
        Self {
            lines: rgb
                .as_chunks_mut::<3>()
                .0
                .chunks_exact_mut(line_length as usize)
                .collect(),
            width: dimensions.width as usize,
            placement,
        }
    }

    pub(crate) fn take(&mut self, rows: usize) -> OrientedRows<'a> {
        let from_end = self.placement.reverses_source_rows();
        let lines = if self.placement.transpose {
            self.lines
                .iter_mut()
                .map(|line| {
                    let remaining = mem::take(line);
                    let split = if from_end {
                        remaining.len() - rows
                    } else {
                        rows
                    };
                    let (front, back) = remaining.split_at_mut(split);
                    if from_end {
                        *line = front;
                        back
                    } else {
                        *line = back;
                        front
                    }
                })
                .collect()
        } else if from_end {
            self.lines.split_off(self.lines.len() - rows)
        } else {
            self.lines.drain(..rows).collect()
        };
        OrientedRows {
            lines,
            rows,
            width: self.width,
            placement: self.placement,
        }
    }
}

pub(crate) struct OrientedRows<'a> {
    lines: Vec<&'a mut [[u8; 3]]>,
    rows: usize,
    width: usize,
    placement: Placement,
}

impl OrientedRows<'_> {
    pub(crate) fn transposes(&self) -> bool {
        self.placement.transpose
    }

    pub(crate) fn write(&mut self, first_row: usize, rgb: &[u8]) {
        let pixels = rgb.as_chunks::<3>().0;
        let rows = self.rows;
        let reverse = self.placement.reverses_source_rows();
        let local = |row: usize| if reverse { rows - 1 - row } else { row };
        if !self.placement.transpose {
            for (row, source) in pixels.chunks_exact(self.width).enumerate() {
                let line = &mut self.lines[local(first_row + row)];
                if self.placement.reverse_columns {
                    for (target, pixel) in line.iter_mut().rev().zip(source) {
                        *target = *pixel;
                    }
                } else {
                    line.copy_from_slice(source);
                }
            }
            return;
        }
        let width = self.width;
        let count = pixels.len() / width;
        for start in (0..width).step_by(TRANSPOSE_TILE) {
            let end = (start + TRANSPOSE_TILE).min(width);
            let lines = if self.placement.reverse_rows {
                &mut self.lines[width - end..width - start]
            } else {
                &mut self.lines[start..end]
            };
            for row in 0..count {
                let target = local(first_row + row);
                let source = &pixels[row * width + start..row * width + end];
                if self.placement.reverse_rows {
                    for (line, pixel) in lines.iter_mut().rev().zip(source) {
                        line[target] = *pixel;
                    }
                } else {
                    for (line, pixel) in lines.iter_mut().zip(source) {
                        line[target] = *pixel;
                    }
                }
            }
        }
    }
}

pub(crate) fn oriented_output(
    mut rgb: Vec<u8>,
    source: Dimensions,
    target: Dimensions,
    orientation: Orientation,
) -> ImageResult<BoundedDecodedImage> {
    if rgb.len() as u64 != u64::from(target.width) * u64::from(target.height) * 3 {
        return Err(ImageError::Postprocess(
            "invalid bounded image buffer".into(),
        ));
    }
    let placement = Placement::new(orientation);
    let (width, height) = (target.width as usize, target.height as usize);
    if placement.transpose {
        let rgb = transposed(
            rgb.as_chunks::<3>().0,
            width,
            height,
            placement.reverse_columns,
            placement.reverse_rows,
        );
        return Ok(placement.image(rgb, &source, &target));
    }
    placement.flip(&mut rgb, width, height);
    Ok(placement.image(rgb, &source, &target))
}

fn transposed(
    pixels: &[[u8; 3]],
    width: usize,
    height: usize,
    mirror_columns: bool,
    mirror_rows: bool,
) -> Vec<u8> {
    let mut output = vec![[0; 3]; pixels.len()];
    for tile_y in (0..height).step_by(TRANSPOSE_TILE) {
        let tile_rows = tile_y..(tile_y + TRANSPOSE_TILE).min(height);
        for tile_x in (0..width).step_by(TRANSPOSE_TILE) {
            for x in tile_x..(tile_x + TRANSPOSE_TILE).min(width) {
                let output_y = if mirror_rows { width - 1 - x } else { x };
                let output_row = &mut output[output_y * height..(output_y + 1) * height];
                for y in tile_rows.clone() {
                    let output_x = if mirror_columns { height - 1 - y } else { y };
                    output_row[output_x] = pixels[y * width + x];
                }
            }
        }
    }
    output.into_flattened()
}

pub(crate) fn too_large() -> ImageError {
    image::ImageError::Limits(image::error::LimitError::from_kind(
        image::error::LimitErrorKind::InsufficientMemory,
    ))
    .into()
}

#[cfg(test)]
pub(crate) mod tests {
    use std::path::{Path, PathBuf};

    use super::*;
    use crate::image_compression::{EncodedImageFormat, encode_rgb};

    pub(crate) fn options(max_side: u32) -> BoundedDecodeOptions {
        BoundedDecodeOptions {
            max_side,
            ..BoundedDecodeOptions::default()
        }
    }

    pub(crate) fn fixtures_dir() -> Option<PathBuf> {
        if let Some(path) = std::env::var_os("ENTE_TEST_FIXTURES_DIR") {
            return Some(PathBuf::from(path));
        }
        let manifest_dir = Path::new(env!("CARGO_MANIFEST_DIR"));
        let repo_root = manifest_dir.parent()?.parent()?.parent()?;
        Some(repo_root.parent()?.join("test-fixtures"))
    }

    fn encode(format: EncodedImageFormat) -> Vec<u8> {
        encode_rgb(&[100; 12 * 8 * 3], 12, 8, format).unwrap()
    }

    #[test]
    fn rejects_max_side_outside_supported_range() {
        let png = encode(EncodedImageFormat::Png);
        assert!(decode_bounded(ImageInput::Bytes(&png), options(MAX_SIDE)).is_ok());
        for max_side in [0, MAX_SIDE + 1] {
            assert!(matches!(
                decode_bounded(ImageInput::Bytes(&png), options(max_side)),
                Err(ImageError::Postprocess(_))
            ));
        }
    }

    #[test]
    fn rejects_unsupported_formats_from_bytes_and_paths() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("image.png");
        for bytes in [
            &b"GIF89a\x01\0\x01\0\0\0\0;"[..],
            b"\0\0\0\x14ftypisom\0\0\0\0isom",
            b"\0\0\0\x10ftypisomheic",
            b"not an image",
            b"",
        ] {
            std::fs::write(&path, bytes).unwrap();
            for input in [
                ImageInput::Bytes(bytes),
                ImageInput::Path(path.to_str().unwrap()),
            ] {
                assert!(matches!(
                    decode_bounded(input, options(MAX_SIDE)),
                    Err(ImageError::Decode(message)) if message.contains("unsupported format")
                ));
            }
        }
    }

    #[test]
    fn orientations_match_the_image_crate() {
        for (width, height) in [(1, 1), (1, 7), (7, 1), (2, 3), (31, 33), (64, 32), (70, 45)] {
            let rgb = (0..width * height * 3)
                .map(|i| (i * 7 % 251) as u8)
                .collect::<Vec<_>>();
            let dimensions = Dimensions { width, height };
            for exif in 1..=8 {
                let orientation = Orientation::from_exif(exif).unwrap();
                let mut expected = image::DynamicImage::ImageRgb8(
                    image::RgbImage::from_raw(width, height, rgb.clone()).unwrap(),
                );
                expected.apply_orientation(orientation);
                let decoded = oriented_output(
                    rgb.clone(),
                    dimensions.clone(),
                    dimensions.clone(),
                    orientation,
                )
                .unwrap();
                let label = format!("{width}x{height} orientation {exif}");
                assert_eq!(
                    decoded.image.dimensions,
                    Dimensions {
                        width: expected.width(),
                        height: expected.height()
                    },
                    "{label}"
                );
                assert_eq!(
                    decoded.original_dimensions, decoded.image.dimensions,
                    "{label}"
                );
                assert_eq!(
                    decoded.image.rgb,
                    expected.into_rgb8().into_raw(),
                    "{label}"
                );
            }
        }
    }

    #[test]
    fn heif_brands_route_to_the_heif_decoder() {
        for bytes in [
            &b"\0\0\0\x18ftypheic\0\0\0\0mif1heic"[..],
            b"\0\0\0\x18ftypmiaf\0\0\0\0mif1heic",
            b"\0\0\0\x01ftyp\0\0\0\0\0\0\0\x18heic\0\0\0\0",
        ] {
            assert!(matches!(
                decode_bounded(ImageInput::Bytes(bytes), options(MAX_SIDE)),
                Err(ImageError::Decode(message)) if !message.contains("unsupported format")
            ));
        }
    }
}
