use std::{
    ops::Range,
    sync::{
        Mutex,
        atomic::{AtomicBool, Ordering},
    },
};

use rayon::iter::{IntoParallelIterator, ParallelIterator};
use zune_jpeg::{
    JpegDecoder,
    zune_core::{bytestream::ZCursor, colorspace::ColorSpace},
};

use super::{
    DECODER_BYTES, DECODER_BYTES_PER_COLUMN, END_OF_IMAGE, HEADER_PARSING_BYTES, METADATA_COPIES,
    START_OF_IMAGE, ScanHeader, decoder_options, ended_early, jpeg_error, rows_rgb, stream_rows,
};
use crate::{
    Dimensions, ImageResult, bounded::too_large, color_management::IccConverter,
    memory_budget::MemoryBudget,
};

const MAX_WORKERS: usize = 4;
const BANDS_PER_WORKER: usize = 2;
const MIN_BAND_PIXELS: u64 = 256 * 1024;
const PIXELS_PER_SCAN_BYTE: u64 = 8;
const MIN_BANDED_WORK: u64 = 16 * 1024 * 1024;

pub(super) fn decode(
    bytes: &[u8],
    scan: &ScanHeader,
    source: &Dimensions,
    color: ColorSpace,
    profile: Option<&[u8]>,
    spare_bytes: u64,
) -> Option<Vec<u8>> {
    let pixels = u64::from(source.width) * u64::from(source.height);
    if !worth_banding(
        pixels,
        bytes.len().saturating_sub(scan.end + END_OF_IMAGE.len()),
    ) {
        return None;
    }
    let layout = RestartLayout::find(bytes, scan, source)?;
    let bands =
        layout.bands((MAX_WORKERS * BANDS_PER_WORKER).min((pixels / MIN_BAND_PIXELS) as usize));
    let affordable = spare_bytes / layout.worker_bytes(&bands, profile.map_or(0, <[u8]>::len));
    let workers = MAX_WORKERS
        .min(bands.len())
        .min(usize::try_from(affordable).unwrap_or(usize::MAX));
    if workers < 2 {
        return None;
    }
    let workers = workers.min(MemoryBudget::suspend(rayon::current_num_threads));
    if workers < 2 {
        return None;
    }
    decode_bands(&layout, &bands, workers, color, profile)
}

fn worth_banding(pixels: u64, scan_bytes: usize) -> bool {
    pixels + PIXELS_PER_SCAN_BYTE * scan_bytes as u64 >= MIN_BANDED_WORK
}

fn decode_bands(
    layout: &RestartLayout<'_>,
    bands: &[Band],
    workers: usize,
    color: ColorSpace,
    profile: Option<&[u8]>,
) -> Option<Vec<u8>> {
    let row_bytes = layout.width as usize * 3;
    let mut rgb = Vec::new();
    rgb.try_reserve_exact(row_bytes * layout.height as usize)
        .ok()?;
    rgb.resize(row_bytes * layout.height as usize, 0);
    let mut queue = Vec::with_capacity(bands.len());
    let mut rest = rgb.as_mut_slice();
    for band in bands {
        let (rows, tail) = rest.split_at_mut(band.rows.len() * row_bytes);
        queue.push((band, rows));
        rest = tail;
    }
    queue.reverse();
    let queue = Mutex::new(queue);
    let failed = AtomicBool::new(false);
    let work = || {
        while let Some((band, rows)) = queue.lock().ok().and_then(|mut pending| pending.pop()) {
            if decode_band(layout, band, color, profile, rows).is_err() {
                failed.store(true, Ordering::Relaxed);
                if let Ok(mut pending) = queue.lock() {
                    pending.clear();
                }
            }
        }
    };
    MemoryBudget::with_current(|budget| {
        MemoryBudget::suspend(|| {
            (0..workers)
                .into_par_iter()
                .for_each(|_| budget.map_or_else(work, |budget| budget.enter(work)));
        });
    });
    (!failed.load(Ordering::Relaxed)).then_some(rgb)
}

fn decode_band(
    layout: &RestartLayout<'_>,
    band: &Band,
    color: ColorSpace,
    profile: Option<&[u8]>,
    output: &mut [u8],
) -> ImageResult<()> {
    let jpeg = layout.band_jpeg(band)?;
    let mut decoder =
        JpegDecoder::new_with_options(ZCursor::new(jpeg.as_slice()), decoder_options());
    decoder.decode_headers().map_err(jpeg_error)?;
    decoder.set_options(decoder.options().jpeg_set_out_colorspace(color));
    let mut converter = IccConverter::new(profile);
    let width = layout.width;
    let row_bytes = width as usize * 3;
    let decoded_row_bytes = width as usize * color.num_components();
    let skip = band.rows.start - layout.top(band.intervals.start);
    let kept = skip..skip + band.rows.len() as u32;
    let mut session = decoder.scanline_output();
    let decoded = stream_rows(&mut session, decoded_row_bytes, |y, rows| {
        let count = (rows.len() / decoded_row_bytes) as u32;
        let first = y.max(kept.start);
        let last = (y + count).min(kept.end);
        if first < last {
            let rgb = rows_rgb(
                &mut rows[(first - y) as usize * decoded_row_bytes
                    ..(last - y) as usize * decoded_row_bytes],
                width,
                color,
                &mut converter,
            )?;
            output[(first - kept.start) as usize * row_bytes
                ..(last - kept.start) as usize * row_bytes]
                .copy_from_slice(&rgb);
        }
        Ok(())
    })?;
    if decoded != layout.top(band.intervals.end) - layout.top(band.intervals.start) {
        return Err(ended_early());
    }
    session.finish().map_err(jpeg_error)?;
    Ok(())
}

struct Band {
    intervals: Range<usize>,
    rows: Range<u32>,
}

struct RestartLayout<'a> {
    bytes: &'a [u8],
    header: Vec<u8>,
    height_offset: usize,
    width: u32,
    height: u32,
    interval_rows: u32,
    data: Range<usize>,
    restarts: Vec<usize>,
    vertically_subsampled: bool,
}

impl<'a> RestartLayout<'a> {
    fn find(bytes: &'a [u8], scan: &ScanHeader, source: &Dimensions) -> Option<Self> {
        let mut header = START_OF_IMAGE.to_vec();
        let mut frame = None;
        let mut restart_interval = 0;
        let mut offset = START_OF_IMAGE.len();
        while offset < scan.end {
            let marker = offset + bytes.get(offset..)?.iter().position(|&byte| byte != 0xff)?;
            let length = usize::from(u16::from_be_bytes([
                *bytes.get(marker + 1)?,
                *bytes.get(marker + 2)?,
            ]));
            let end = marker + 1 + length;
            let fields = bytes.get(marker + 3..end)?;
            match bytes[marker] {
                0xc0 => {
                    frame = Some((header.len() + marker + 4 - offset, fields));
                    header.extend_from_slice(&bytes[offset..end]);
                }
                0xdd => {
                    restart_interval = u16::from_be_bytes([*fields.first()?, *fields.get(1)?]);
                    header.extend_from_slice(&bytes[offset..end]);
                }
                0xe1..=0xed | 0xef | 0xfe => {}
                _ => header.extend_from_slice(&bytes[offset..end]),
            }
            offset = end;
        }
        let (height_offset, fields) = frame?;
        let components = usize::from(*fields.get(5)?);
        let factors = (0..components)
            .map(|index| {
                fields
                    .get(7 + 3 * index)
                    .map(|factor| (factor >> 4, factor & 15))
            })
            .collect::<Option<Vec<_>>>()?;
        let horizontal = u32::from(factors.iter().map(|factor| factor.0).max()?);
        let vertical = factors.iter().map(|factor| factor.1).max()?;
        if factors.iter().any(|&(horizontal_factor, vertical_factor)| {
            horizontal_factor == 0 || vertical_factor == 0 || vertical % vertical_factor != 0
        }) {
            return None;
        }
        let (mcu_width, mcu_height) = if components == 1 {
            (8, 8)
        } else {
            (8 * horizontal, 8 * u32::from(vertical))
        };
        let mcu_columns = source.width.div_ceil(mcu_width);
        if mcu_columns == 0 || u32::from(restart_interval) != mcu_columns {
            return None;
        }
        let interval_rows = mcu_height;
        let intervals = source.height.div_ceil(interval_rows) as usize;
        let data = scan.end..bytes.len().checked_sub(END_OF_IMAGE.len())?;
        let restarts = restart_markers(&bytes[data.clone()], data.start, intervals - 1);
        if restarts.len() + 1 < intervals {
            return None;
        }
        Some(Self {
            bytes,
            header,
            height_offset,
            width: source.width,
            height: source.height,
            interval_rows,
            data,
            restarts,
            vertically_subsampled: components > 1
                && factors.iter().any(|factor| factor.1 < vertical),
        })
    }

    fn intervals(&self) -> usize {
        self.restarts.len() + 1
    }

    fn top(&self, interval: usize) -> u32 {
        (interval as u64 * u64::from(self.interval_rows)).min(u64::from(self.height)) as u32
    }

    fn bands(&self, count: usize) -> Vec<Band> {
        let intervals = self.intervals();
        let count = count.min(intervals);
        let first_owned_row = |interval: usize| {
            let top = self.top(interval);
            if self.vertically_subsampled && interval > 0 && interval < intervals {
                top - 1
            } else {
                top
            }
        };
        (0..count)
            .map(|index| {
                let first = intervals * index / count;
                let last = intervals * (index + 1) / count;
                let decoded_first = if self.vertically_subsampled {
                    first.saturating_sub(1)
                } else {
                    first
                };
                Band {
                    intervals: decoded_first..last,
                    rows: first_owned_row(first)..first_owned_row(last),
                }
            })
            .collect()
    }

    fn scan_data(&self, intervals: &Range<usize>) -> &'a [u8] {
        let start = match intervals.start {
            0 => self.data.start,
            interval => self.restarts[interval - 1] + 2,
        };
        let end = if intervals.end == self.intervals() {
            self.data.end
        } else {
            self.restarts[intervals.end - 1] + 2
        };
        &self.bytes[start..end]
    }

    fn band_jpeg(&self, band: &Band) -> ImageResult<Vec<u8>> {
        let data = self.scan_data(&band.intervals);
        let height = self.top(band.intervals.end) - self.top(band.intervals.start);
        let mut jpeg = Vec::new();
        jpeg.try_reserve_exact(self.header.len() + data.len() + END_OF_IMAGE.len())
            .map_err(|_| too_large())?;
        jpeg.extend_from_slice(&self.header);
        jpeg[self.height_offset..self.height_offset + 2]
            .copy_from_slice(&(height as u16).to_be_bytes());
        jpeg.extend_from_slice(data);
        jpeg.extend_from_slice(END_OF_IMAGE);
        Ok(jpeg)
    }

    fn worker_bytes(&self, bands: &[Band], profile_bytes: usize) -> u64 {
        let largest_band = bands
            .iter()
            .map(|band| self.scan_data(&band.intervals).len())
            .max()
            .unwrap_or_default() as u64;
        let header = self.header.len() as u64;
        HEADER_PARSING_BYTES
            + METADATA_COPIES * (header + profile_bytes as u64)
            + DECODER_BYTES
            + u64::from(self.width) * DECODER_BYTES_PER_COLUMN
            + header
            + largest_band
            + END_OF_IMAGE.len() as u64
    }
}

fn restart_markers(data: &[u8], offset: usize, limit: usize) -> Vec<usize> {
    let mut markers = Vec::with_capacity(limit);
    let mut position = 0;
    while markers.len() < limit
        && let Some(found) = data
            .get(position..)
            .and_then(|rest| rest.iter().position(|&byte| byte == 0xff))
    {
        let marker = position + found;
        if matches!(data.get(marker + 1), Some(0xd0..=0xd7)) {
            markers.push(offset + marker);
        }
        position = marker + 1;
    }
    markers
}

#[cfg(test)]
mod tests {
    use jpeg_encoder::{ColorType, Encoder, SamplingFactor};

    use super::*;
    use crate::{
        BoundedDecodeOptions, ImageInput,
        color_management::tests::profile_with_tag,
        decode::decode_image_from_bytes,
        decode_bounded,
        jpeg::{
            first_scan,
            tests::{eight_bit_lookup_table_profile, tag},
        },
    };

    const LARGE: (u16, u16) = (2048, 1536);

    fn pixels(width: u16, height: u16, channels: usize) -> Vec<u8> {
        (0..usize::from(width) * usize::from(height) * channels)
            .map(|i| ((i * 37 + i / 97 * 11) % 256) as u8)
            .collect()
    }

    fn restart_jpeg(
        width: u16,
        height: u16,
        color: ColorType,
        sampling: SamplingFactor,
        rows_per_interval: u16,
        configure: impl FnOnce(&mut Encoder<&mut Vec<u8>>),
    ) -> Vec<u8> {
        let mcu_width = match (color, sampling) {
            (ColorType::Luma, _) | (_, SamplingFactor::F_1_1 | SamplingFactor::F_1_2) => 8,
            _ => 16,
        };
        let channels = match color {
            ColorType::Luma => 1,
            ColorType::Cmyk | ColorType::CmykAsYcck => 4,
            _ => 3,
        };
        let mut bytes = Vec::new();
        let mut encoder = Encoder::new(&mut bytes, 90);
        encoder.set_sampling_factor(sampling);
        encoder.set_restart_interval(width.div_ceil(mcu_width) * rows_per_interval);
        configure(&mut encoder);
        encoder
            .encode(&pixels(width, height, channels), width, height, color)
            .unwrap();
        bytes
    }

    fn large_restart_jpeg(configure: impl FnOnce(&mut Encoder<&mut Vec<u8>>)) -> Vec<u8> {
        let bytes = restart_jpeg(
            LARGE.0,
            LARGE.1,
            ColorType::Rgb,
            SamplingFactor::F_2_2,
            1,
            configure,
        );
        let scan_bytes = bytes.len() - first_scan(&bytes).unwrap().end - END_OF_IMAGE.len();
        assert!(worth_banding(
            u64::from(LARGE.0) * u64::from(LARGE.1),
            scan_bytes
        ));
        bytes
    }

    fn dimensions(width: u16, height: u16) -> Dimensions {
        Dimensions {
            width: u32::from(width),
            height: u32::from(height),
        }
    }

    fn layout<'a>(bytes: &'a [u8], width: u16, height: u16) -> Option<RestartLayout<'a>> {
        RestartLayout::find(
            bytes,
            &first_scan(bytes).unwrap(),
            &dimensions(width, height),
        )
    }

    fn sequential(
        bytes: &[u8],
        width: u16,
        color: ColorSpace,
        profile: Option<&[u8]>,
    ) -> ImageResult<Vec<u8>> {
        let mut decoder = JpegDecoder::new_with_options(ZCursor::new(bytes), decoder_options());
        decoder.decode_headers().map_err(jpeg_error)?;
        let height = decoder.info().map_or(0, |info| u32::from(info.height));
        decoder.set_options(decoder.options().jpeg_set_out_colorspace(color));
        let mut converter = IccConverter::new(profile);
        let mut rgb = Vec::new();
        let mut session = decoder.scanline_output();
        let rows = stream_rows(
            &mut session,
            usize::from(width) * color.num_components(),
            |_, rows| {
                rgb.extend_from_slice(&rows_rgb(rows, u32::from(width), color, &mut converter)?);
                Ok(())
            },
        )?;
        if rows != height {
            return Err(ended_early());
        }
        session.finish().map_err(jpeg_error)?;
        Ok(rgb)
    }

    fn in_threads<T: Send>(threads: usize, work: impl FnOnce() -> T + Send) -> T {
        rayon::ThreadPoolBuilder::new()
            .num_threads(threads)
            .build()
            .unwrap()
            .install(work)
    }

    fn in_four_threads<T: Send>(work: impl FnOnce() -> T + Send) -> T {
        in_threads(4, work)
    }

    fn restart_marker_positions(bytes: &[u8]) -> Vec<usize> {
        let scan = first_scan(bytes).unwrap().end;
        restart_markers(
            &bytes[scan..bytes.len() - END_OF_IMAGE.len()],
            scan,
            bytes.len() / 2,
        )
    }

    #[test]
    fn bands_match_the_sequential_decode() {
        let samplings = [
            SamplingFactor::F_1_1,
            SamplingFactor::F_2_1,
            SamplingFactor::F_1_2,
            SamplingFactor::F_2_2,
        ];
        for (width, height) in [(13, 17), (37, 53), (70, 41), (129, 250), (250, 129)] {
            let mut files = Vec::new();
            for sampling in samplings {
                files.push((
                    format!("{width}x{height} {sampling:?}"),
                    ColorSpace::RGB,
                    restart_jpeg(width, height, ColorType::Rgb, sampling, 1, |_| {}),
                ));
            }
            for (label, color, sampling) in [
                ("CMYK", ColorType::Cmyk, SamplingFactor::F_1_1),
                ("YCCK", ColorType::CmykAsYcck, SamplingFactor::F_2_2),
            ] {
                files.push((
                    format!("{width}x{height} {label}"),
                    ColorSpace::RGB,
                    restart_jpeg(width, height, color, sampling, 1, |_| {}),
                ));
            }
            files.push((
                format!("{width}x{height} grayscale"),
                ColorSpace::Luma,
                restart_jpeg(
                    width,
                    height,
                    ColorType::Luma,
                    SamplingFactor::F_1_1,
                    1,
                    |_| {},
                ),
            ));
            for (label, color, bytes) in files {
                let expected = sequential(&bytes, width, color, None).unwrap();
                assert_eq!(
                    expected,
                    decode_image_from_bytes(&bytes).unwrap().rgb,
                    "{label}"
                );
                let layout = layout(&bytes, width, height).unwrap();
                let intervals = layout.intervals();
                for count in (2..=intervals.min(7)).chain([intervals]) {
                    let bands = layout.bands(count);
                    for workers in [2, 4] {
                        assert_eq!(
                            decode_bands(&layout, &bands, workers, color, None),
                            Some(expected.clone()),
                            "{label}, {count} bands, {workers} workers"
                        );
                    }
                }
            }
        }
    }

    #[test]
    fn damaged_scans_match_the_sequential_decode() {
        let (width, height) = (640, 480);
        let bytes = restart_jpeg(
            width,
            height,
            ColorType::Rgb,
            SamplingFactor::F_2_2,
            1,
            |_| {},
        );
        let markers = restart_marker_positions(&bytes);
        let scan_end = first_scan(&bytes).unwrap().end;
        let data_end = bytes.len() - END_OF_IMAGE.len();
        let last_interval = markers[markers.len() - 1] + 2;
        let mut cases = Vec::new();
        for percent in [10, 50, 90] {
            let mut truncated =
                bytes[..last_interval + (data_end - last_interval) * percent / 100].to_vec();
            truncated.extend_from_slice(END_OF_IMAGE);
            cases.push((format!("cut {percent}% into the last interval"), truncated));
        }
        for start in [scan_end + 40, markers[markers.len() / 2] + 40] {
            let mut garbled = bytes.clone();
            for byte in &mut garbled[start..start + 24] {
                *byte = byte.wrapping_mul(7).wrapping_add(3) & 0xfe;
            }
            cases.push((format!("garbled at {start}"), garbled));
        }
        for removed in [1, markers.len() / 2, markers.len() - 1] {
            let mut shifted = bytes.clone();
            shifted.drain(markers[removed]..markers[removed] + 2);
            let end = shifted.len() - END_OF_IMAGE.len();
            shifted.splice(end..end, [0xff, 0xd0 + (markers.len() % 8) as u8]);
            cases.push((format!("marker {removed} moved to the end"), shifted));
        }
        for (label, case) in cases {
            let expected = sequential(&case, width, ColorSpace::RGB, None).ok();
            let layout = layout(&case, width, height).unwrap();
            for count in [2, 5, layout.intervals()] {
                let bands = layout.bands(count);
                assert_eq!(
                    decode_bands(&layout, &bands, 4, ColorSpace::RGB, None),
                    expected,
                    "{label}, {count} bands"
                );
            }
        }
    }

    #[test]
    fn large_restart_jpegs_are_decoded_in_bands() {
        let profile = moxcms::ColorProfile::new_display_p3().encode().unwrap();
        let mut exif = b"Exif\0\0II\x2a\0\x08\0\0\0\x01\0\x12\x01\x03\0\x01\0\0\0".to_vec();
        exif.extend_from_slice(&[6, 0, 0, 0, 0, 0, 0, 0]);
        let bytes = large_restart_jpeg(|encoder| {
            encoder.add_icc_profile(&profile).unwrap();
            encoder.add_app_segment(1, exif).unwrap();
        });
        let scan = first_scan(&bytes).unwrap();
        in_four_threads(|| {
            assert!(
                decode(
                    &bytes,
                    &scan,
                    &dimensions(LARGE.0, LARGE.1),
                    ColorSpace::RGB,
                    Some(&profile),
                    u64::MAX
                )
                .is_some()
            );
            let full = decode_image_from_bytes(&bytes).unwrap();
            let bounded =
                decode_bounded(ImageInput::Bytes(&bytes), BoundedDecodeOptions::default()).unwrap();
            assert_eq!(bounded.image.dimensions, full.dimensions);
            assert_eq!(bounded.image.rgb, full.rgb);
        });
    }

    #[test]
    fn cheap_restart_jpegs_are_decoded_in_one_pass() {
        let (width, height) = LARGE;
        let mut bytes = Vec::new();
        let mut encoder = Encoder::new(&mut bytes, 90);
        encoder.set_sampling_factor(SamplingFactor::F_2_2);
        encoder.set_restart_interval(width.div_ceil(16));
        encoder
            .encode(
                &vec![128; usize::from(width) * usize::from(height) * 3],
                width,
                height,
                ColorType::Rgb,
            )
            .unwrap();
        let scan = first_scan(&bytes).unwrap();
        assert!(layout(&bytes, width, height).is_some());
        let decoded = in_four_threads(|| {
            decode(
                &bytes,
                &scan,
                &dimensions(width, height),
                ColorSpace::RGB,
                None,
                u64::MAX,
            )
        });
        assert!(decoded.is_none());
    }

    #[test]
    fn work_threshold_counts_pixels_and_scan_bytes() {
        let scan_bytes = (MIN_BANDED_WORK / PIXELS_PER_SCAN_BYTE) as usize;
        assert!(worth_banding(MIN_BANDED_WORK, 0));
        assert!(!worth_banding(MIN_BANDED_WORK - 1, 0));
        assert!(worth_banding(0, scan_bytes));
        assert!(!worth_banding(PIXELS_PER_SCAN_BYTE - 1, scan_bytes - 1));
    }

    #[test]
    fn restarts_that_do_not_split_rows_are_decoded_in_one_pass() {
        let plain = restart_jpeg(
            64,
            64,
            ColorType::Rgb,
            SamplingFactor::F_2_2,
            1,
            |encoder| {
                encoder.set_restart_interval(0);
            },
        );
        let partial_rows = restart_jpeg(
            64,
            64,
            ColorType::Rgb,
            SamplingFactor::F_2_2,
            1,
            |encoder| {
                encoder.set_restart_interval(5);
            },
        );
        let two_rows = restart_jpeg(64, 64, ColorType::Rgb, SamplingFactor::F_2_2, 2, |_| {});
        let rows = restart_jpeg(64, 64, ColorType::Rgb, SamplingFactor::F_2_2, 1, |_| {});
        let marker = restart_marker_positions(&rows)[0];
        let mut missing_marker = rows.clone();
        missing_marker.drain(marker..marker + 2);
        let sof = rows
            .windows(2)
            .position(|pair| pair == [0xff, 0xc0])
            .unwrap();
        let mut extended = rows.clone();
        extended[sof + 1] = 0xc1;
        assert!(layout(&rows, 64, 64).is_some());
        for bytes in [plain, partial_rows, two_rows, missing_marker, extended] {
            assert!(layout(&bytes, 64, 64).is_none());
        }
    }

    #[test]
    fn surplus_restart_markers_are_not_collected() {
        let (width, height) = (256, 192);
        let mut bytes = restart_jpeg(
            width,
            height,
            ColorType::Rgb,
            SamplingFactor::F_2_2,
            1,
            |_| {},
        );
        let end = bytes.len() - END_OF_IMAGE.len();
        let flood = (0..1024 * 1024).map(|index| {
            if index % 2 == 0 {
                0xff
            } else {
                0xd0 + (index / 2 % 8) as u8
            }
        });
        bytes.splice(end..end, flood);
        let budget = MemoryBudget::new(64 * 1024);
        let layout = budget.enter(|| layout(&bytes, width, height)).unwrap();
        assert!(!budget.is_exceeded());
        assert_eq!(layout.intervals(), usize::from(height.div_ceil(16)));
        let bands = layout.bands(4);
        assert_eq!(
            decode_bands(&layout, &bands, 4, ColorSpace::RGB, None),
            None
        );
    }

    #[test]
    fn failing_bands_leave_the_decode_to_the_sequential_path() {
        let bytes = restart_jpeg(256, 192, ColorType::Rgb, SamplingFactor::F_2_2, 1, |_| {});
        let mut layout = layout(&bytes, 256, 192).unwrap();
        layout.height_offset += 2;
        let bands = layout.bands(4);
        assert_eq!(
            decode_bands(&layout, &bands, 2, ColorSpace::RGB, None),
            None
        );
    }

    #[test]
    fn spare_memory_limits_band_workers() {
        let bytes = large_restart_jpeg(|_| {});
        let scan = first_scan(&bytes).unwrap();
        let source = dimensions(LARGE.0, LARGE.1);
        let layout = layout(&bytes, LARGE.0, LARGE.1).unwrap();
        let bands = layout.bands(
            (MAX_WORKERS * BANDS_PER_WORKER)
                .min((u64::from(LARGE.0) * u64::from(LARGE.1) / MIN_BAND_PIXELS) as usize),
        );
        let two_workers = 2 * layout.worker_bytes(&bands, 0);
        let decode_with =
            |spare_bytes| decode(&bytes, &scan, &source, ColorSpace::RGB, None, spare_bytes);
        in_four_threads(|| {
            assert!(decode_with(two_workers - 1).is_none());
            assert_eq!(
                decode_with(two_workers),
                Some(sequential(&bytes, LARGE.0, ColorSpace::RGB, None).unwrap())
            );
        });
    }

    #[test]
    fn band_workers_stay_within_their_allowance() {
        let bytes = restart_jpeg(1024, 768, ColorType::Rgb, SamplingFactor::F_2_2, 1, |_| {});
        let layout = layout(&bytes, 1024, 768).unwrap();
        let bands = layout.bands(3);
        let output = 1024 * 768 * 3;
        let workers = 3;
        let allowance = output + workers * (layout.worker_bytes(&bands, 0) - HEADER_PARSING_BYTES);
        let budget = MemoryBudget::new(allowance as usize);
        let decoded =
            budget.enter(|| decode_bands(&layout, &bands, workers as usize, ColorSpace::RGB, None));
        assert!(decoded.is_some());
        assert!(!budget.is_exceeded());
        let output_only = MemoryBudget::new(output as usize + 64 * 1024);
        output_only
            .enter(|| decode_bands(&layout, &bands, workers as usize, ColorSpace::RGB, None));
        assert!(output_only.is_exceeded());
    }

    #[test]
    fn band_workers_admit_their_own_profile_parse() {
        let lookup_tables = [
            *b"A2B0", *b"A2B1", *b"A2B2", *b"B2A0", *b"B2A1", *b"B2A2", *b"gamt",
        ];
        let profile = profile_with_tag(
            &lookup_tables,
            &tag(&eight_bit_lookup_table_profile(112, 0x6b), *b"A2B0"),
        );
        let (width, height) = (256, 192);
        let bytes = restart_jpeg(
            width,
            height,
            ColorType::Rgb,
            SamplingFactor::F_2_2,
            1,
            |encoder| {
                encoder.add_icc_profile(&profile).unwrap();
            },
        );
        let layout = layout(&bytes, width, height).unwrap();
        let bands = layout.bands(4);
        let workers = 2;
        let allowance = u64::from(width) * u64::from(height) * 3
            + workers * (layout.worker_bytes(&bands, profile.len()) - HEADER_PARSING_BYTES);
        let budget = MemoryBudget::new(allowance as usize);
        let decoded = budget.enter(|| {
            decode_bands(
                &layout,
                &bands,
                workers as usize,
                ColorSpace::RGB,
                Some(&profile),
            )
        });
        assert!(!budget.is_exceeded());
        assert_eq!(
            decoded,
            Some(sequential(&bytes, width, ColorSpace::RGB, Some(&profile)).unwrap())
        );
        assert_ne!(
            decoded,
            Some(sequential(&bytes, width, ColorSpace::RGB, None).unwrap())
        );
    }

    fn nine_bit_dc_jpeg(second_interval: &[u8]) -> Vec<u8> {
        let mut jpeg = START_OF_IMAGE.to_vec();
        jpeg.extend_from_slice(&[0xff, 0xdb, 0, 67, 0]);
        jpeg.extend_from_slice(&[1; 64]);
        jpeg.extend_from_slice(&[0xff, 0xc0, 0, 11, 8, 0, 32, 0, 32, 1, 1, 0x11, 0]);
        for (class, length) in [(0x00, 9), (0x10, 1)] {
            let mut counts = [0; 16];
            counts[length - 1] = 1;
            jpeg.extend_from_slice(&[0xff, 0xc4, 0, 20, class]);
            jpeg.extend_from_slice(&counts);
            jpeg.push(0);
        }
        jpeg.extend_from_slice(&[0xff, 0xdd, 0, 4, 0, 4]);
        jpeg.extend_from_slice(&[0xff, 0xda, 0, 8, 1, 1, 0, 0, 63, 0]);
        for (index, interval) in [&[0; 5][..], second_interval, &[0; 5], &[0; 5]]
            .iter()
            .enumerate()
        {
            if index > 0 {
                jpeg.extend_from_slice(&[0xff, 0xd0 + index as u8 - 1]);
            }
            jpeg.extend_from_slice(interval);
        }
        jpeg.extend_from_slice(END_OF_IMAGE);
        jpeg
    }

    #[test]
    fn bands_end_on_the_same_restart_marker_as_the_sequential_decode() {
        for second_interval in [&[0; 5][..], &[0; 2], &[0; 1]] {
            let bytes = nine_bit_dc_jpeg(second_interval);
            let layout = layout(&bytes, 32, 32).unwrap();
            assert_eq!(
                decode_bands(&layout, &layout.bands(2), 2, ColorSpace::Luma, None),
                sequential(&bytes, 32, ColorSpace::Luma, None).ok(),
                "second interval of {} bytes",
                second_interval.len()
            );
        }
        assert!(sequential(&nine_bit_dc_jpeg(&[0; 1]), 32, ColorSpace::Luma, None).is_err());
    }

    #[test]
    fn damaged_large_scans_decode_the_same_with_and_without_bands() {
        let bytes = large_restart_jpeg(|_| {});
        let markers = restart_marker_positions(&bytes);
        let middle = markers[markers.len() / 2];
        let mut truncated = bytes[..markers[markers.len() - 1] + 400].to_vec();
        truncated.extend_from_slice(END_OF_IMAGE);
        let mut shortened = bytes.clone();
        shortened.drain(middle - 3..middle);
        let mut moved = bytes.clone();
        moved.drain(middle..middle + 2);
        let end = moved.len() - END_OF_IMAGE.len();
        moved.splice(end..end, [0xff, 0xd0 + (markers.len() % 8) as u8]);
        for (label, case) in [
            ("intact", bytes),
            ("truncated", truncated),
            ("shortened", shortened),
            ("moved marker", moved),
        ] {
            let decode = || {
                decode_bounded(ImageInput::Bytes(&case), BoundedDecodeOptions::default())
                    .map(|decoded| decoded.image.rgb)
                    .map_err(|error| error.to_string())
            };
            assert_eq!(in_threads(4, decode), in_threads(1, decode), "{label}");
        }
    }
}
