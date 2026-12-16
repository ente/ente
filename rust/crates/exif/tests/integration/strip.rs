use super::common::*;
use ente_exif::{
    Error, Format, Ifd, Mode, StripReport, namespace, strip, strip_extension, strip_file,
    verify_clean,
};
use std::fs;
use std::io::Cursor;
use tempfile::tempdir;

fn strip_bytes(input: &[u8]) -> Result<(Vec<u8>, StripReport), Error> {
    let mut output = Vec::new();
    let report = strip(&mut Cursor::new(input), &mut output)?;
    Ok((output, report))
}

fn build_mpf(primary_size: u32, gain_map_offset_from_tiff: u32, gain_map_size: u32) -> Vec<u8> {
    let mut payload = b"MPF\0MM\0*\0\0\0\x08".to_vec();
    payload.extend(3u16.to_be_bytes());
    payload.extend(0xb000u16.to_be_bytes());
    payload.extend(7u16.to_be_bytes());
    payload.extend(4u32.to_be_bytes());
    payload.extend(b"0100");
    payload.extend(0xb001u16.to_be_bytes());
    payload.extend(4u16.to_be_bytes());
    payload.extend(1u32.to_be_bytes());
    payload.extend(2u32.to_be_bytes());
    payload.extend(0xb002u16.to_be_bytes());
    payload.extend(7u16.to_be_bytes());
    payload.extend(32u32.to_be_bytes());
    payload.extend(50u32.to_be_bytes());
    payload.extend(0u32.to_be_bytes());
    payload.extend(0x0003_0000u32.to_be_bytes());
    payload.extend(primary_size.to_be_bytes());
    payload.extend(0u32.to_be_bytes());
    payload.extend(0u32.to_be_bytes());
    payload.extend(0u32.to_be_bytes());
    payload.extend(gain_map_size.to_be_bytes());
    payload.extend(gain_map_offset_from_tiff.to_be_bytes());
    payload.extend(0u32.to_be_bytes());
    segment(0xe2, &payload)
}

fn webp_chunk(kind: [u8; 4], data: &[u8]) -> Vec<u8> {
    [
        kind.to_vec(),
        (data.len() as u32).to_le_bytes().to_vec(),
        data.to_vec(),
        vec![0; data.len() & 1],
    ]
    .concat()
}

fn valid_icc_profile(size: usize) -> Vec<u8> {
    let mut profile = vec![0u8; size.max(128)];
    let total = profile.len() as u32;
    profile[0..4].copy_from_slice(&total.to_be_bytes());
    profile[36..40].copy_from_slice(b"acsp");
    profile
}

#[test]
fn jpeg_strips_metadata_and_keeps_orientation_and_icc() {
    let rational = |n: u32, d: u32| [n.to_le_bytes(), d.to_le_bytes()].concat();
    let gps = tiff(
        &[
            (1, 2, 2, b"N\0".to_vec()),
            (
                2,
                5,
                3,
                [rational(37, 1), rational(46, 1), rational(0, 1)].concat(),
            ),
            (3, 2, 2, b"W\0".to_vec()),
            (
                4,
                5,
                3,
                [rational(122, 1), rational(25, 1), rational(0, 1)].concat(),
            ),
        ],
        false,
    );
    let exif_sub = tiff(
        &[
            (0x9003, 2, 20, b"2025:05:10 12:34:56\0".to_vec()),
            (0xa431, 2, 8, b"SN12345\0".to_vec()),
            (0xa434, 2, 10, b"Prime 50mm".to_vec()),
        ],
        false,
    );
    let exif_with_gps = child_ifd(0x8825, gps);
    let exif_with_sub = child_ifd(0x8769, exif_sub);
    let ifd0_with_orientation = tiff(
        &[
            (0x10f, 2, 6, b"Canon\0".to_vec()),
            (0x110, 2, 6, b"EOS R\0".to_vec()),
            (0x112, 3, 1, vec![6, 0]),
            (0x132, 2, 20, b"2025:05:10 12:34:56\0".to_vec()),
        ],
        false,
    );

    let icc_payload = [b"ICC_PROFILE\0\x01\x01".as_slice(), &valid_icc_profile(128)].concat();
    let iptc = b"Photoshop 3.0\08BIM\x04\x04\0\0\0\0\0\x08\x1c\x02\x78\0\x03Sky";
    let packet = xmp(
        r#"<e:DateTimeOriginal>2025-05-10T12:34:56Z</e:DateTimeOriginal><d:description>Secret caption</d:description>"#,
    );

    let mut bytes = vec![0xff, 0xd8];
    bytes.extend(segment(0xe0, b"JFIF\0\x01\x01\0\0\x01\0\x01\0\0"));
    bytes.extend(segment(
        0xe1,
        &[b"Exif\0\0".as_slice(), &ifd0_with_orientation].concat(),
    ));
    bytes.extend(segment(
        0xe1,
        &[b"Exif\0\0".as_slice(), &exif_with_gps].concat(),
    ));
    bytes.extend(segment(
        0xe1,
        &[b"Exif\0\0".as_slice(), &exif_with_sub].concat(),
    ));
    bytes.extend(segment(
        0xe1,
        &[
            b"http://ns.adobe.com/xap/1.0/\0".as_slice(),
            packet.as_bytes(),
        ]
        .concat(),
    ));
    bytes.extend(segment(0xe2, &icc_payload));
    bytes.extend(segment(0xeb, b"JP\0\0c2pa-jumbf-block"));
    bytes.extend(segment(0xed, iptc));
    bytes.extend(segment(0xfe, b"private comment"));
    bytes.extend(segment(0xc0, &[8, 0, 20, 0, 30, 1, 1, 0x11, 0]));
    bytes.extend([0xff, 0xda, 0, 8, 1, 1, 0, 0, 63, 0, 0x12, 0x34, 0xff, 0xd9]);

    let (cleaned, report) = strip_bytes(&bytes).unwrap();
    assert_eq!(report.format, Format::Jpeg);
    assert!(report.exif_removed);
    assert!(report.xmp_removed);
    assert!(report.iptc_or_photoshop_removed);
    assert!(report.comment_removed);
    assert!(report.jumbf_removed);
    assert_eq!(report.orientation_preserved, Some(6));

    verify_clean(&mut Cursor::new(&cleaned)).unwrap();
    let meta = read(&cleaned, Mode::Details);
    assert_eq!(meta.orientation(), Some(6));
    assert_eq!(meta.exif_location(), None);
    assert_eq!(meta.camera_make(), None);
    assert_eq!(meta.camera_model(), None);
    assert!(meta.xmp.is_empty());
    assert!(meta.iptc.is_empty());
    assert_eq!(meta.tags.len(), 1);
    assert!(cleaned.windows(icc_payload.len()).any(|w| w == icc_payload));
    assert!(!cleaned.windows(5).any(|w| w == b"Canon"));
    assert!(!cleaned.windows(7).any(|w| w == b"SN12345"));
    assert!(!cleaned.windows(10).any(|w| w == b"Prime 50mm"));
    assert!(!cleaned.windows(7).any(|w| w == b"private"));
    assert!(!cleaned.windows(4).any(|w| w == b"c2pa"));
}

#[test]
fn jpeg_ultra_hdr_drops_gain_map_mpf_and_xmp_and_keeps_orientation_and_icc() {
    let hdrgm_ns = "http://ns.adobe.com/hdr-gain-map/1.0/";
    let gain_map_xmp = format!(
        r#"<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="{}"><rdf:Description xmlns:hdrgm="{hdrgm_ns}" hdrgm:Version="1.0" hdrgm:GainMapMax="2.5"/></rdf:RDF></x:xmpmeta>"#,
        namespace::RDF
    );
    let gain_map_exif = tiff(&[(0x10f, 2, 6, b"Maker\0".to_vec())], false);
    let gain_map = jpeg(&gain_map_exif, &gain_map_xmp);

    let primary_exif = tiff(
        &[
            (0x10f, 2, 7, b"Google\0".to_vec()),
            (0x110, 2, 8, b"Pixel 9\0".to_vec()),
            (0x112, 3, 1, vec![6, 0]),
            (0x132, 2, 20, b"2025:06:01 10:00:00\0".to_vec()),
        ],
        false,
    );
    let primary_xmp = format!(
        r#"<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="{}"><rdf:Description xmlns:hdrgm="{hdrgm_ns}" xmlns:Container="{}" xmlns:Item="{}" xmlns:d="{}" hdrgm:Version="1.0"><d:description>Secret</d:description><Container:Directory><rdf:Seq><rdf:li rdf:parseType="Resource"><Container:Item Item:Semantic="Primary" Item:Mime="image/jpeg"/></rdf:li><rdf:li rdf:parseType="Resource"><Container:Item Item:Semantic="GainMap" Item:Mime="image/jpeg" Item:Length="{}"/></rdf:li></rdf:Seq></Container:Directory></rdf:Description></rdf:RDF></x:xmpmeta>"#,
        namespace::RDF,
        namespace::CONTAINER,
        namespace::ITEM,
        namespace::DC,
        gain_map.len()
    );

    let icc_payload = [b"ICC_PROFILE\0\x01\x01".as_slice(), &valid_icc_profile(128)].concat();
    let exif_seg = segment(0xe1, &[b"Exif\0\0".as_slice(), &primary_exif].concat());
    let xmp_seg = segment(
        0xe1,
        &[
            b"http://ns.adobe.com/xap/1.0/\0".as_slice(),
            primary_xmp.as_bytes(),
        ]
        .concat(),
    );
    let icc_seg = segment(0xe2, &icc_payload);
    let iso_seg = segment(0xe2, b"urn:iso:std:iso:ts:21496:-1\0\0\0");
    let sof_and_scan = [
        segment(0xc0, &[8, 0, 20, 0, 30, 1, 1, 0x11, 0]),
        vec![0xff, 0xda, 0, 8, 1, 1, 0, 0, 63, 0, 0xaa, 0xbb, 0xff, 0xd9],
    ]
    .concat();

    let mpf_start = 2 + exif_seg.len() + xmp_seg.len() + icc_seg.len() + iso_seg.len();
    let mpf_tiff_offset = mpf_start + 8;
    let mpf_len = 4 + 86;
    let primary_size = (mpf_start + mpf_len + sof_and_scan.len()) as u32;
    let mpf_seg = build_mpf(
        primary_size,
        primary_size - mpf_tiff_offset as u32,
        gain_map.len() as u32,
    );
    assert_eq!(mpf_seg.len(), mpf_len);

    let mut input = vec![0xff, 0xd8];
    input.extend(&exif_seg);
    input.extend(&xmp_seg);
    input.extend(&icc_seg);
    input.extend(&iso_seg);
    input.extend(&mpf_seg);
    input.extend(&sof_and_scan);
    input.extend(&gain_map);

    let (cleaned, report) = strip_bytes(&input).unwrap();
    assert!(report.exif_removed);
    assert!(report.xmp_removed);
    assert_eq!(report.orientation_preserved, Some(6));

    verify_clean(&mut Cursor::new(&cleaned)).unwrap();
    assert!(cleaned.ends_with(&[0xaa, 0xbb, 0xff, 0xd9]));
    assert!(!cleaned.windows(4).any(|w| w == b"MPF\0"));
    assert!(!cleaned.windows(5).any(|w| w == b"hdrgm"));
    assert!(!cleaned.windows(10).any(|w| w == b"urn:iso:st"));
    assert!(!cleaned.windows(5).any(|w| w == b"Maker"));
    assert!(cleaned.windows(icc_payload.len()).any(|w| w == icc_payload));

    let meta = read(&cleaned, Mode::Details);
    assert_eq!(meta.orientation(), Some(6));
    assert_eq!(meta.camera_make(), None);
    assert!(meta.xmp.is_empty());
    assert_eq!(meta.tags.len(), 1);
}

#[test]
fn jpeg_jfif_thumbnail_is_stripped_to_canonical_app0_and_jfxx_dropped() {
    // Version 1.2, units 1 (dpi), 300x300, 2x2 RGB thumbnail (12 bytes).
    let mut jfif_with_thumb = b"JFIF\0\x01\x02\x01\x01\x2c\x01\x2c\x02\x02".to_vec();
    jfif_with_thumb.extend([0xaa; 12]);
    let mut input = vec![0xff, 0xd8];
    input.extend(segment(0xe0, &jfif_with_thumb));
    input.extend(segment(0xe0, b"JFXX\0\x10extra-thumb-bytes"));
    input.extend(segment(0xc0, &[8, 0, 20, 0, 30, 1, 1, 0x11, 0]));
    input.extend([0xff, 0xda, 0, 8, 1, 1, 0, 0, 63, 0, 0x12, 0x34, 0xff, 0xd9]);

    assert!(verify_clean(&mut Cursor::new(&input)).is_err());

    let (cleaned, _) = strip_bytes(&input).unwrap();
    verify_clean(&mut Cursor::new(&cleaned)).unwrap();

    let canonical_jfif = b"\xff\xe0\x00\x10JFIF\0\x01\x02\x01\x01\x2c\x01\x2c\x00\x00";
    assert!(cleaned.starts_with(&[&[0xff, 0xd8][..], canonical_jfif].concat()));
    assert!(!cleaned.windows(5).any(|w| w == b"JFXX\0"));
    assert!(!cleaned.windows(4).any(|w| w == [0xaa; 4]));

    let mut nonzero_dims = vec![0xff, 0xd8];
    nonzero_dims.extend(segment(0xe0, b"JFIF\0\x01\x01\x00\x00\x01\x00\x01\x01\x00"));
    nonzero_dims.extend(&jpeg(&[], "")[2..]);
    assert!(verify_clean(&mut Cursor::new(&nonzero_dims)).is_err());
}

#[test]
fn jpeg_progressive_strips_exif_and_com_between_scans() {
    let exif = tiff(&[(0x10f, 2, 6, b"Canon\0".to_vec())], false);
    let exif_seg = segment(0xe1, &[b"Exif\0\0".as_slice(), &exif].concat());
    let com_seg = segment(0xfe, b"between-scans");
    let sof2 = segment(0xc2, &[8, 0, 20, 0, 30, 1, 1, 0x11, 0]);
    let sos1 = [0xff, 0xda, 0, 8, 1, 1, 0, 0, 0, 0, 0x12, 0x34];
    let sos2 = [0xff, 0xda, 0, 8, 1, 1, 0, 1, 63, 0, 0x56, 0x78];

    let mut exif_only_between = vec![0xff, 0xd8];
    exif_only_between.extend(&sof2);
    exif_only_between.extend(sos1);
    exif_only_between.extend(&exif_seg);
    exif_only_between.extend(sos2);
    exif_only_between.extend([0xff, 0xd9]);
    assert!(verify_clean(&mut Cursor::new(&exif_only_between)).is_err());

    let mut input = vec![0xff, 0xd8];
    input.extend(&sof2);
    input.extend(sos1);
    input.extend(&exif_seg);
    input.extend(&com_seg);
    input.extend(sos2);
    input.extend([0xff, 0xd9]);
    assert!(verify_clean(&mut Cursor::new(&input)).is_err());

    let (cleaned, report) = strip_bytes(&input).unwrap();
    assert!(report.exif_removed);
    assert!(report.comment_removed);
    verify_clean(&mut Cursor::new(&cleaned)).unwrap();
    assert!(!cleaned.windows(5).any(|w| w == b"Canon"));
    assert!(!cleaned.windows(13).any(|w| w == b"between-scans"));
    assert!(cleaned.windows(sos1.len()).any(|w| w == sos1));
    assert!(cleaned.windows(sos2.len()).any(|w| w == sos2));
}

#[test]
fn jpeg_padded_ff_metadata_and_icc_segments_are_handled() {
    let exif = tiff(
        &[
            (0x10f, 2, 6, b"Canon\0".to_vec()),
            (0x112, 3, 1, vec![6, 0]),
        ],
        false,
    );
    let exif_seg = segment(0xe1, &[b"Exif\0\0".as_slice(), &exif].concat());
    let icc_payload = [b"ICC_PROFILE\0\x01\x01".as_slice(), &valid_icc_profile(128)].concat();
    let icc_seg = segment(0xe2, &icc_payload);
    let com_seg = segment(0xfe, b"padded-comment");

    let mut input = vec![0xff, 0xd8];
    input.push(0xff);
    input.extend(&exif_seg);
    input.extend([0xff, 0xff]);
    input.extend(&icc_seg);
    input.push(0xff);
    input.extend(&com_seg);
    input.extend(&jpeg(&[], "")[2..]);

    assert!(verify_clean(&mut Cursor::new(&input)).is_err());

    let (cleaned, report) = strip_bytes(&input).unwrap();
    assert!(report.exif_removed);
    assert!(report.comment_removed);
    assert_eq!(report.orientation_preserved, Some(6));
    verify_clean(&mut Cursor::new(&cleaned)).unwrap();
    assert!(cleaned.windows(icc_payload.len()).any(|w| w == icc_payload));
    assert!(!cleaned.windows(5).any(|w| w == b"Canon"));
    assert!(!cleaned.windows(14).any(|w| w == b"padded-comment"));
}

#[test]
fn jpeg_trailing_data_truncated_at_eoi() {
    let video = [
        box_bytes(*b"ftyp", b"isom\0\0\0\0isom"),
        box_bytes(*b"moov", &[]),
        box_bytes(*b"mdat", &[0x55; 256]),
    ]
    .concat();
    let xml = format!(
        r#"<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="{}"><rdf:Description xmlns:Camera="{}" xmlns:Container="{}" xmlns:Item="{}" Camera:MotionPhoto="1" Camera:MotionPhotoVersion="1"><Container:Directory><rdf:Seq><rdf:li rdf:parseType="Resource"><Container:Item Item:Mime="image/jpeg" Item:Semantic="Primary" Item:Padding="4"/></rdf:li><rdf:li rdf:parseType="Resource"><Container:Item Item:Mime="video/mp4" Item:Semantic="MotionPhoto" Item:Length="{}"/></rdf:li></rdf:Seq></Container:Directory></rdf:Description></rdf:RDF></x:xmpmeta>"#,
        namespace::RDF,
        namespace::CAMERA,
        namespace::CONTAINER,
        namespace::ITEM,
        video.len()
    );
    let mut motion_input = jpeg(&[], &xml);
    motion_input.extend([0; 4]);
    motion_input.extend(&video);
    assert!(read(&motion_input, Mode::Summary).motion_video.is_some());

    let (cleaned_motion, report) = strip_bytes(&motion_input).unwrap();
    assert!(report.motion_video_removed);
    assert!(report.xmp_removed);
    verify_clean(&mut Cursor::new(&cleaned_motion)).unwrap();
    let meta = read(&cleaned_motion, Mode::Details);
    assert_eq!(meta.motion_video, None);
    assert!(meta.xmp.is_empty());
    assert!(cleaned_motion.ends_with(b"\xff\xd9"));
    assert!(!cleaned_motion.windows(4).any(|w| w == b"ftyp"));

    let bare = jpeg(&[], "");
    let mut with_trailer = bare.clone();
    with_trailer.extend_from_slice(b"arbitrary-vendor-trailer\x00\x01");
    let (cleaned_trailer, _) = strip_bytes(&with_trailer).unwrap();
    verify_clean(&mut Cursor::new(&cleaned_trailer)).unwrap();
    assert_eq!(cleaned_trailer, bare);
}

#[test]
fn png_strips_metadata_chunks_and_fails_closed_on_non_1_orientation() {
    let ihdr = [0, 0, 0, 4, 0, 0, 0, 4, 8, 2, 0, 0, 0];
    let exif_ok = tiff(
        &[
            (0x10f, 2, 6, b"Nikon\0".to_vec()),
            (0x112, 3, 1, vec![1, 0]),
        ],
        false,
    );
    let compressed_icc = miniz_oxide::deflate::compress_to_vec_zlib(&valid_icc_profile(128), 6);
    let bytes = [
        b"\x89PNG\r\n\x1a\n".to_vec(),
        png_chunk(*b"IHDR", &ihdr),
        png_chunk(
            *b"iCCP",
            &[b"Photoshop ICC profile\0\0".as_slice(), &compressed_icc].concat(),
        ),
        png_chunk(*b"cICP", &[1, 13, 0, 1]),
        png_chunk(*b"mDCV", &[0; 24]),
        png_chunk(*b"mDCv", &[0; 24]),
        png_chunk(*b"cLLI", &[0; 8]),
        png_chunk(*b"cLLi", &[0; 8]),
        png_chunk(*b"pHYs", &[0, 0, 0x0b, 0x13, 0, 0, 0x0b, 0x13, 1]),
        png_chunk(*b"eXIf", &exif_ok),
        png_chunk(*b"caBX", b"c2pa-manifest"),
        png_chunk(*b"prVt", b"vendor-private"),
        png_chunk(*b"tEXt", b"Author\0Alice"),
        png_chunk(
            *b"zTXt",
            &[
                b"Comment\0\0".to_vec(),
                miniz_oxide::deflate::compress_to_vec_zlib(b"Secret", 6),
            ]
            .concat(),
        ),
        png_chunk(*b"iTXt", b"XML:com.adobe.xmp\0\0\0\0\0<x/>"),
        png_chunk(*b"tIME", &[0x07, 0xe9, 5, 10, 12, 0, 0]),
        png_chunk(*b"IDAT", &[1, 2, 3, 4]),
        png_chunk(*b"IEND", &[]),
    ]
    .concat();

    let (cleaned, report) = strip_bytes(&bytes).unwrap();
    assert_eq!(report.format, Format::Png);
    assert!(report.exif_removed);
    assert!(report.jumbf_removed);
    assert!(report.png_text_or_time_removed);
    verify_clean(&mut Cursor::new(&cleaned)).unwrap();
    for kept in [
        b"iCCP", b"cICP", b"mDCV", b"mDCv", b"cLLI", b"cLLi", b"pHYs",
    ] {
        assert!(cleaned.windows(4).any(|w| w == kept));
    }
    for dropped in [b"caBX", b"prVt", b"tIME", b"eXIf"] {
        assert!(!cleaned.windows(4).any(|w| w == dropped));
    }
    assert!(!cleaned.windows(5).any(|w| w == b"Nikon"));
    let rewritten_iccp_payload = [b"icc\0\0".as_slice(), &compressed_icc].concat();
    assert!(
        cleaned
            .windows(rewritten_iccp_payload.len())
            .any(|w| w == rewritten_iccp_payload)
    );

    for bad_chunk in [*b"caBX", *b"prVt"] {
        let with_bad = [
            b"\x89PNG\r\n\x1a\n".to_vec(),
            png_chunk(*b"IHDR", &ihdr),
            png_chunk(bad_chunk, b"payload"),
            png_chunk(*b"IEND", &[]),
        ]
        .concat();
        assert!(verify_clean(&mut Cursor::new(&with_bad)).is_err());
    }

    let exif_rotated = tiff(&[(0x112, 3, 1, vec![6, 0])], false);
    let rotated_png = [
        b"\x89PNG\r\n\x1a\n".to_vec(),
        png_chunk(*b"IHDR", &ihdr),
        png_chunk(*b"eXIf", &exif_rotated),
        png_chunk(*b"IEND", &[]),
    ]
    .concat();
    assert!(matches!(
        strip_bytes(&rotated_png),
        Err(Error::Unsupported("PNG EXIF orientation"))
    ));
}

#[test]
fn webp_strips_exif_xmp_and_updates_riff_size_and_vp8x_flags() {
    let exif = tiff(&[(0x10f, 2, 5, b"Sony\0".to_vec())], false);
    let packet = xmp("<d:description>Location note</d:description>");
    let mut vp8x = [0u8; 10];
    vp8x[0] = 0x20 | 0x08 | 0x04; // ICC + EXIF + XMP
    let body = [
        b"WEBP".to_vec(),
        webp_chunk(*b"VP8X", &vp8x),
        webp_chunk(*b"ICCP", &valid_icc_profile(128)),
        webp_chunk(*b"VP8 ", &[0, 0, 0, 0x9d, 1, 0x2a, 4, 0, 4, 0]),
        webp_chunk(*b"EXIF", &exif),
        webp_chunk(*b"XMP ", packet.as_bytes()),
        webp_chunk(*b"C2PA", b"c2pa-manifest"),
        webp_chunk(*b"PRVT", b"vendor-private"),
    ]
    .concat();
    let input = [
        b"RIFF".to_vec(),
        (body.len() as u32).to_le_bytes().to_vec(),
        body,
    ]
    .concat();

    let (cleaned, report) = strip_bytes(&input).unwrap();
    assert_eq!(report.format, Format::Webp);
    assert!(report.exif_removed);
    assert!(report.xmp_removed);
    assert!(report.jumbf_removed);
    verify_clean(&mut Cursor::new(&cleaned)).unwrap();

    let riff_size = u32::from_le_bytes(cleaned[4..8].try_into().unwrap()) as usize;
    assert_eq!(riff_size + 8, cleaned.len());
    assert_eq!(cleaned[20], 0x20);
    assert!(cleaned.windows(4).any(|w| w == b"ICCP"));
    assert!(!cleaned.windows(4).any(|w| w == b"C2PA"));
    assert!(!cleaned.windows(4).any(|w| w == b"PRVT"));

    for bad_chunk in [*b"C2PA", *b"PRVT"] {
        let bad_body = [
            b"WEBP".to_vec(),
            webp_chunk(*b"VP8 ", &[0, 0, 0, 0x9d, 1, 0x2a, 4, 0, 4, 0]),
            webp_chunk(bad_chunk, b"payload"),
        ]
        .concat();
        let bad_webp = [
            b"RIFF".to_vec(),
            (bad_body.len() as u32).to_le_bytes().to_vec(),
            bad_body,
        ]
        .concat();
        assert!(verify_clean(&mut Cursor::new(&bad_webp)).is_err());
    }
}

#[test]
fn unsupported_formats_fail_closed() {
    let heic = heif(
        &tiff(&[(0x10f, 2, 6, b"Apple\0".to_vec())], false),
        0,
        false,
    );
    let heif_mif1 = box_bytes(*b"ftyp", b"mif1\0\0\0\0heic");
    let avif = box_bytes(*b"ftyp", b"avif\0\0\0\0mif1avif");
    let gif = b"GIF89a\x01\0\x01\0\0\0\0;";
    let tiff_raw = tiff(&[(0x10f, 2, 6, b"Canon\0".to_vec())], false);
    let jxl = b"\xff\x0a\x00\x00\x00\x00";

    for bytes in [
        heic.as_slice(),
        heif_mif1.as_slice(),
        avif.as_slice(),
        gif.as_slice(),
        tiff_raw.as_slice(),
        jxl.as_slice(),
    ] {
        assert!(matches!(strip_bytes(bytes), Err(Error::Unsupported(_))));
        assert!(matches!(
            verify_clean(&mut Cursor::new(bytes)),
            Err(Error::Unsupported(_))
        ));
    }
}

#[test]
fn verify_clean_catches_each_kind_of_leftover() {
    let rational = |n: u32, d: u32| [n.to_le_bytes(), d.to_le_bytes()].concat();

    let gps = child_ifd(
        0x8825,
        tiff(
            &[
                (1, 2, 2, b"N\0".to_vec()),
                (2, 5, 3, rational(10, 1).repeat(3)),
                (3, 2, 2, b"E\0".to_vec()),
                (4, 5, 3, rational(20, 1).repeat(3)),
            ],
            false,
        ),
    );
    assert!(verify_clean(&mut Cursor::new(jpeg(&gps, ""))).is_err());

    let date_exif = tiff(&[(0x132, 2, 20, b"2025:01:01 00:00:00\0".to_vec())], false);
    assert!(verify_clean(&mut Cursor::new(jpeg(&date_exif, ""))).is_err());

    let camera_exif = tiff(&[(0x10f, 2, 6, b"Leica\0".to_vec())], false);
    assert!(verify_clean(&mut Cursor::new(jpeg(&camera_exif, ""))).is_err());

    let serial_exif = child_ifd(0x8769, tiff(&[(0xa431, 2, 7, b"999999\0".to_vec())], false));
    assert!(verify_clean(&mut Cursor::new(jpeg(&serial_exif, ""))).is_err());

    let iptc_jpeg = [
        vec![0xff, 0xd8],
        segment(0xed, b"Photoshop 3.0\08BIM\x04\x0c\0\0\0\0\0\x02\0\0"),
        jpeg(&[], "")[2..].to_vec(),
    ]
    .concat();
    assert!(verify_clean(&mut Cursor::new(&iptc_jpeg)).is_err());

    let bad_xmp = xmp("<d:description>Leaked</d:description>");
    assert!(verify_clean(&mut Cursor::new(jpeg(&[], &bad_xmp))).is_err());
    let hdrgm_xmp = format!(
        r#"<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="{}"><rdf:Description xmlns:hdrgm="http://ns.adobe.com/hdr-gain-map/1.0/" hdrgm:Version="1.0"/></rdf:RDF></x:xmpmeta>"#,
        namespace::RDF
    );
    assert!(verify_clean(&mut Cursor::new(jpeg(&[], &hdrgm_xmp))).is_err());
    let empty_xmp = format!(
        r#"<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="{}"/></x:xmpmeta>"#,
        namespace::RDF
    );
    assert!(verify_clean(&mut Cursor::new(jpeg(&[], &empty_xmp))).is_err());

    let video = [
        box_bytes(*b"ftyp", b"isom\0\0\0\0isom"),
        box_bytes(*b"moov", &[]),
        box_bytes(*b"mdat", &[0; 64]),
    ]
    .concat();
    let motion_xmp = xmp(&format!(
        r#"<c:MotionPhoto xmlns:c="{}">1</c:MotionPhoto><c:MicroVideoOffset xmlns:c="{}">{}</c:MicroVideoOffset>"#,
        namespace::CAMERA,
        namespace::CAMERA,
        video.len()
    ));
    let mut motion_jpeg = jpeg(&[], &motion_xmp);
    motion_jpeg.extend(&video);
    assert!(verify_clean(&mut Cursor::new(&motion_jpeg)).is_err());

    let bare_jpeg = jpeg(&[], "");
    assert!(
        verify_clean(&mut Cursor::new(
            [bare_jpeg.as_slice(), b"tail".as_slice()].concat()
        ))
        .is_err()
    );
    assert!(
        verify_clean(&mut Cursor::new(
            [bare_jpeg.as_slice(), [0u8].as_slice()].concat()
        ))
        .is_err()
    );
    assert!(
        verify_clean(&mut Cursor::new(
            [bare_jpeg.as_slice(), bare_jpeg.as_slice()].concat()
        ))
        .is_err()
    );

    let mpf_jpeg = [
        vec![0xff, 0xd8],
        build_mpf(100, 92, 10),
        bare_jpeg[2..].to_vec(),
    ]
    .concat();
    assert!(verify_clean(&mut Cursor::new(&mpf_jpeg)).is_err());
    let iso_jpeg = [
        vec![0xff, 0xd8],
        segment(0xe2, b"urn:iso:std:iso:ts:21496:-1\0\0\0"),
        bare_jpeg[2..].to_vec(),
    ]
    .concat();
    assert!(verify_clean(&mut Cursor::new(&iso_jpeg)).is_err());

    let clean_jpeg = jpeg(&tiff(&[(0x112, 3, 1, vec![6, 0])], false), "");
    assert!(verify_clean(&mut Cursor::new(&clean_jpeg)).is_ok());

    assert!(verify_clean(&mut Cursor::new(&bare_jpeg)).is_ok());

    let clean_meta = read(&clean_jpeg, Mode::Details);
    assert_eq!(clean_meta.tags.len(), 1);
    assert_eq!(clean_meta.tags[0].ifd, Ifd::Image(0));
    assert_eq!(clean_meta.tags[0].id, 0x112);

    let orient_seg = segment(
        0xe1,
        &[
            b"Exif\0\0".as_slice(),
            &tiff(&[(0x112, 3, 1, vec![6, 0])], false),
        ]
        .concat(),
    );
    let dup_exif_jpeg = [
        vec![0xff, 0xd8],
        orient_seg.clone(),
        orient_seg,
        bare_jpeg[2..].to_vec(),
    ]
    .concat();
    assert!(verify_clean(&mut Cursor::new(&dup_exif_jpeg)).is_err());

    let mut padded_exif = [
        b"Exif\0\0".as_slice(),
        &tiff(&[(0x112, 3, 1, vec![6, 0])], false),
    ]
    .concat();
    padded_exif.extend_from_slice(b"secret-trailer");
    let oversized_exif_jpeg = [
        vec![0xff, 0xd8],
        segment(0xe1, &padded_exif),
        bare_jpeg[2..].to_vec(),
    ]
    .concat();
    assert!(verify_clean(&mut Cursor::new(&oversized_exif_jpeg)).is_err());
}

#[test]
fn strip_file_removes_metadata_verifies_and_cleans_up_on_error() {
    let dir = tempdir().unwrap();
    let input = dir.path().join("in.jpg");
    let output = dir.path().join("out.jpg");
    let exif = tiff(&[(0x10f, 2, 6, b"Canon\0".to_vec())], false);
    fs::write(&input, jpeg(&exif, "")).unwrap();

    let report = strip_file(&input, &output).unwrap();
    assert!(report.exif_removed);
    let cleaned = fs::read(&output).unwrap();
    assert!(!cleaned.windows(5).any(|w| w == b"Canon"));
    verify_clean(&mut Cursor::new(&cleaned)).unwrap();

    let bad_in = dir.path().join("bad.gif");
    let bad_out = dir.path().join("bad_out.gif");
    fs::write(&bad_in, b"GIF89a\x01\0\x01\0\0\0\0;").unwrap();
    let err = strip_file(&bad_in, &bad_out).unwrap_err();
    assert!(matches!(err, Error::Unsupported(_)));
    assert!(!bad_out.exists());
}

#[test]
fn strip_file_ultra_hdr_drops_gain_map_and_keeps_orientation_and_icc() {
    let dir = tempdir().unwrap();
    let input = dir.path().join("ultrahdr.jpg");
    let output = dir.path().join("out.jpg");
    let bare = jpeg(&[], "");
    let gain_map = jpeg(&[], "");
    let icc = segment(
        0xe2,
        &[b"ICC_PROFILE\0\x01\x01".as_slice(), &valid_icc_profile(128)].concat(),
    );
    let orient = tiff(&[(0x112, 3, 1, vec![6, 0])], false);
    let hdr_xmp = xmp(
        r#"<c:Container xmlns:c="http://ns.google.com/photos/1.0/container/"/><hdrgm:Version xmlns:hdrgm="http://ns.adobe.com/hdr-gain-map/1.0/">1.0</hdrgm:Version>"#,
    );
    let mut bytes = vec![0xff, 0xd8];
    bytes.extend(segment(0xe1, &[b"Exif\0\0".as_slice(), &orient].concat()));
    bytes.extend(segment(
        0xe1,
        &[
            b"http://ns.adobe.com/xap/1.0/\0".as_slice(),
            hdr_xmp.as_bytes(),
        ]
        .concat(),
    ));
    bytes.extend(icc);
    bytes.extend(build_mpf(100, 92, gain_map.len() as u32));
    bytes.extend(segment(0xe2, b"urn:iso:std:iso:ts:21496:-1\0\0\0"));
    bytes.extend(&bare[2..]);
    bytes.extend(&gain_map);
    fs::write(&input, bytes).unwrap();

    let report = strip_file(&input, &output).unwrap();
    assert_eq!(report.orientation_preserved, Some(6));
    assert!(report.xmp_removed);
    let cleaned = fs::read(&output).unwrap();
    verify_clean(&mut Cursor::new(&cleaned)).unwrap();
    assert!(cleaned.ends_with(b"\xff\xd9"));
    assert!(!cleaned.windows(4).any(|w| w == b"MPF\0"));
    assert!(!cleaned.windows(5).any(|w| w == b"hdrgm"));
    assert!(!cleaned.windows(10).any(|w| w == b"urn:iso:st"));
}

#[test]
fn strip_rejects_unexpected_ff00_and_unparseable_jpeg_exif() {
    let bare = jpeg(&[], "");
    let mut ff00 = vec![0xff, 0xd8, 0xff, 0x00];
    ff00.extend_from_slice(&bare[2..]);
    assert!(matches!(strip_bytes(&ff00), Err(Error::Malformed(_))));

    let bad_exif = [
        vec![0xff, 0xd8],
        segment(0xe1, b"Exif\0\0II\x00\x00bad"),
        bare[2..].to_vec(),
    ]
    .concat();
    assert!(matches!(strip_bytes(&bad_exif), Err(Error::Malformed(_))));
}

#[test]
fn strip_file_rejects_same_input_and_output_without_modifying_file() {
    let dir = tempdir().unwrap();
    let file = dir.path().join("photo.jpg");
    let original = jpeg(&tiff(&[(0x10f, 2, 6, b"Canon\0".to_vec())], false), "");
    fs::write(&file, &original).unwrap();

    let err = strip_file(&file, &file).unwrap_err();
    assert!(matches!(err, Error::Io(_)));
    assert_eq!(fs::read(&file).unwrap(), original);
}

#[test]
fn jpeg_keeps_canonical_adobe_app14_and_strips_noncanonical() {
    let bare = jpeg(&[], "");
    let canonical_adobe = b"Adobe\0\x64\0\0\0\0\x01";
    let with_canonical = [
        vec![0xff, 0xd8],
        segment(0xee, canonical_adobe),
        bare[2..].to_vec(),
    ]
    .concat();
    let (cleaned, _) = strip_bytes(&with_canonical).unwrap();
    verify_clean(&mut Cursor::new(&cleaned)).unwrap();
    assert!(cleaned.windows(12).any(|w| w == canonical_adobe));

    let noncanonical_adobe = b"Adobe\0\x64\0\0\0\0\x01private";
    let with_noncanonical = [
        vec![0xff, 0xd8],
        segment(0xee, noncanonical_adobe),
        bare[2..].to_vec(),
    ]
    .concat();
    assert!(verify_clean(&mut Cursor::new(&with_noncanonical)).is_err());

    let (stripped_noncanonical, _) = strip_bytes(&with_noncanonical).unwrap();
    verify_clean(&mut Cursor::new(&stripped_noncanonical)).unwrap();
    assert!(!stripped_noncanonical.windows(5).any(|w| w == b"Adobe"));
}

#[test]
fn jpeg_icc_validates_multichunk_and_drops_malformed_payloads() {
    let bare = jpeg(&[], "");
    let profile = valid_icc_profile(200);
    let (part1, part2) = profile.split_at(100);
    let chunk1 = [b"ICC_PROFILE\0\x01\x02".as_slice(), part1].concat();
    let chunk2 = [b"ICC_PROFILE\0\x02\x02".as_slice(), part2].concat();
    let with_multichunk_icc = [
        vec![0xff, 0xd8],
        segment(0xe2, &chunk1),
        segment(0xe2, &chunk2),
        bare[2..].to_vec(),
    ]
    .concat();
    let (cleaned, _) = strip_bytes(&with_multichunk_icc).unwrap();
    verify_clean(&mut Cursor::new(&cleaned)).unwrap();
    assert!(cleaned.windows(chunk1.len()).any(|w| w == chunk1));
    assert!(cleaned.windows(chunk2.len()).any(|w| w == chunk2));

    let mut smuggled = valid_icc_profile(128);
    smuggled.extend_from_slice(b"secret-trailer");
    let bad_icc_cases = [
        [b"ICC_PROFILE\0\x01\x01".as_slice(), &smuggled].concat(),
        [b"ICC_PROFILE\0\x01\x01".as_slice(), b"fake-icc"].concat(),
        [b"ICC_PROFILE\0\x01\x02".as_slice(), part1].concat(),
    ];
    for bad_payload in bad_icc_cases {
        let with_bad = [
            vec![0xff, 0xd8],
            segment(0xe2, &bad_payload),
            bare[2..].to_vec(),
        ]
        .concat();
        assert!(verify_clean(&mut Cursor::new(&with_bad)).is_err());

        let (stripped, _) = strip_bytes(&with_bad).unwrap();
        verify_clean(&mut Cursor::new(&stripped)).unwrap();
        assert!(!stripped.windows(12).any(|w| w == b"ICC_PROFILE\0"));
    }
}

#[test]
fn webp_anmf_allows_frame_bitstreams_and_rejects_nested_metadata_chunks() {
    let frame_header = [0u8; 16];
    let vp8l = webp_chunk(*b"VP8L", &[0x2f, 0, 0, 0, 0, 0, 0, 0]);
    let valid_anmf = [frame_header.as_slice(), &vp8l].concat();
    let mut vp8x = [0u8; 10];
    vp8x[0] = 0x02;
    let valid_body = [
        b"WEBP".to_vec(),
        webp_chunk(*b"VP8X", &vp8x),
        webp_chunk(*b"ANIM", &[0; 6]),
        webp_chunk(*b"ANMF", &valid_anmf),
    ]
    .concat();
    let valid_webp = [
        b"RIFF".to_vec(),
        (valid_body.len() as u32).to_le_bytes().to_vec(),
        valid_body,
    ]
    .concat();
    let (cleaned, _) = strip_bytes(&valid_webp).unwrap();
    verify_clean(&mut Cursor::new(&cleaned)).unwrap();

    for nested_bad in [
        webp_chunk(*b"EXIF", b"hidden-exif"),
        webp_chunk(*b"XMP ", b"hidden-xmp"),
        webp_chunk(*b"PRVT", b"hidden-prvt"),
    ] {
        let bad_anmf = [frame_header.as_slice(), &vp8l, &nested_bad].concat();
        let bad_body = [
            b"WEBP".to_vec(),
            webp_chunk(*b"VP8X", &vp8x),
            webp_chunk(*b"ANIM", &[0; 6]),
            webp_chunk(*b"ANMF", &bad_anmf),
        ]
        .concat();
        let bad_webp = [
            b"RIFF".to_vec(),
            (bad_body.len() as u32).to_le_bytes().to_vec(),
            bad_body,
        ]
        .concat();
        assert!(strip_bytes(&bad_webp).is_err());
        assert!(verify_clean(&mut Cursor::new(&bad_webp)).is_err());
    }
}

#[test]
fn strip_extension_detects_supported_and_unsupported_formats() {
    let dir = tempdir().unwrap();
    let jpg_path = dir.path().join("photo.bin");
    fs::write(&jpg_path, jpeg(&[], "")).unwrap();
    assert_eq!(strip_extension(&jpg_path).unwrap(), Some(".jpg"));

    let png_path = dir.path().join("image.bin");
    fs::write(&png_path, b"\x89PNG\r\n\x1a\nxxxx").unwrap();
    assert_eq!(strip_extension(&png_path).unwrap(), Some(".png"));

    let webp_path = dir.path().join("image.webp");
    fs::write(&webp_path, b"RIFF\x04\0\0\0WEBP").unwrap();
    assert_eq!(strip_extension(&webp_path).unwrap(), Some(".webp"));

    let gif_path = dir.path().join("anim.gif");
    fs::write(&gif_path, b"GIF89a\x01\0\x01\0\0\0\0;").unwrap();
    assert_eq!(strip_extension(&gif_path).unwrap(), None);
}

#[test]
fn png_and_webp_drop_malformed_icc_profiles_and_verify_clean_rejects_them() {
    let ihdr = [0, 0, 0, 4, 0, 0, 0, 4, 8, 2, 0, 0, 0];
    let mut smuggled_icc = valid_icc_profile(128);
    smuggled_icc.extend_from_slice(b"secret-trailer");
    let compressed_smuggled = [
        b"sRGB\0\0".as_slice(),
        &miniz_oxide::deflate::compress_to_vec_zlib(&smuggled_icc, 6),
    ]
    .concat();

    for bad_iccp in [
        b"icc\0\0not-zlib".as_slice(),
        compressed_smuggled.as_slice(),
    ] {
        let png = [
            b"\x89PNG\r\n\x1a\n".to_vec(),
            png_chunk(*b"IHDR", &ihdr),
            png_chunk(*b"iCCP", bad_iccp),
            png_chunk(*b"IDAT", &[1, 2, 3, 4]),
            png_chunk(*b"IEND", &[]),
        ]
        .concat();
        assert!(verify_clean(&mut Cursor::new(&png)).is_err());

        let (cleaned, _) = strip_bytes(&png).unwrap();
        verify_clean(&mut Cursor::new(&cleaned)).unwrap();
        assert!(!cleaned.windows(4).any(|w| w == b"iCCP"));
    }

    let valid_compressed = miniz_oxide::deflate::compress_to_vec_zlib(&valid_icc_profile(128), 6);
    let rewritten_iccp = [b"icc\0\0".as_slice(), &valid_compressed].concat();
    let noncanonical_name_png = [
        b"\x89PNG\r\n\x1a\n".to_vec(),
        png_chunk(*b"IHDR", &ihdr),
        png_chunk(
            *b"iCCP",
            &[b"Camera Profile\0\0".as_slice(), &valid_compressed].concat(),
        ),
        png_chunk(*b"IDAT", &[1, 2, 3, 4]),
        png_chunk(*b"IEND", &[]),
    ]
    .concat();
    assert!(verify_clean(&mut Cursor::new(&noncanonical_name_png)).is_err());
    let (cleaned_png, _) = strip_bytes(&noncanonical_name_png).unwrap();
    verify_clean(&mut Cursor::new(&cleaned_png)).unwrap();
    assert!(
        cleaned_png
            .windows(rewritten_iccp.len())
            .any(|w| w == rewritten_iccp)
    );

    let duplicate_iccp_png = [
        b"\x89PNG\r\n\x1a\n".to_vec(),
        png_chunk(*b"IHDR", &ihdr),
        png_chunk(*b"iCCP", &rewritten_iccp),
        png_chunk(*b"iCCP", &rewritten_iccp),
        png_chunk(*b"IDAT", &[1, 2, 3, 4]),
        png_chunk(*b"IEND", &[]),
    ]
    .concat();
    assert!(verify_clean(&mut Cursor::new(&duplicate_iccp_png)).is_err());
    let (deduped_png, _) = strip_bytes(&duplicate_iccp_png).unwrap();
    verify_clean(&mut Cursor::new(&deduped_png)).unwrap();
    assert_eq!(deduped_png.windows(4).filter(|w| *w == b"iCCP").count(), 1);

    let mut vp8x = [0u8; 10];
    vp8x[0] = 0x20;
    for bad_iccp in [b"fake-icc".as_slice(), smuggled_icc.as_slice()] {
        let body = [
            b"WEBP".to_vec(),
            webp_chunk(*b"VP8X", &vp8x),
            webp_chunk(*b"ICCP", bad_iccp),
            webp_chunk(*b"VP8 ", &[0, 0, 0, 0x9d, 1, 0x2a, 4, 0, 4, 0]),
        ]
        .concat();
        let webp = [
            b"RIFF".to_vec(),
            (body.len() as u32).to_le_bytes().to_vec(),
            body,
        ]
        .concat();
        assert!(verify_clean(&mut Cursor::new(&webp)).is_err());

        let (cleaned, _) = strip_bytes(&webp).unwrap();
        verify_clean(&mut Cursor::new(&cleaned)).unwrap();
        assert!(!cleaned.windows(4).any(|w| w == b"ICCP"));
        assert_eq!(cleaned[20] & 0x20, 0);
    }
}
