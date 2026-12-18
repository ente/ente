use std::{
    collections::VecDeque,
    mem,
    ops::Range,
    sync::{
        Condvar, Mutex,
        atomic::{AtomicBool, Ordering},
    },
};

use rayon::iter::{IntoParallelIterator, ParallelIterator};
use zune_jpeg::{
    JpegDecoder,
    zune_core::{bytestream::ZCursor, colorspace::ColorSpace},
};

use super::{
    DECODER_BYTES, DECODER_BYTES_PER_COLUMN, END_OF_IMAGE, HEADER_PARSING_BYTES, MAX_STRIPE_ROWS,
    METADATA_COPIES, START_OF_IMAGE, Scan, decode_rows, decoder_options, jpeg_error,
    prescan::{BitPosition, EntropyCoding, RowStart},
    rows_rgb,
};
use crate::{
    Dimensions, ImageResult,
    bounded::{OrientedOutput, OrientedRows, Placement, output_buffer, too_large},
    color_management::IccConverter,
    memory_budget::MemoryBudget,
    resample::Downsampler,
};

const MAX_WORKERS: usize = 4;
const BANDS_PER_WORKER: usize = 2;
const PRESCANNED_BAND_SHRINK: f64 = 0.83;
const TRANSPOSED_STRIPE_ROWS: usize = 128;
const MIN_BAND_PIXELS: u64 = 256 * 1024;
const PIXELS_PER_SCAN_BYTE: u64 = 8;
const MIN_BANDED_WORK: u64 = 16 * 1024 * 1024;

#[derive(Clone, Copy)]
pub(super) struct Output<'a> {
    pub(super) dimensions: &'a Dimensions,
    pub(super) placement: Placement,
}

#[derive(Clone, Copy)]
pub(super) struct Colors<'a> {
    pub(super) space: ColorSpace,
    pub(super) profile: Option<&'a [u8]>,
}

pub(super) fn decode(
    bytes: &[u8],
    scan: &Scan,
    source: &Dimensions,
    output: Output<'_>,
    colors: Colors<'_>,
    spare_bytes: u64,
    reusable: &mut Vec<u8>,
) -> Option<Vec<u8>> {
    let target = output.dimensions;
    let pixels = u64::from(source.width) * u64::from(source.height);
    if !worth_banding(
        pixels,
        bytes
            .len()
            .saturating_sub(scan.header.end + END_OF_IMAGE.len()),
    ) {
        return None;
    }
    let threads = MemoryBudget::suspend(rayon::current_num_threads);
    if threads < 2 {
        return None;
    }
    let layout = RestartLayout::find(bytes, scan, source)?;
    let bands = layout.bands(
        (MAX_WORKERS * BANDS_PER_WORKER).min((pixels / MIN_BAND_PIXELS) as usize),
        target,
    );
    let affordable = spare_bytes / layout.worker_bytes(&bands, output, colors);
    let workers = MAX_WORKERS
        .min(bands.len())
        .min(threads)
        .min(usize::try_from(affordable).unwrap_or(usize::MAX));
    if workers < 2 {
        return None;
    }
    decode_bands(&layout, &bands, output, workers, colors, reusable)
}

fn worth_banding(pixels: u64, scan_bytes: usize) -> bool {
    pixels + PIXELS_PER_SCAN_BYTE * scan_bytes as u64 >= MIN_BANDED_WORK
}

fn decode_bands(
    layout: &RestartLayout<'_>,
    bands: &[Band],
    output: Output<'_>,
    workers: usize,
    colors: Colors<'_>,
    reusable: &mut Vec<u8>,
) -> Option<Vec<u8>> {
    let target = output.dimensions;
    let rgb = output_buffer(
        mem::take(reusable),
        target.width as usize * target.height as usize * 3,
    );
    let decoded = match &layout.boundaries {
        Boundaries::Markers(restarts) => {
            decode_marked_bands(layout, restarts, bands, output, workers, colors, rgb)
        }
        Boundaries::Prescanned(coding) => {
            decode_prescanned_bands(layout, coding, bands, output, workers, colors, rgb)
        }
    };
    match decoded {
        Ok(rgb) => Some(rgb),
        Err(rgb) => {
            *reusable = rgb;
            None
        }
    }
}

fn decode_marked_bands(
    layout: &RestartLayout<'_>,
    restarts: &[usize],
    bands: &[Band],
    output: Output<'_>,
    workers: usize,
    colors: Colors<'_>,
    mut rgb: Vec<u8>,
) -> Result<Vec<u8>, Vec<u8>> {
    let target = output.dimensions;
    let decoded = {
        let mut oriented = OrientedOutput::new(&mut rgb, target, output.placement);
        let mut regions = bands
            .iter()
            .map(|band| oriented.take(band.output.len()))
            .collect::<Vec<_>>();
        let mut queue = bands.iter().zip(regions.iter_mut()).collect::<Vec<_>>();
        queue.reverse();
        let queue = Mutex::new(queue);
        let failed = AtomicBool::new(false);
        let work = || {
            while let Some((band, region)) = queue.lock().ok().and_then(|mut pending| pending.pop())
            {
                let decoded = layout
                    .band_jpeg(restarts, band)
                    .and_then(|jpeg| decode_band(layout, band, &jpeg, target, colors, region));
                if decoded.is_err() {
                    failed.store(true, Ordering::Relaxed);
                    if let Ok(mut pending) = queue.lock() {
                        pending.clear();
                    }
                }
            }
        };
        MemoryBudget::suspend(|| (0..workers).into_par_iter().for_each(|_| work()));
        !failed.load(Ordering::Relaxed)
    };
    if decoded { Ok(rgb) } else { Err(rgb) }
}

struct Job<'a> {
    band: usize,
    region: OrientedRows<'a>,
    start: RowStart,
    end: BitPosition,
}

struct Ready<'a> {
    jobs: VecDeque<Job<'a>>,
    finished: bool,
}

fn decode_prescanned_bands(
    layout: &RestartLayout<'_>,
    coding: &EntropyCoding,
    bands: &[Band],
    output: Output<'_>,
    workers: usize,
    colors: Colors<'_>,
    mut rgb: Vec<u8>,
) -> Result<Vec<u8>, Vec<u8>> {
    let target = output.dimensions;
    let data = &layout.bytes[layout.data.clone()];
    let decoded = {
        let mut oriented = OrientedOutput::new(&mut rgb, target, output.placement);
        let mut regions = bands
            .iter()
            .map(|band| Some(oriented.take(band.output.len())))
            .collect::<Vec<_>>();
        let ready = Mutex::new(Ready {
            jobs: VecDeque::new(),
            finished: false,
        });
        let available = Condvar::new();
        let failed = AtomicBool::new(false);
        let work = || {
            while let Some(mut job) = next_job(&ready, &available) {
                if failed.load(Ordering::Relaxed) {
                    continue;
                }
                let band = &bands[job.band];
                let decoded = layout
                    .prescanned_band_jpeg(coding, band, &job.start, job.end)
                    .and_then(|jpeg| {
                        decode_band(layout, band, &jpeg, target, colors, &mut job.region)
                    });
                if decoded.is_err() {
                    failed.store(true, Ordering::Relaxed);
                }
            }
        };
        MemoryBudget::suspend(|| {
            rayon::in_place_scope(|scope| {
                for _ in 1..workers {
                    scope.spawn(|_| work());
                }
                let mut starts = Vec::with_capacity(layout.intervals() + 1);
                let mut next_band = 0;
                let scanned = coding.prescan(data, |row, start| {
                    starts.push(start);
                    while let Some(band) = bands.get(next_band)
                        && band.intervals.end <= row
                    {
                        let start = &starts[band.intervals.start];
                        let Some(region) = regions[next_band].take() else {
                            return false;
                        };
                        if !coding.can_restart(start) {
                            return false;
                        }
                        let job = Job {
                            band: next_band,
                            region,
                            start: start.clone(),
                            end: starts[band.intervals.end].position,
                        };
                        let Ok(mut state) = ready.lock() else {
                            return false;
                        };
                        state.jobs.push_back(job);
                        available.notify_one();
                        next_band += 1;
                    }
                    !failed.load(Ordering::Relaxed)
                });
                if !scanned || next_band < bands.len() {
                    failed.store(true, Ordering::Relaxed);
                }
                if let Ok(mut state) = ready.lock() {
                    state.finished = true;
                }
                available.notify_all();
                work();
            });
        });
        !failed.load(Ordering::Relaxed)
    };
    if decoded { Ok(rgb) } else { Err(rgb) }
}

fn stripe_rows(transposes: bool) -> usize {
    if transposes {
        TRANSPOSED_STRIPE_ROWS
    } else {
        MAX_STRIPE_ROWS
    }
}

fn next_job<'a>(ready: &Mutex<Ready<'a>>, available: &Condvar) -> Option<Job<'a>> {
    let mut state = ready.lock().ok()?;
    loop {
        if let Some(job) = state.jobs.pop_front() {
            return Some(job);
        }
        if state.finished {
            return None;
        }
        state = available.wait(state).ok()?;
    }
}

fn decode_band(
    layout: &RestartLayout<'_>,
    band: &Band,
    jpeg: &[u8],
    target: &Dimensions,
    colors: Colors<'_>,
    output: &mut OrientedRows<'_>,
) -> ImageResult<()> {
    let Colors {
        space: color,
        profile,
    } = colors;
    let source = layout.dimensions();
    let row_bytes = layout.width as usize * 3;
    if *target == source {
        return decode_band_rows(
            layout,
            band,
            jpeg,
            color,
            &mut IccConverter::new(profile),
            stripe_rows(output.transposes()),
            |y, rgb| output.write((y - band.rows.start) as usize, rgb),
        );
    }
    let downscaled_rgb = color == ColorSpace::RGB;
    let mut row_converter = IccConverter::new(profile.filter(|_| !downscaled_rgb));
    let mut downsampler = Downsampler::rows(source, target.clone(), band.output.clone())?;
    decode_band_rows(
        layout,
        band,
        jpeg,
        color,
        &mut row_converter,
        MAX_STRIPE_ROWS,
        |y, rgb| {
            for (row, y) in rgb.chunks_exact(row_bytes).zip(y..) {
                downsampler.push_row(row, y);
            }
        },
    )?;
    let mut pixels = downsampler.finish();
    IccConverter::new(profile.filter(|_| downscaled_rgb)).apply_to_rgb8(&mut pixels);
    output.write(0, &pixels);
    Ok(())
}

fn decode_band_rows(
    layout: &RestartLayout<'_>,
    band: &Band,
    jpeg: &[u8],
    color: ColorSpace,
    converter: &mut IccConverter<'_>,
    stripe_rows: usize,
    mut sink: impl FnMut(u32, &[u8]),
) -> ImageResult<()> {
    let mut decoder = JpegDecoder::new_with_options(ZCursor::new(jpeg), decoder_options());
    decoder.decode_headers().map_err(jpeg_error)?;
    decoder.set_options(decoder.options().jpeg_set_out_colorspace(color));
    let width = layout.width;
    let decoded_row_bytes = width as usize * color.num_components();
    let skip = band.rows.start - layout.top(band.intervals.start);
    let kept = skip..skip + band.rows.len() as u32;
    let mut session = decoder.scanline_output();
    let expected_rows = layout.top(band.intervals.end) - layout.top(band.intervals.start);
    decode_rows(
        &mut session,
        decoded_row_bytes,
        expected_rows,
        stripe_rows,
        |y, rows| {
            let count = (rows.len() / decoded_row_bytes) as u32;
            let first = y.max(kept.start);
            let last = (y + count).min(kept.end);
            if first < last {
                let rgb = rows_rgb(
                    &mut rows[(first - y) as usize * decoded_row_bytes
                        ..(last - y) as usize * decoded_row_bytes],
                    width,
                    color,
                    converter,
                )?;
                sink(band.rows.start + first - kept.start, &rgb);
            }
            Ok(())
        },
    )
}

struct Band {
    intervals: Range<usize>,
    rows: Range<u32>,
    output: Range<u32>,
}

enum Boundaries {
    Markers(Vec<usize>),
    Prescanned(EntropyCoding),
}

struct RestartLayout<'a> {
    bytes: &'a [u8],
    header: Vec<u8>,
    height_offset: usize,
    width: u32,
    height: u32,
    interval_rows: u32,
    intervals: usize,
    data: Range<usize>,
    boundaries: Boundaries,
    vertically_subsampled: bool,
}

impl<'a> RestartLayout<'a> {
    fn find(bytes: &'a [u8], scan: &Scan, source: &Dimensions) -> Option<Self> {
        let mut header = START_OF_IMAGE.to_vec();
        let mut frame = None;
        let mut restart_interval = 0;
        let mut huffman_segments = Vec::new();
        let mut scan_fields = None;
        let mut offset = START_OF_IMAGE.len();
        while offset < scan.header.end {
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
                0xc4 => {
                    huffman_segments.push(fields);
                    header.extend_from_slice(&bytes[offset..end]);
                }
                0xda => {
                    scan_fields = Some(fields);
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
        if mcu_columns == 0 {
            return None;
        }
        let interval_rows = mcu_height;
        let intervals = source.height.div_ceil(interval_rows) as usize;
        let data = scan.header.end..bytes.len().checked_sub(END_OF_IMAGE.len())?;
        let boundaries = match u32::from(restart_interval) {
            0 if scan.restarts.is_empty() => Boundaries::Prescanned(EntropyCoding::new(
                fields,
                &huffman_segments,
                scan_fields?,
                mcu_columns,
                intervals as u32,
            )?),
            interval if interval == mcu_columns => {
                Boundaries::Markers(scan.restarts.get(..intervals - 1)?.to_vec())
            }
            _ => return None,
        };
        Some(Self {
            bytes,
            header,
            height_offset,
            width: source.width,
            height: source.height,
            interval_rows,
            intervals,
            data,
            boundaries,
            vertically_subsampled: components > 1
                && factors.iter().any(|factor| factor.1 < vertical),
        })
    }

    fn intervals(&self) -> usize {
        self.intervals
    }

    fn top(&self, interval: usize) -> u32 {
        (interval as u64 * u64::from(self.interval_rows)).min(u64::from(self.height)) as u32
    }

    fn dimensions(&self) -> Dimensions {
        Dimensions {
            width: self.width,
            height: self.height,
        }
    }

    fn bands(&self, count: usize, target: &Dimensions) -> Vec<Band> {
        let source = self.dimensions();
        let intervals = self.intervals();
        let count = count.min(intervals);
        let first_output_row = |index: usize| {
            let interval = self.first_interval(index, count);
            let top = self.top(interval);
            let row = if self.vertically_subsampled && interval > 0 && interval < intervals {
                top - 1
            } else {
                top
            };
            (u64::from(row) * u64::from(target.height) / u64::from(self.height)) as u32
        };
        (0..count)
            .map(|index| first_output_row(index)..first_output_row(index + 1))
            .filter(|output| !output.is_empty())
            .map(|output| {
                let rows = Downsampler::source_rows(&source, target, &output);
                Band {
                    intervals: self.covering(&rows),
                    rows,
                    output,
                }
            })
            .collect()
    }

    fn first_interval(&self, band: usize, count: usize) -> usize {
        match &self.boundaries {
            Boundaries::Markers(_) => self.intervals * band / count,
            Boundaries::Prescanned(_) => {
                let share = (1.0 - PRESCANNED_BAND_SHRINK.powi(band as i32))
                    / (1.0 - PRESCANNED_BAND_SHRINK.powi(count as i32));
                (self.intervals as f64 * share).round() as usize
            }
        }
    }

    fn covering(&self, rows: &Range<u32>) -> Range<usize> {
        let context = u32::from(self.vertically_subsampled);
        let first = rows.start.saturating_sub(context) / self.interval_rows;
        let last = (rows.end + context).div_ceil(self.interval_rows);
        first as usize..(last as usize).min(self.intervals())
    }

    fn scan_data(&self, restarts: &[usize], intervals: &Range<usize>) -> &'a [u8] {
        let start = match intervals.start {
            0 => self.data.start,
            interval => restarts[interval - 1] + 2,
        };
        let end = if intervals.end == self.intervals() {
            self.data.end
        } else {
            restarts[intervals.end - 1] + 2
        };
        &self.bytes[start..end]
    }

    fn band_height(&self, band: &Band) -> u16 {
        (self.top(band.intervals.end) - self.top(band.intervals.start)) as u16
    }

    fn prescanned_band_jpeg(
        &self,
        coding: &EntropyCoding,
        band: &Band,
        start: &RowStart,
        end: BitPosition,
    ) -> ImageResult<Vec<u8>> {
        let mut jpeg = coding
            .band_jpeg(&self.header, &self.bytes[self.data.clone()], start, end)
            .ok_or_else(too_large)?;
        jpeg[self.height_offset..self.height_offset + 2]
            .copy_from_slice(&self.band_height(band).to_be_bytes());
        Ok(jpeg)
    }

    fn band_jpeg(&self, restarts: &[usize], band: &Band) -> ImageResult<Vec<u8>> {
        let data = self.scan_data(restarts, &band.intervals);
        let height = self.band_height(band);
        let mut jpeg = Vec::new();
        jpeg.try_reserve_exact(self.header.len() + data.len() + END_OF_IMAGE.len())
            .map_err(|_| too_large())?;
        jpeg.extend_from_slice(&self.header);
        jpeg[self.height_offset..self.height_offset + 2].copy_from_slice(&height.to_be_bytes());
        jpeg.extend_from_slice(data);
        jpeg.extend_from_slice(END_OF_IMAGE);
        Ok(jpeg)
    }

    fn worker_bytes(&self, bands: &[Band], output: Output<'_>, colors: Colors<'_>) -> u64 {
        let target = output.dimensions;
        let profile_bytes = colors.profile.map_or(0, <[u8]>::len);
        let largest_band = match &self.boundaries {
            Boundaries::Markers(restarts) => bands
                .iter()
                .map(|band| self.scan_data(restarts, &band.intervals).len())
                .max()
                .unwrap_or_default() as u64,
            Boundaries::Prescanned(_) => 2 * self.data.len() as u64 + 64,
        };
        let header = self.header.len() as u64;
        HEADER_PARSING_BYTES
            + METADATA_COPIES * (header + profile_bytes as u64)
            + DECODER_BYTES
            + u64::from(self.width) * DECODER_BYTES_PER_COLUMN
            + header
            + largest_band
            + END_OF_IMAGE.len() as u64
            + self.downscaling_bytes(bands, target, profile_bytes)
            + self.extra_stripe_bytes(output, colors.space)
    }

    fn extra_stripe_bytes(&self, output: Output<'_>, color: ColorSpace) -> u64 {
        if *output.dimensions != self.dimensions() {
            return 0;
        }
        let rows = stripe_rows(output.placement.transposes()) - MAX_STRIPE_ROWS;
        let converted_copy = if color == ColorSpace::RGB { 0 } else { 3 };
        (rows * (color.num_components() + converted_copy)) as u64 * u64::from(self.width)
    }

    fn downscaling_bytes(&self, bands: &[Band], target: &Dimensions, profile_bytes: usize) -> u64 {
        let source = self.dimensions();
        if *target == source {
            return 0;
        }
        let rows = bands
            .iter()
            .map(|band| band.output.len() as u32)
            .max()
            .unwrap_or_default();
        let converted_copy = if profile_bytes > 0 {
            u64::from(target.width) * u64::from(rows) * 3
        } else {
            0
        };
        Downsampler::rows_bytes(&source, target, rows) + converted_copy
    }
}

#[cfg(test)]
mod tests {
    use image::metadata::Orientation;
    use jpeg_encoder::{ColorType, Encoder, SamplingFactor};

    use super::*;
    use crate::{
        BoundedDecodeOptions, ImageInput,
        bounded::{oriented_output, target_dimensions, tests::options},
        color_management::tests::profile_with_tag,
        decode::decode_image_from_bytes,
        decode_bounded,
        jpeg::{
            MAX_RESTART_MARKERS, first_scan, read_scan,
            tests::{eight_bit_lookup_table_profile, tag},
        },
    };

    const LARGE: (u16, u16) = (2048, 1536);
    const RGB: Colors<'static> = Colors {
        space: ColorSpace::RGB,
        profile: None,
    };

    fn upright(dimensions: &Dimensions) -> Output<'_> {
        Output {
            dimensions,
            placement: Placement::new(Orientation::NoTransforms),
        }
    }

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
            &read_scan(bytes).unwrap(),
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
        decode_rows(
            &mut session,
            usize::from(width) * color.num_components(),
            height,
            MAX_STRIPE_ROWS,
            |_, rows| {
                rgb.extend_from_slice(&rows_rgb(rows, u32::from(width), color, &mut converter)?);
                Ok(())
            },
        )?;
        Ok(rgb)
    }

    fn downscaled(rgb: &[u8], source: &Dimensions, target: &Dimensions) -> Vec<u8> {
        let mut output = Downsampler::new(source.clone(), target.clone()).unwrap();
        for (y, row) in rgb.chunks_exact(source.width as usize * 3).enumerate() {
            output.push_row(row, y as u32);
        }
        output.finish()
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
        read_scan(bytes).unwrap().restarts
    }

    const SAMPLE_SIZES: [(u16, u16); 5] = [(13, 17), (37, 53), (70, 41), (129, 250), (250, 129)];

    fn sample_files(
        width: u16,
        height: u16,
        rows_per_interval: u16,
    ) -> Vec<(String, ColorSpace, Vec<u8>)> {
        let mut files = Vec::new();
        for sampling in [
            SamplingFactor::F_1_1,
            SamplingFactor::F_2_1,
            SamplingFactor::F_1_2,
            SamplingFactor::F_2_2,
        ] {
            files.push((
                format!("{width}x{height} {sampling:?} every {rows_per_interval} rows"),
                ColorSpace::RGB,
                restart_jpeg(
                    width,
                    height,
                    ColorType::Rgb,
                    sampling,
                    rows_per_interval,
                    |_| {},
                ),
            ));
        }
        for (label, color, sampling) in [
            ("CMYK", ColorType::Cmyk, SamplingFactor::F_1_1),
            ("YCCK", ColorType::CmykAsYcck, SamplingFactor::F_2_2),
        ] {
            files.push((
                format!("{width}x{height} {label} every {rows_per_interval} rows"),
                ColorSpace::RGB,
                restart_jpeg(width, height, color, sampling, rows_per_interval, |_| {}),
            ));
        }
        files.push((
            format!("{width}x{height} grayscale every {rows_per_interval} rows"),
            ColorSpace::Luma,
            restart_jpeg(
                width,
                height,
                ColorType::Luma,
                SamplingFactor::F_1_1,
                rows_per_interval,
                |_| {},
            ),
        ));
        files
    }

    fn band_counts(layout: &RestartLayout<'_>) -> impl Iterator<Item = usize> {
        let intervals = layout.intervals();
        (2..=intervals.min(7)).chain([intervals])
    }

    #[test]
    fn bands_match_the_sequential_decode() {
        for (width, height) in SAMPLE_SIZES {
            for (label, color, bytes) in [1, 0]
                .into_iter()
                .flat_map(|rows| sample_files(width, height, rows))
            {
                let expected = sequential(&bytes, width, color, None).unwrap();
                assert_eq!(
                    expected,
                    decode_image_from_bytes(&bytes).unwrap().rgb,
                    "{label}"
                );
                let layout = layout(&bytes, width, height).unwrap();
                let source = layout.dimensions();
                for count in band_counts(&layout) {
                    let bands = layout.bands(count, &source);
                    for workers in [2, 4] {
                        assert_eq!(
                            decode_bands(
                                &layout,
                                &bands,
                                upright(&source),
                                workers,
                                Colors {
                                    space: color,
                                    profile: None
                                },
                                &mut Vec::new()
                            ),
                            Some(expected.clone()),
                            "{label}, {count} bands, {workers} workers"
                        );
                    }
                }
            }
        }
    }

    #[test]
    fn downscaled_bands_match_the_sequential_decode() {
        for (width, height) in SAMPLE_SIZES {
            let longest = u32::from(width.max(height));
            for (label, color, bytes) in [1, 0]
                .into_iter()
                .flat_map(|rows| sample_files(width, height, rows))
            {
                let layout = layout(&bytes, width, height).unwrap();
                let source = layout.dimensions();
                let rgb = sequential(&bytes, width, color, None).unwrap();
                for max_side in [longest - 1, longest / 2, 7, 1] {
                    let target = target_dimensions(&source, max_side);
                    let expected = downscaled(&rgb, &source, &target);
                    for count in band_counts(&layout) {
                        let bands = layout.bands(count, &target);
                        for workers in [2, 4] {
                            assert_eq!(
                                decode_bands(
                                    &layout,
                                    &bands,
                                    upright(&target),
                                    workers,
                                    Colors {
                                        space: color,
                                        profile: None
                                    },
                                    &mut Vec::new()
                                ),
                                Some(expected.clone()),
                                "{label} to {target:?}, {count} bands, {workers} workers"
                            );
                        }
                    }
                }
            }
        }
    }

    #[test]
    fn oriented_bands_match_the_oriented_sequential_decode() {
        for (width, height, rows_per_interval) in
            [(129, 250, 1), (129, 250, 0), (250, 129, 1), (250, 129, 0)]
        {
            let bytes = restart_jpeg(
                width,
                height,
                ColorType::Rgb,
                SamplingFactor::F_2_2,
                rows_per_interval,
                |_| {},
            );
            let layout = layout(&bytes, width, height).unwrap();
            let source = layout.dimensions();
            let rgb = sequential(&bytes, width, ColorSpace::RGB, None).unwrap();
            for max_side in [u32::from(width.max(height)), 97] {
                let target = target_dimensions(&source, max_side);
                let upright_rgb = downscaled(&rgb, &source, &target);
                for exif in 1..=8 {
                    let orientation = Orientation::from_exif(exif).unwrap();
                    let expected = oriented_output(
                        upright_rgb.clone(),
                        source.clone(),
                        target.clone(),
                        orientation,
                    )
                    .unwrap()
                    .image
                    .rgb;
                    for count in [2, 5, layout.intervals()] {
                        let bands = layout.bands(count, &target);
                        assert_eq!(
                            decode_bands(
                                &layout,
                                &bands,
                                Output {
                                    dimensions: &target,
                                    placement: Placement::new(orientation),
                                },
                                4,
                                RGB,
                                &mut Vec::new()
                            ),
                            Some(expected.clone()),
                            "{width}x{height} every {rows_per_interval} rows to {target:?}, \
                             orientation {exif}, {count} bands"
                        );
                    }
                }
            }
        }
    }

    #[test]
    fn downscaled_bands_partition_the_output_rows() {
        for rows_per_interval in [1, 0] {
            let bytes = restart_jpeg(
                640,
                480,
                ColorType::Rgb,
                SamplingFactor::F_2_2,
                rows_per_interval,
                |_| {},
            );
            let layout = layout(&bytes, 640, 480).unwrap();
            for max_side in [639, 320, 97, 7, 1] {
                let target = target_dimensions(&layout.dimensions(), max_side);
                for count in band_counts(&layout) {
                    let bands = layout.bands(count, &target);
                    let mut next_row = 0;
                    for band in &bands {
                        assert_eq!(band.output.start, next_row);
                        assert!(!band.output.is_empty());
                        next_row = band.output.end;
                    }
                    assert_eq!(
                        next_row, target.height,
                        "{rows_per_interval} rows per interval, {max_side}, {count} bands"
                    );
                }
            }
        }
    }

    #[test]
    fn only_prescanned_bands_shrink_towards_the_end() {
        for (rows_per_interval, shrinks) in [(1, false), (0, true)] {
            let bytes = restart_jpeg(
                640,
                480,
                ColorType::Rgb,
                SamplingFactor::F_2_2,
                rows_per_interval,
                |_| {},
            );
            let layout = layout(&bytes, 640, 480).unwrap();
            let bands = layout.bands(MAX_WORKERS * BANDS_PER_WORKER, &layout.dimensions());
            let rows = bands
                .iter()
                .map(|band| band.output.len())
                .collect::<Vec<_>>();
            assert_eq!(rows.first() > rows.last(), shrinks, "{rows:?}");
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
            let decoded = sequential(&case, width, ColorSpace::RGB, None).ok();
            let layout = layout(&case, width, height).unwrap();
            let source = layout.dimensions();
            for max_side in [640, 320, 97] {
                let target = target_dimensions(&source, max_side);
                let expected = decoded
                    .as_ref()
                    .map(|rgb| downscaled(rgb, &source, &target));
                for count in [2, 5, layout.intervals()] {
                    let bands = layout.bands(count, &target);
                    assert_eq!(
                        decode_bands(&layout, &bands, upright(&target), 4, RGB, &mut Vec::new()),
                        expected,
                        "{label} to {target:?}, {count} bands"
                    );
                }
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
        let scan = read_scan(&bytes).unwrap();
        let source = dimensions(LARGE.0, LARGE.1);
        let full = decode_image_from_bytes(&bytes).unwrap();
        for max_side in [6000, 1440, 1024, 97] {
            let target = target_dimensions(&source, max_side);
            let bounded = || {
                decode_bounded(ImageInput::Bytes(&bytes), options(max_side))
                    .unwrap()
                    .image
            };
            let one_pass = in_threads(1, bounded);
            in_four_threads(|| {
                assert!(
                    decode(
                        &bytes,
                        &scan,
                        &source,
                        upright(&target),
                        Colors {
                            space: ColorSpace::RGB,
                            profile: Some(&profile)
                        },
                        u64::MAX,
                        &mut Vec::new(),
                    )
                    .is_some(),
                    "{max_side}"
                );
                let banded = bounded();
                assert_eq!(banded.dimensions, one_pass.dimensions, "{max_side}");
                assert_eq!(banded.rgb, one_pass.rgb, "{max_side}");
            });
        }
        let bounded = in_four_threads(|| {
            decode_bounded(ImageInput::Bytes(&bytes), BoundedDecodeOptions::default()).unwrap()
        });
        assert_eq!(bounded.image.dimensions, full.dimensions);
        assert_eq!(bounded.image.rgb, full.rgb);
    }

    #[test]
    fn downscaled_grayscale_bands_convert_profiles_before_averaging() {
        let (width, height) = (2560, 2048);
        let profile = moxcms::ColorProfile::new_gray_with_gamma(1.8)
            .encode()
            .unwrap();
        let profiled = restart_jpeg(
            width,
            height,
            ColorType::Luma,
            SamplingFactor::F_1_1,
            1,
            |encoder| {
                encoder.add_icc_profile(&profile).unwrap();
            },
        );
        let plain = restart_jpeg(
            width,
            height,
            ColorType::Luma,
            SamplingFactor::F_1_1,
            1,
            |_| {},
        );
        let scan = read_scan(&profiled).unwrap();
        let source = dimensions(width, height);
        for max_side in [1024, 97] {
            let target = target_dimensions(&source, max_side);
            let bounded = |bytes: &[u8]| {
                decode_bounded(ImageInput::Bytes(bytes), options(max_side))
                    .unwrap()
                    .image
                    .rgb
            };
            let one_pass = in_threads(1, || bounded(&profiled));
            in_four_threads(|| {
                assert!(
                    decode(
                        &profiled,
                        &scan,
                        &source,
                        upright(&target),
                        Colors {
                            space: ColorSpace::Luma,
                            profile: Some(&profile)
                        },
                        u64::MAX,
                        &mut Vec::new(),
                    )
                    .is_some(),
                    "{max_side}"
                );
                assert_eq!(bounded(&profiled), one_pass, "{max_side}");
                assert_ne!(bounded(&plain), one_pass, "{max_side}");
            });
        }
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
        let scan = read_scan(&bytes).unwrap();
        assert!(layout(&bytes, width, height).is_some());
        let source = dimensions(width, height);
        for max_side in [6000, 1024] {
            let decoded = in_four_threads(|| {
                decode(
                    &bytes,
                    &scan,
                    &source,
                    upright(&target_dimensions(&source, max_side)),
                    RGB,
                    u64::MAX,
                    &mut Vec::new(),
                )
            });
            assert!(decoded.is_none(), "{max_side}");
        }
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
        assert!(matches!(
            layout(&plain, 64, 64).unwrap().boundaries,
            Boundaries::Prescanned(_)
        ));
        for bytes in [partial_rows, two_rows, missing_marker, extended] {
            assert!(layout(&bytes, 64, 64).is_none());
        }
    }

    #[test]
    fn restart_marker_floods_use_bounded_memory() {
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
        let scan_budget = MemoryBudget::new(2 * MAX_RESTART_MARKERS * size_of::<usize>());
        let scan = scan_budget.enter(|| read_scan(&bytes)).unwrap();
        assert!(!scan_budget.is_exceeded());
        assert_eq!(scan.restarts.len(), MAX_RESTART_MARKERS);
        let budget = MemoryBudget::new(64 * 1024);
        let layout = budget
            .enter(|| RestartLayout::find(&bytes, &scan, &dimensions(width, height)))
            .unwrap();
        assert!(!budget.is_exceeded());
        assert_eq!(layout.intervals(), usize::from(height.div_ceil(16)));
        let bands = layout.bands(4, &layout.dimensions());
        assert_eq!(
            decode_bands(
                &layout,
                &bands,
                upright(&layout.dimensions()),
                4,
                RGB,
                &mut Vec::new()
            ),
            None
        );
    }

    #[test]
    fn failing_bands_leave_the_decode_to_the_sequential_path() {
        let bytes = restart_jpeg(256, 192, ColorType::Rgb, SamplingFactor::F_2_2, 1, |_| {});
        let mut layout = layout(&bytes, 256, 192).unwrap();
        layout.height_offset += 2;
        let bands = layout.bands(4, &layout.dimensions());
        let mut reusable = vec![0; 256 * 192 * 3];
        let allocation = reusable.as_ptr();
        assert_eq!(
            decode_bands(
                &layout,
                &bands,
                upright(&layout.dimensions()),
                2,
                RGB,
                &mut reusable
            ),
            None
        );
        assert_eq!(reusable.as_ptr(), allocation);
    }

    #[test]
    fn spare_memory_limits_band_workers() {
        let bytes = large_restart_jpeg(|_| {});
        let scan = read_scan(&bytes).unwrap();
        let source = dimensions(LARGE.0, LARGE.1);
        let layout = layout(&bytes, LARGE.0, LARGE.1).unwrap();
        let rgb = sequential(&bytes, LARGE.0, ColorSpace::RGB, None).unwrap();
        for max_side in [6000, 1024] {
            let target = target_dimensions(&source, max_side);
            let bands = layout.bands(
                (MAX_WORKERS * BANDS_PER_WORKER)
                    .min((u64::from(LARGE.0) * u64::from(LARGE.1) / MIN_BAND_PIXELS) as usize),
                &target,
            );
            let two_workers = 2 * layout.worker_bytes(&bands, upright(&target), RGB);
            let decode_with = |spare_bytes| {
                decode(
                    &bytes,
                    &scan,
                    &source,
                    upright(&target),
                    RGB,
                    spare_bytes,
                    &mut Vec::new(),
                )
            };
            in_four_threads(|| {
                assert!(decode_with(two_workers - 1).is_none());
                assert_eq!(
                    decode_with(two_workers),
                    Some(downscaled(&rgb, &source, &target))
                );
            });
        }
    }

    fn decode_each_band_within_its_allowance(
        layout: &RestartLayout<'_>,
        bands: &[Band],
        output: Output<'_>,
        profile: Option<&[u8]>,
    ) -> Vec<u8> {
        let target = output.dimensions;
        let allowance = layout.worker_bytes(
            bands,
            output,
            Colors {
                space: ColorSpace::RGB,
                profile,
            },
        ) - HEADER_PARSING_BYTES;
        let mut starts = Vec::new();
        if let Boundaries::Prescanned(coding) = &layout.boundaries {
            assert!(
                coding.prescan(&layout.bytes[layout.data.clone()], |_, start| {
                    starts.push(start);
                    true
                })
            );
        }
        let mut rgb = vec![0; target.width as usize * target.height as usize * 3];
        let mut oriented = OrientedOutput::new(&mut rgb, target, output.placement);
        for band in bands {
            let mut region = oriented.take(band.output.len());
            let budget = MemoryBudget::new(allowance as usize);
            budget
                .enter(|| {
                    let jpeg = match &layout.boundaries {
                        Boundaries::Markers(restarts) => layout.band_jpeg(restarts, band)?,
                        Boundaries::Prescanned(coding) => layout.prescanned_band_jpeg(
                            coding,
                            band,
                            &starts[band.intervals.start],
                            starts[band.intervals.end].position,
                        )?,
                    };
                    decode_band(
                        layout,
                        band,
                        &jpeg,
                        target,
                        Colors {
                            space: ColorSpace::RGB,
                            profile,
                        },
                        &mut region,
                    )
                })
                .unwrap();
            assert!(!budget.is_exceeded());
        }
        rgb
    }

    #[test]
    fn band_workers_stay_within_their_allowance() {
        for rows_per_interval in [1, 0] {
            let bytes = restart_jpeg(
                1024,
                768,
                ColorType::Rgb,
                SamplingFactor::F_2_2,
                rows_per_interval,
                |_| {},
            );
            let layout = layout(&bytes, 1024, 768).unwrap();
            let source = layout.dimensions();
            let rgb = sequential(&bytes, 1024, ColorSpace::RGB, None).unwrap();
            for max_side in [1024, 512, 97] {
                let target = target_dimensions(&source, max_side);
                for orientation in [Orientation::NoTransforms, Orientation::Rotate90] {
                    let expected = oriented_output(
                        downscaled(&rgb, &source, &target),
                        source.clone(),
                        target.clone(),
                        orientation,
                    )
                    .unwrap()
                    .image
                    .rgb;
                    assert_eq!(
                        decode_each_band_within_its_allowance(
                            &layout,
                            &layout.bands(3, &target),
                            Output {
                                dimensions: &target,
                                placement: Placement::new(orientation),
                            },
                            None
                        ),
                        expected,
                        "every {rows_per_interval} rows, {max_side}, {orientation:?}"
                    );
                }
            }
        }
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
        let source = layout.dimensions();
        let decoded = decode_each_band_within_its_allowance(
            &layout,
            &layout.bands(4, &source),
            upright(&source),
            Some(&profile),
        );
        let unconverted = sequential(&bytes, width, ColorSpace::RGB, None).unwrap();
        assert_eq!(
            decoded,
            sequential(&bytes, width, ColorSpace::RGB, Some(&profile)).unwrap()
        );
        assert_ne!(decoded, unconverted);
        let target = target_dimensions(&source, 97);
        let mut expected = downscaled(&unconverted, &source, &target);
        IccConverter::new(Some(&profile)).apply_to_rgb8(&mut expected);
        assert_eq!(
            decode_each_band_within_its_allowance(
                &layout,
                &layout.bands(4, &target),
                upright(&target),
                Some(&profile)
            ),
            expected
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
                decode_bands(
                    &layout,
                    &layout.bands(2, &layout.dimensions()),
                    upright(&layout.dimensions()),
                    2,
                    Colors {
                        space: ColorSpace::Luma,
                        profile: None
                    },
                    &mut Vec::new()
                ),
                sequential(&bytes, 32, ColorSpace::Luma, None).ok(),
                "second interval of {} bytes",
                second_interval.len()
            );
        }
        // A lenient decoder may recover the shortest interval. For this
        // all-zero coefficient fixture, recovery must still yield a complete
        // neutral-gray image, not a short buffer or garbage pixels.
        let budget = MemoryBudget::new(8 * 1024 * 1024);
        let shortest = nine_bit_dc_jpeg(&[0; 1]);
        let result = budget.enter(|| sequential(&shortest, 32, ColorSpace::Luma, None));
        assert!(!budget.is_exceeded());
        if let Ok(pixels) = result {
            assert_eq!(pixels.len(), 32 * 32 * 3);
            assert!(pixels.iter().all(|&sample| sample == 128));
        }
    }

    #[test]
    fn damaged_unmarked_scans_decode_the_same_with_and_without_bands() {
        let bytes = restart_jpeg(
            LARGE.0,
            LARGE.1,
            ColorType::Rgb,
            SamplingFactor::F_2_2,
            0,
            |_| {},
        );
        let scan_end = first_scan(&bytes).unwrap().end;
        let data_end = bytes.len() - END_OF_IMAGE.len();
        let mut cases = vec![("intact".to_owned(), bytes.clone())];
        for percent in [10, 50, 99] {
            let mut truncated = bytes[..scan_end + (data_end - scan_end) * percent / 100].to_vec();
            truncated.extend_from_slice(END_OF_IMAGE);
            cases.push((format!("cut at {percent}%"), truncated));
        }
        for percent in [5, 50, 95] {
            let start = scan_end + (data_end - scan_end) * percent / 100;
            let mut garbled = bytes.clone();
            for byte in &mut garbled[start..start + 24] {
                *byte = byte.wrapping_mul(7).wrapping_add(3) & 0xfe;
            }
            cases.push((format!("garbled at {percent}%"), garbled));
        }
        let mut marked = bytes;
        marked.splice(data_end - 64..data_end - 64, [0xff, 0xd0]);
        cases.push(("stray restart marker".to_owned(), marked));
        for (label, case) in cases {
            for max_side in [6000, 1024] {
                let decode = || {
                    decode_bounded(ImageInput::Bytes(&case), options(max_side))
                        .map(|decoded| decoded.image.rgb)
                        .map_err(|error| error.to_string())
                };
                assert_eq!(
                    in_threads(4, decode),
                    in_threads(1, decode),
                    "{label}, {max_side}"
                );
            }
        }
    }

    #[test]
    fn large_unmarked_jpegs_are_decoded_in_bands() {
        let bytes = restart_jpeg(
            LARGE.0,
            LARGE.1,
            ColorType::Rgb,
            SamplingFactor::F_2_2,
            0,
            |_| {},
        );
        let scan = read_scan(&bytes).unwrap();
        let source = dimensions(LARGE.0, LARGE.1);
        let expected = sequential(&bytes, LARGE.0, ColorSpace::RGB, None).unwrap();
        let decoded = in_four_threads(|| {
            decode(
                &bytes,
                &scan,
                &source,
                upright(&source),
                RGB,
                u64::MAX,
                &mut Vec::new(),
            )
        });
        assert_eq!(decoded, Some(expected));
    }

    #[test]
    fn bands_fill_every_byte_of_a_reused_buffer() {
        for rows_per_interval in [1, 0] {
            let bytes = restart_jpeg(
                LARGE.0,
                LARGE.1,
                ColorType::Rgb,
                SamplingFactor::F_2_2,
                rows_per_interval,
                |_| {},
            );
            let scan = read_scan(&bytes).unwrap();
            let source = dimensions(LARGE.0, LARGE.1);
            let rgb = sequential(&bytes, LARGE.0, ColorSpace::RGB, None).unwrap();
            for orientation in [Orientation::NoTransforms, Orientation::Rotate90] {
                let expected =
                    oriented_output(rgb.clone(), source.clone(), source.clone(), orientation)
                        .unwrap()
                        .image
                        .rgb;
                let mut reusable = vec![0xa5; expected.len()];
                let allocation = reusable.as_ptr();
                let decoded = in_four_threads(|| {
                    decode(
                        &bytes,
                        &scan,
                        &source,
                        Output {
                            dimensions: &source,
                            placement: Placement::new(orientation),
                        },
                        RGB,
                        u64::MAX,
                        &mut reusable,
                    )
                })
                .unwrap();
                assert_eq!(decoded.as_ptr(), allocation);
                assert_eq!(decoded, expected, "{rows_per_interval}, {orientation:?}");
            }
        }
    }

    #[test]
    fn unmarked_jpegs_without_a_code_for_a_band_start_dc_are_decoded_in_one_pass() {
        const SIZE: (u16, u16) = (2048, 2048);
        let (width, height) = (usize::from(SIZE.0), usize::from(SIZE.1));
        let noise = |x: usize, y: usize| {
            let hash = ((x << 16 | y) as u32).wrapping_mul(0x9e37_79b9);
            (hash >> 24) as i32 % 81 - 40
        };
        let block_means = (0..height / 8)
            .flat_map(|block_y| (0..width / 8).map(move |block_x| (block_x, block_y)))
            .map(|(block_x, block_y)| {
                (0..64)
                    .map(|i| noise(block_x * 8 + i % 8, block_y * 8 + i / 8))
                    .sum::<i32>()
                    / 64
            })
            .collect::<Vec<_>>();
        let luma = (0..width * height)
            .map(|i| {
                let (x, y) = (i % width, i / width);
                let gradient = 80 + (95 * y / height) as i32;
                (gradient + noise(x, y) - block_means[y / 8 * (width / 8) + x / 8]) as u8
            })
            .collect::<Vec<_>>();
        let mut bytes = Vec::new();
        let mut encoder = Encoder::new(&mut bytes, 90);
        encoder.set_optimized_huffman_tables(true);
        encoder
            .encode(&luma, SIZE.0, SIZE.1, ColorType::Luma)
            .unwrap();
        let scan = read_scan(&bytes).unwrap();
        let source = dimensions(SIZE.0, SIZE.1);
        assert!(worth_banding(
            u64::from(SIZE.0) * u64::from(SIZE.1),
            bytes.len() - scan.header.end - END_OF_IMAGE.len()
        ));
        let layout = layout(&bytes, SIZE.0, SIZE.1).unwrap();
        let Boundaries::Prescanned(coding) = &layout.boundaries else {
            panic!("an unmarked JPEG should be pre-scanned");
        };
        let mut starts = Vec::new();
        assert!(coding.prescan(&bytes[layout.data.clone()], |_, start| {
            starts.push(start);
            true
        }));
        let bands = layout.bands(MAX_WORKERS * BANDS_PER_WORKER, &source);
        assert!(
            bands
                .iter()
                .any(|band| !coding.can_restart(&starts[band.intervals.start]))
        );
        let banded = in_four_threads(|| {
            decode(
                &bytes,
                &scan,
                &source,
                upright(&source),
                Colors {
                    space: ColorSpace::Luma,
                    profile: None,
                },
                u64::MAX,
                &mut Vec::new(),
            )
        });
        assert_eq!(banded, None);
        let decode = || {
            decode_bounded(ImageInput::Bytes(&bytes), options(6000))
                .map(|decoded| decoded.image.rgb)
                .map_err(|error| error.to_string())
        };
        assert_eq!(in_four_threads(decode), in_threads(1, decode));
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
            for max_side in [6000, 1024] {
                let decode = || {
                    decode_bounded(ImageInput::Bytes(&case), options(max_side))
                        .map(|decoded| decoded.image.rgb)
                        .map_err(|error| error.to_string())
                };
                assert_eq!(
                    in_threads(4, decode),
                    in_threads(1, decode),
                    "{label}, {max_side}"
                );
            }
        }
    }
}
