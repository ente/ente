use std::{
    alloc::{Layout, alloc_zeroed, realloc},
    fs::File,
    io::Read,
    ptr::NonNull,
    sync::LazyLock,
};

use objc2::{
    rc::{Retained, autoreleasepool},
    runtime::AnyObject,
};
use objc2_core_foundation::{
    CFData, CFDictionary, CFIndex, CFNumber, CFRetained, CFString, CFType, CFURL, CGPoint,
};
use objc2_core_graphics::{CGColorSpace, kCGColorSpaceSRGB};
use objc2_core_image::{
    CIContext, CIImage, kCIContextCacheIntermediates, kCIContextUseSoftwareRenderer,
    kCIFormatRGBA8, kCIImageApplyOrientationProperty,
};
use objc2_foundation::{NSData, NSDictionary, NSNumber, NSString, NSURL};
use objc2_image_io::{CGImageSource, kCGImagePropertyPixelHeight, kCGImagePropertyPixelWidth};

use crate::{
    BoundedDecodeOptions, BoundedDecodedImage, DecodedImage, Dimensions, ImageInput,
    bounded::{Format, MAX_SIDE, sniff},
};

const HEADER_BYTES: u64 = 8 * 1024;
const PEAK_BYTES_PER_PIXEL: u64 = 10;
const FIXED_PEAK_BYTES: u64 = 4 * 1024 * 1024;
const CONVERSION_BLOCK_PIXELS: usize = 1024;

static CONTEXT: LazyLock<Retained<CIContext>> = LazyLock::new(software_context);

pub fn decode(
    input: &ImageInput<'_>,
    options: BoundedDecodeOptions,
) -> Option<BoundedDecodedImage> {
    if !(1..=MAX_SIDE).contains(&options.max_side)
        || !matches!(sniffed_format(input)?, Format::Heif | Format::Jpeg)
    {
        return None;
    }
    let options = after_input_copy(input, options)?;
    let (dimensions, rgba) = autoreleasepool(|_| render(input, options))?;
    let Some(rgb) = opaque_rgb(rgba) else {
        log::info!("Apple decoder output is not opaque, using the Rust decoder");
        return None;
    };
    Some(BoundedDecodedImage {
        image: DecodedImage {
            dimensions: dimensions.clone(),
            rgb: without_spare_capacity(rgb)?,
        },
        original_dimensions: dimensions,
    })
}

fn sniffed_format(input: &ImageInput<'_>) -> Option<Format> {
    match input {
        ImageInput::Path(path) => {
            let mut header = Vec::new();
            File::open(path)
                .ok()?
                .take(HEADER_BYTES)
                .read_to_end(&mut header)
                .ok()?;
            sniff(&header)
        }
        ImageInput::Bytes(bytes) => sniff(bytes),
    }
}

fn after_input_copy(
    input: &ImageInput<'_>,
    options: BoundedDecodeOptions,
) -> Option<BoundedDecodeOptions> {
    let copied_bytes = match input {
        ImageInput::Path(_) => 0,
        ImageInput::Bytes(bytes) => u64::try_from(bytes.len()).ok()?,
    };
    Some(BoundedDecodeOptions {
        max_memory_bytes: options.max_memory_bytes.checked_sub(copied_bytes)?,
        ..options
    })
}

#[expect(
    unsafe_code,
    reason = "alloc_zeroed comes from the global allocator with the layout a Vec<u8> of this length and capacity uses, and returns initialized zero bytes"
)]
fn zeroed_bitmap(length: usize) -> Option<Vec<u8>> {
    let layout = Layout::array::<u8>(length)
        .ok()
        .filter(|layout| layout.size() > 0)?;
    let pointer = NonNull::new(unsafe { alloc_zeroed(layout) })?;
    Some(unsafe { Vec::from_raw_parts(pointer.as_ptr(), length, length) })
}

fn opaque_rgb(mut pixels: Vec<u8>) -> Option<Vec<u8>> {
    let count = pixels.len() / 4;
    let mut alpha = u8::MAX;
    let mut block = [0; CONVERSION_BLOCK_PIXELS * 4];
    for start in (0..count).step_by(CONVERSION_BLOCK_PIXELS) {
        let end = (start + CONVERSION_BLOCK_PIXELS).min(count);
        let rgba = &mut block[..(end - start) * 4];
        rgba.copy_from_slice(&pixels[start * 4..end * 4]);
        let rgb = &mut pixels[start * 3..end * 3];
        for (output, &[r, g, b, a]) in rgb
            .as_chunks_mut::<3>()
            .0
            .iter_mut()
            .zip(rgba.as_chunks::<4>().0)
        {
            *output = [r, g, b];
            alpha &= a;
        }
    }
    if alpha != u8::MAX {
        return None;
    }
    pixels.truncate(count * 3);
    Some(pixels)
}

#[expect(
    unsafe_code,
    reason = "The Vec's block comes from the global allocator with the layout of its capacity, realloc keeps the initialized first len bytes, and the original parts are rebuilt into a Vec only when realloc fails and leaves that block in place"
)]
fn without_spare_capacity(pixels: Vec<u8>) -> Option<Vec<u8>> {
    if pixels.is_empty() || pixels.len() == pixels.capacity() {
        return Some(pixels);
    }
    let layout = Layout::array::<u8>(pixels.capacity()).ok()?;
    let (pointer, length, capacity) = pixels.into_raw_parts();
    let Some(shrunk) = NonNull::new(unsafe { realloc(pointer, layout, length) }) else {
        drop(unsafe { Vec::from_raw_parts(pointer, length, capacity) });
        return None;
    };
    Some(unsafe { Vec::from_raw_parts(shrunk.as_ptr(), length, length) })
}

#[expect(
    unsafe_code,
    reason = "The options dictionary holds the NSNumber values Core Image documents for these keys"
)]
fn software_context() -> Retained<CIContext> {
    let enabled = NSNumber::new_bool(true);
    let disabled = NSNumber::new_bool(false);
    unsafe {
        let options = NSDictionary::<NSString, AnyObject>::from_slices(
            &[kCIContextUseSoftwareRenderer, kCIContextCacheIntermediates],
            &[enabled.as_ref(), disabled.as_ref()],
        );
        CIContext::contextWithOptions(Some(&options))
    }
}

#[expect(
    unsafe_code,
    reason = "The bitmap is allocated for the rendered bounds at four bytes per pixel and outlives the synchronous render"
)]
fn render(input: &ImageInput<'_>, options: BoundedDecodeOptions) -> Option<(Dimensions, Vec<u8>)> {
    let image = load(input, options)?;
    let extent = unsafe { image.extent() };
    if extent.origin != CGPoint::ZERO {
        return None;
    }
    let dimensions = fitting_dimensions(extent.size.width, extent.size.height, options)?;
    let color_space = CGColorSpace::with_name(Some(unsafe { kCGColorSpaceSRGB }))?;
    let pixels = u64::from(dimensions.width) * u64::from(dimensions.height);
    let mut rgba = zeroed_bitmap(usize::try_from(pixels * 4).ok()?)?;
    unsafe {
        CONTEXT.render_toBitmap_rowBytes_bounds_format_colorSpace(
            &image,
            NonNull::from(rgba.as_mut_slice()).cast(),
            isize::try_from(dimensions.width * 4).ok()?,
            extent,
            kCIFormatRGBA8,
            Some(&color_space),
        );
    }
    Some((dimensions, rgba))
}

#[expect(
    unsafe_code,
    reason = "The option holds the NSNumber Core Image documents for its key, and CFData copies the borrowed bytes for their given length"
)]
fn load(input: &ImageInput<'_>, options: BoundedDecodeOptions) -> Option<Retained<CIImage>> {
    let enabled = NSNumber::new_bool(true);
    unsafe {
        let image_options = NSDictionary::<NSString, AnyObject>::from_slices(
            &[kCIImageApplyOrientationProperty],
            &[enabled.as_ref()],
        );
        match input {
            ImageInput::Path(path) => {
                let url = CFURL::from_file_path(path)?;
                let source = CGImageSource::with_url(&url, None)?;
                fits_before_decoding(&source, options)?;
                CIImage::imageWithContentsOfURL_options(
                    &NSURL::fileURLWithPath(&NSString::from_str(path)),
                    Some(&image_options),
                )
            }
            ImageInput::Bytes(bytes) => {
                let length = CFIndex::try_from(bytes.len()).ok()?;
                let data = CFData::new(None, bytes.as_ptr(), length)?;
                let source = CGImageSource::with_data(&data, None)?;
                fits_before_decoding(&source, options)?;
                let data: &NSData = (*data).as_ref();
                CIImage::imageWithData_options(data, Some(&image_options))
            }
        }
    }
}

#[expect(
    unsafe_code,
    reason = "ImageIO image properties map CFString keys to CF values"
)]
fn fits_before_decoding(source: &CGImageSource, options: BoundedDecodeOptions) -> Option<()> {
    let properties = unsafe {
        CFRetained::cast_unchecked::<CFDictionary<CFString, CFType>>(
            source.properties_at_index(source.primary_image_index(), None)?,
        )
    };
    let side = |key: &CFString| {
        let length = properties.get(key)?.downcast::<CFNumber>().ok()?.as_i32()?;
        Some(f64::from(length))
    };
    fitting_dimensions(
        side(unsafe { kCGImagePropertyPixelWidth })?,
        side(unsafe { kCGImagePropertyPixelHeight })?,
        options,
    )
    .map(drop)
}

fn fitting_dimensions(
    width: f64,
    height: f64,
    options: BoundedDecodeOptions,
) -> Option<Dimensions> {
    let max_side = f64::from(options.max_side);
    let side = |length: f64| {
        (length >= 1.0 && length <= max_side && length.fract() == 0.0).then_some(length as u32)
    };
    let dimensions = Dimensions {
        width: side(width)?,
        height: side(height)?,
    };
    let pixels = u64::from(dimensions.width) * u64::from(dimensions.height);
    let peak = pixels
        .checked_mul(PEAK_BYTES_PER_PIXEL)?
        .checked_add(FIXED_PEAK_BYTES)?;
    (peak <= options.max_memory_bytes).then_some(dimensions)
}

#[cfg(test)]
mod tests {
    use std::io::Cursor;

    use image::ExtendedColorType;

    use super::*;
    use crate::test_support::encode_jpeg;

    fn options(max_side: u32) -> BoundedDecodeOptions {
        BoundedDecodeOptions {
            max_side,
            ..BoundedDecodeOptions::default()
        }
    }

    fn gradient(width: u32, height: u32) -> Vec<u8> {
        (0..height)
            .flat_map(|y| {
                (0..width).flat_map(move |x| {
                    [
                        (x * 255 / width) as u8,
                        (y * 255 / height) as u8,
                        ((x + y) * 127 / (width + height)) as u8,
                    ]
                })
            })
            .collect()
    }

    fn with_orientation(orientation: u8) -> Vec<u8> {
        let mut exif = b"II\x2a\0\x08\0\0\0\x01\0\x12\x01\x03\0\x01\0\0\0".to_vec();
        exif.extend_from_slice(&[orientation, 0, 0, 0, 0, 0, 0, 0]);
        exif
    }

    #[test]
    fn matches_the_rust_decoder_for_every_exif_orientation() {
        for orientation in 1..=8 {
            let bytes = encode_jpeg(
                &gradient(48, 32),
                48,
                32,
                ExtendedColorType::Rgb8,
                None,
                Some(with_orientation(orientation)),
            );
            let expected =
                crate::jpeg::decode(ImageInput::Bytes(&bytes), options(6000), Vec::new()).unwrap();
            let decoded = decode(&ImageInput::Bytes(&bytes), options(6000)).unwrap();
            let label = format!("orientation {orientation}");
            assert_eq!(
                decoded.image.dimensions, expected.image.dimensions,
                "{label}"
            );
            assert_eq!(
                decoded.original_dimensions, expected.original_dimensions,
                "{label}"
            );
            let max_difference = decoded
                .image
                .rgb
                .iter()
                .zip(&expected.image.rgb)
                .map(|(a, b)| a.abs_diff(*b))
                .max();
            assert!(max_difference.is_some_and(|d| d <= 3), "{label}");
        }
    }

    #[test]
    fn opaque_rgb_drops_alpha_in_place() {
        let count = CONVERSION_BLOCK_PIXELS * 2 + 37;
        let rgba = (0..count * 4)
            .map(|i| {
                if i % 4 == 3 {
                    u8::MAX
                } else {
                    (i * 7 % 251) as u8
                }
            })
            .collect::<Vec<_>>();
        let expected = rgba
            .as_chunks::<4>()
            .0
            .iter()
            .flat_map(|&[r, g, b, _]| [r, g, b])
            .collect::<Vec<_>>();
        assert_eq!(opaque_rgb(rgba.clone()), Some(expected));

        let mut translucent = rgba;
        translucent[(count - 1) * 4 + 3] = 254;
        assert_eq!(opaque_rgb(translucent), None);
    }

    #[test]
    fn drops_spare_capacity_and_keeps_the_pixels() {
        let rgba = (0..=u8::MAX).cycle().take(4 * 3001).collect::<Vec<_>>();
        let mut rgb = rgba.clone();
        rgb.truncate(3 * 3001);
        let shrunk = without_spare_capacity(rgb).unwrap();
        assert_eq!(shrunk, rgba[..3 * 3001]);
        assert_eq!(shrunk.capacity(), shrunk.len());

        let exact = rgba.clone();
        assert_eq!(without_spare_capacity(exact), Some(rgba));
        assert_eq!(
            without_spare_capacity(Vec::with_capacity(8)),
            Some(Vec::new())
        );
    }

    #[test]
    fn paths_match_bytes() {
        let bytes = encode_jpeg(
            &gradient(40, 24),
            40,
            24,
            ExtendedColorType::Rgb8,
            None,
            None,
        );
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("image.jpg");
        std::fs::write(&path, &bytes).unwrap();
        let from_path = decode(&ImageInput::Path(path.to_str().unwrap()), options(6000)).unwrap();
        let from_bytes = decode(&ImageInput::Bytes(&bytes), options(6000)).unwrap();
        assert_eq!(from_path.image.dimensions, from_bytes.image.dimensions);
        assert_eq!(from_path.image.rgb, from_bytes.image.rgb);
    }

    #[test]
    fn declines_images_for_the_rust_decoder() {
        let bytes = encode_jpeg(
            &gradient(48, 32),
            48,
            32,
            ExtendedColorType::Rgb8,
            None,
            None,
        );
        assert!(decode(&ImageInput::Bytes(&bytes), options(48)).is_some());
        assert!(decode(&ImageInput::Bytes(&bytes), options(47)).is_none());
        assert!(
            decode(
                &ImageInput::Bytes(b"\xFF\xD8\xFF\xE0garbage"),
                options(6000)
            )
            .is_none()
        );

        assert!(decode(&ImageInput::Bytes(&bytes), options(MAX_SIDE + 1)).is_none());

        let mut png = Vec::new();
        image::RgbImage::from_pixel(8, 8, image::Rgb([10, 20, 30]))
            .write_to(&mut Cursor::new(&mut png), image::ImageFormat::Png)
            .unwrap();
        assert!(decode(&ImageInput::Bytes(&png), options(6000)).is_none());
    }

    #[test]
    fn budgets_the_copy_of_byte_input() {
        let bytes = encode_jpeg(
            &gradient(48, 32),
            48,
            32,
            ExtendedColorType::Rgb8,
            None,
            None,
        );
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("image.jpg");
        std::fs::write(&path, &bytes).unwrap();
        let path = ImageInput::Path(path.to_str().unwrap());
        let within = |max_memory_bytes| BoundedDecodeOptions {
            max_memory_bytes,
            ..options(6000)
        };
        let path_budget = 48 * 32 * PEAK_BYTES_PER_PIXEL + FIXED_PEAK_BYTES;
        let byte_budget = path_budget + bytes.len() as u64;

        assert!(decode(&path, within(path_budget)).is_some());
        assert!(decode(&path, within(path_budget - 1)).is_none());
        assert!(decode(&ImageInput::Bytes(&bytes), within(byte_budget)).is_some());
        assert!(decode(&ImageInput::Bytes(&bytes), within(byte_budget - 1)).is_none());
        assert!(decode(&ImageInput::Bytes(&bytes), within(bytes.len() as u64 - 1)).is_none());
    }

    #[test]
    fn reserves_the_fixed_overhead_for_tiny_images() {
        let bytes = encode_jpeg(&[90, 120, 150], 1, 1, ExtendedColorType::Rgb8, None, None);
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("pixel.jpg");
        std::fs::write(&path, &bytes).unwrap();
        let path = ImageInput::Path(path.to_str().unwrap());
        let within = |max_memory_bytes| BoundedDecodeOptions {
            max_memory_bytes,
            ..options(6000)
        };

        assert!(decode(&path, within(PEAK_BYTES_PER_PIXEL)).is_none());
        assert!(decode(&path, within(FIXED_PEAK_BYTES)).is_none());
        assert!(decode(&path, within(FIXED_PEAK_BYTES + PEAK_BYTES_PER_PIXEL)).is_some());
    }
}
