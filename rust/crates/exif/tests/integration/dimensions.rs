use super::common::*;
use ente_exif::{CleanAperture, Dimensions, Limits, Metadata, Mode, Rational, Transform};
use std::io::Cursor;

#[test]
fn cr2_uses_exif_image_size_instead_of_the_ifd0_preview() {
    let root = [
        longs(0x100, &[1600], false),
        longs(0x101, &[1200], false),
        longs(0x112, &[6], false),
        longs(0x8769, &[70], false),
    ];
    let exif = [longs(0xa002, &[4000], false), longs(0xa003, &[3000], false)];
    for (signature, exif_entries, expected) in [
        (b"CR\x02\0", exif.as_slice(), size(3000, 4000)),
        (b"CR\x02\0", &exif[..1], size(1200, 1600)),
        (b"\0\0\0\0", exif.as_slice(), size(1200, 1600)),
    ] {
        let mut bytes = b"II*\0\x10\0\0\0".to_vec();
        bytes.extend(signature);
        bytes.extend([0; 4]);
        bytes.extend(tiff_directory(&root, false, 16));
        bytes.extend(tiff_directory(exif_entries, false, bytes.len()));
        for mode in [Mode::Summary, Mode::Details] {
            assert_eq!(read(&bytes, mode).display_dimensions(), Some(expected));
        }
    }
}

#[test]
fn a_reduced_tiff_root_uses_only_the_primary_raw_subifd() {
    for big in [false, true] {
        let mut root = image_ifd(Some(1), 2, size(180, 120), big);
        root.push(longs(0x112, &[6], big));
        let mask = image_ifd(Some(4), 32803, size(8000, 7000), big);
        let preview = image_ifd(Some(1), 6, size(9000, 8000), big);
        let rgb = image_ifd(None, 2, size(10000, 9000), big);
        let page = image_ifd(Some(0), 32803, size(11000, 10000), big);
        for (subfile_type, orientation, display) in [
            (Some(0), None, size(2600, 3900)),
            (None, Some(1), size(3900, 2600)),
        ] {
            let stored = size(3900, 2600);
            let mut raw = image_ifd(subfile_type, 32803, stored, big);
            if let Some(orientation) = orientation {
                raw.push(longs(0x112, &[orientation], big));
            }
            let bytes = tiff_images(&root, &[&mask, &raw, &preview, &rgb], &page, big);
            for mode in [Mode::Summary, Mode::Details] {
                let metadata = read(&bytes, mode);
                assert_eq!(metadata.dimensions, Some(stored));
                assert_eq!(metadata.display_dimensions(), Some(display));
                let metadata = read(&jpeg(&bytes, ""), mode);
                assert_eq!(metadata.dimensions, Some(size(30, 20)));
                assert_eq!(metadata.display_dimensions(), Some(size(20, 30)));
            }
        }
        let raw = image_ifd(Some(0), 32803, size(3900, 2600), big);
        for bytes in [
            tiff_images(&root, &[&mask, &preview, &rgb], &page, big),
            tiff_images(&root, &[&raw, &page], &[], big),
        ] {
            for mode in [Mode::Summary, Mode::Details] {
                assert_eq!(
                    read(&bytes, mode).display_dimensions(),
                    Some(size(120, 180))
                );
            }
        }
    }
}

#[test]
fn a_reduced_page_tiff_root_requires_an_explicit_primary_raw_subifd() {
    let preview = size(160, 120);
    let stored = size(3904, 2616);
    for big in [false, true] {
        for (root_type, child_type, expected) in [
            (3, Some(0), stored),
            (3, None, preview),
            (3, Some(2), preview),
            (2, Some(0), preview),
            (5, Some(0), preview),
            (9, Some(0), preview),
        ] {
            let root = image_ifd(Some(root_type), 2, preview, big);
            let raw = image_ifd(child_type, 32803, stored, big);
            let bytes = tiff_images(&root, &[&raw], &[], big);
            for mode in [Mode::Summary, Mode::Details] {
                assert_eq!(read(&bytes, mode).display_dimensions(), Some(expected));
            }
        }
    }
}

#[test]
fn a_grayscale_subifd_needs_a_dng_root_to_qualify_as_raw() {
    let preview = size(180, 120);
    let stored = size(3900, 2600);
    let mut root = image_ifd(Some(1), 2, preview, false);
    let gray = image_ifd(Some(0), 1, stored, false);
    let tiff = tiff_images(&root, &[&gray], &[], false);
    root.push((0xc612, 1, 4, vec![1, 4, 0, 0]));
    let dng = tiff_images(&root, &[&gray], &[], false);
    for mode in [Mode::Summary, Mode::Details] {
        assert_eq!(read(&tiff, mode).display_dimensions(), Some(preview));
        assert_eq!(read(&dng, mode).display_dimensions(), Some(stored));
    }
}

#[test]
fn dng_display_uses_the_primary_default_crop_scale_and_root_orientation() {
    for big in [false, true] {
        let stored = size(6100, 4000);
        let preview = image_ifd(Some(1), 6, size(8000, 6000), big);
        for raw_in_root in [false, true] {
            for (crop, expected) in [
                ([10001, 2, 3000, 1], size(1500, 5001)),
                ([13000, 2, 3000, 1], size(4000, 6100)),
                ([10001, 0, 3000, 1], size(4000, 6100)),
            ] {
                let mut raw = image_ifd(Some(0), 34892, stored, big);
                for (tag, values) in [(0xc61e, [1, 1, 1, 2]), (0xc620, crop)] {
                    let (_, _, _, data) = longs(tag, &values, big);
                    raw.push((tag, 5, 2, data));
                }
                let mut root = if raw_in_root {
                    raw.clone()
                } else {
                    image_ifd(Some(0x10001), 2, size(180, 120), big)
                };
                root.extend([longs(0x112, &[6], big), (0xc612, 1, 4, vec![1, 4, 0, 0])]);
                let bytes = if raw_in_root {
                    tiff_images(&root, &[&preview], &[], big)
                } else {
                    tiff_images(&root, &[&preview, &raw], &[], big)
                };
                for mode in [Mode::Summary, Mode::Details] {
                    let metadata = read(&bytes, mode);
                    assert_eq!(metadata.dimensions, Some(stored));
                    assert_eq!(metadata.display_dimensions(), Some(expected));
                }
            }
        }
    }
}

#[test]
fn raw_subifd_reads_respect_directory_limits() {
    let root = image_ifd(Some(1), 2, size(180, 120), false);
    let raw = image_ifd(Some(0), 32803, size(3900, 2600), false);
    let bytes = tiff_images(&root, &[&raw], &[], false);
    for mode in [Mode::Summary, Mode::Details] {
        for (limits, limit) in [
            (
                Limits {
                    directories: 1,
                    ..Limits::default()
                },
                "directories",
            ),
            (
                Limits {
                    depth: 1,
                    ..Limits::default()
                },
                "IFD depth",
            ),
        ] {
            assert!(matches!(
                ente_exif::read(&mut Cursor::new(&bytes), mode, limits),
                Err(ente_exif::Error::Limit(actual)) if actual == limit
            ));
        }
    }
}

type Entry = (u16, u16, u32, Vec<u8>);

fn image_ifd(
    subfile_type: Option<u32>,
    photometric: u32,
    size: Dimensions,
    big: bool,
) -> Vec<Entry> {
    let mut entries = vec![
        longs(0x100, &[size.width], big),
        longs(0x101, &[size.height], big),
        longs(0x106, &[photometric], big),
    ];
    if let Some(subfile_type) = subfile_type {
        entries.push(longs(0xfe, &[subfile_type], big));
    }
    entries
}

fn longs(tag: u16, values: &[u32], big: bool) -> Entry {
    let encode = if big {
        u32::to_be_bytes
    } else {
        u32::to_le_bytes
    };
    (
        tag,
        4,
        values.len() as u32,
        values.iter().copied().flat_map(encode).collect(),
    )
}

fn tiff_images(root: &[Entry], children: &[&[Entry]], page: &[Entry], big: bool) -> Vec<u8> {
    let mut root = root.to_vec();
    root.push(longs(0x14a, &vec![0; children.len()], big));
    let mut offset = tiff(&root, big).len();
    let mut offsets = Vec::new();
    let mut directories = Vec::new();
    for entries in children {
        offsets.push(offset as u32);
        let directory = tiff_directory(entries, big, offset);
        offset += directory.len();
        directories.extend(directory);
    }
    *root.last_mut().unwrap() = longs(0x14a, &offsets, big);
    let mut bytes = tiff(&root, big);
    if !page.is_empty() {
        let next = 10 + 12 * root.len();
        bytes[next..next + 4].copy_from_slice(&longs(0, &[offset as u32], big).3);
        directories.extend(tiff_directory(page, big, offset));
    }
    bytes.extend(directories);
    bytes
}

#[test]
fn display_orientation_uses_valid_exif_then_xmp_and_complete_sizes() {
    for mode in [Mode::Summary, Mode::Details] {
        let mut metadata = read(
            xmp("<t:ImageWidth>800</t:ImageWidth><t:ImageLength>600</t:ImageLength><t:Orientation>6</t:Orientation>").as_bytes(),
            mode,
        );
        assert_eq!(metadata.display_dimensions(), Some(size(600, 800)));
        for (orientation, expected) in [
            (1u32, size(900, 700)),
            (8, size(700, 900)),
            (0, size(700, 900)),
        ] {
            metadata.tags = read(
                &tiff(&[(0x112, 4, 1, orientation.to_le_bytes().to_vec())], false),
                mode,
            )
            .tags;
            assert_eq!(metadata.display_dimensions(), Some(size(600, 800)));
            metadata.dimensions = Some(size(900, 700));
            assert_eq!(metadata.display_dimensions(), Some(expected));
            metadata.dimensions = None;
        }
        for orientation in ["0", "9", "left", "6.0", ""] {
            let metadata = read(xmp(&format!("<e:PixelXDimension>800</e:PixelXDimension><e:PixelYDimension>600</e:PixelYDimension><t:Orientation>{orientation}</t:Orientation>")).as_bytes(), mode);
            assert_eq!(metadata.display_dimensions(), Some(size(800, 600)));
        }
    }
}

#[test]
fn heif_orientation_suppresses_duplicate_exif_and_xmp_rotation() {
    for mode in [Mode::Summary, Mode::Details] {
        let mut metadata = read(
            &heif(&tiff(&[(0x112, 3, 1, vec![6, 0])], false), 0, false),
            mode,
        );
        for (transform, expected) in [
            (Transform::Rotate(0), size(600, 800)),
            (Transform::Rotate(1), size(600, 800)),
            (Transform::Rotate(2), size(800, 600)),
            (Transform::Rotate(3), size(600, 800)),
            (Transform::Mirror(0), size(800, 600)),
            (Transform::Mirror(1), size(800, 600)),
        ] {
            metadata.transforms = vec![transform];
            assert_eq!(metadata.display_dimensions(), Some(expected));
        }
        metadata.tags.clear();
        metadata.xmp = read(xmp("<t:Orientation>8</t:Orientation>").as_bytes(), mode).xmp;
        metadata.transforms = vec![Transform::Rotate(3)];
        assert_eq!(metadata.display_dimensions(), Some(size(600, 800)));
        metadata.transforms.clear();
        assert_eq!(metadata.display_dimensions(), Some(size(600, 800)));
    }
}

#[test]
fn heif_applies_primary_properties_in_association_order() {
    for mode in [Mode::Summary, Mode::Details] {
        for (order, expected) in [
            (vec![1, 2, 3, 4], size(200, 400)),
            (vec![1, 3, 4, 2], size(400, 200)),
        ] {
            let bytes = transformed_heif(&order);
            let metadata = read(&bytes, mode);
            assert_eq!(metadata.dimensions, Some(size(800, 600)));
            assert_eq!(metadata.display_dimensions(), Some(expected));
            assert_eq!(metadata.transforms.len(), 3);
            assert!(metadata.issues.is_empty());
        }
        let bytes = transformed_heif(&[1, 2, 3, 4]);
        assert!(matches!(
            ente_exif::read(
                &mut Cursor::new(bytes),
                mode,
                Limits {
                    output_bytes: std::mem::size_of::<Transform>() * 2,
                    ..Limits::default()
                }
            ),
            Err(ente_exif::Error::Limit("output bytes"))
        ));
    }
}

#[test]
fn crops_require_exact_pixel_rectangles_at_each_step() {
    let base = crop(400, 200);
    let metadata = |crop| Metadata {
        dimensions: Some(size(800, 600)),
        transforms: vec![Transform::Crop(crop)],
        ..Metadata::default()
    };
    assert_eq!(metadata(base).display_dimensions(), Some(size(400, 200)));
    for offset in [-200, 200] {
        let edge = CleanAperture {
            horizontal_offset: rational(offset, 1),
            ..base
        };
        assert_eq!(metadata(edge).display_dimensions(), Some(size(400, 200)));
    }
    let half_offset = CleanAperture {
        width: rational(798, 2),
        horizontal_offset: rational(-1, 2),
        ..base
    };
    assert_eq!(
        metadata(half_offset).display_dimensions(),
        Some(size(399, 200))
    );
    for invalid in [
        CleanAperture {
            width: rational(0, 1),
            ..base
        },
        CleanAperture {
            width: rational(801, 1),
            ..base
        },
        CleanAperture {
            width: rational(801, 2),
            ..base
        },
        CleanAperture {
            width: rational(i64::MAX, 1),
            ..base
        },
        CleanAperture {
            width: rational(i64::MIN, -1),
            ..base
        },
        CleanAperture {
            height: rational(200, 0),
            ..base
        },
        CleanAperture {
            horizontal_offset: rational(201, 1),
            ..base
        },
        CleanAperture {
            horizontal_offset: rational(-201, 1),
            ..base
        },
        CleanAperture {
            vertical_offset: rational(1, 2),
            ..base
        },
        CleanAperture {
            vertical_offset: rational(i64::MIN, i64::MAX),
            ..base
        },
        CleanAperture {
            vertical_offset: rational(0, 0),
            ..base
        },
    ] {
        assert_eq!(metadata(invalid).display_dimensions(), None, "{invalid:?}");
    }
    let large = Metadata {
        dimensions: Some(size(u32::MAX, u32::MAX)),
        transforms: vec![Transform::Crop(CleanAperture {
            horizontal_offset: rational(0, i64::MAX),
            vertical_offset: rational(0, i64::MAX),
            ..crop(u32::MAX, u32::MAX)
        })],
        ..Metadata::default()
    };
    assert_eq!(large.display_dimensions(), large.dimensions);
    let successive = Metadata {
        transforms: vec![
            Transform::Crop(base),
            Transform::Rotate(1),
            Transform::Crop(crop(100, 300)),
        ],
        ..metadata(base)
    };
    assert_eq!(successive.display_dimensions(), Some(size(100, 300)));
    for transform in [Transform::Rotate(4), Transform::Mirror(2)] {
        let invalid = Metadata {
            transforms: vec![transform],
            ..metadata(base)
        };
        assert_eq!(invalid.display_dimensions(), None);
    }
}

fn size(width: u32, height: u32) -> Dimensions {
    Dimensions { width, height }
}

fn rational(numerator: i64, denominator: i64) -> Rational {
    Rational {
        numerator,
        denominator,
    }
}

fn crop(width: u32, height: u32) -> CleanAperture {
    CleanAperture {
        width: rational(i64::from(width), 1),
        height: rational(i64::from(height), 1),
        horizontal_offset: rational(0, 1),
        vertical_offset: rational(0, 1),
    }
}

fn transformed_heif(order: &[u8]) -> Vec<u8> {
    let ispe = [
        vec![0; 4],
        800u32.to_be_bytes().to_vec(),
        600u32.to_be_bytes().to_vec(),
    ]
    .concat();
    let clap: Vec<u8> = [400u32, 1, 200, 1, 0, 1, 0, 1]
        .into_iter()
        .flat_map(u32::to_be_bytes)
        .collect();
    let properties = [
        box_bytes(*b"ispe", &ispe),
        box_bytes(*b"clap", &clap),
        box_bytes(*b"irot", &[1]),
        box_bytes(*b"imir", &[0]),
        box_bytes(*b"irot", &[2]),
    ]
    .concat();
    let mut associations = vec![0, 0, 0, 0, 0, 0, 0, 2, 0, 1, order.len() as u8];
    associations.extend(order);
    associations.extend([0, 2, 1, 5]);
    [
        box_bytes(*b"ftyp", b"heic\0\0\0\0mif1"),
        box_bytes(
            *b"meta",
            &[
                vec![0; 4],
                box_bytes(*b"pitm", &[0, 0, 0, 0, 0, 1]),
                box_bytes(
                    *b"iprp",
                    &[
                        box_bytes(*b"ipco", &properties),
                        box_bytes(*b"ipma", &associations),
                    ]
                    .concat(),
                ),
            ]
            .concat(),
        ),
    ]
    .concat()
}
