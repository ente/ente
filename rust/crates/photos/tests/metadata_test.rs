use std::io::Write;

use ente_exif::{DateTimeSource, Dimensions, Location, namespace};
use ente_photos::metadata::{PhotoMetadata, megapixels, photo_local_time, read_photo_metadata};

type TestResult<T = ()> = Result<T, Box<dyn std::error::Error>>;

#[test]
fn megapixels_rounds_to_tenths_for_known_dimensions() {
    assert_eq!(megapixels(Some(1000), Some(1049)), Some(1.0));
    assert_eq!(megapixels(Some(1000), Some(1050)), Some(1.1));
    assert_eq!(megapixels(Some(64), Some(48)), Some(0.0));
    assert_eq!(megapixels(Some(80_000), Some(60_000)), Some(4800.0));
    assert_eq!(megapixels(None, Some(3000)), None);
    assert_eq!(megapixels(Some(4000), Some(0)), None);
    assert_eq!(megapixels(Some(-1), Some(3000)), None);
    assert_eq!(megapixels(Some(4000), Some(-1)), None);
}

#[test]
fn photo_local_time_reads_date_time_and_falls_back_to_the_shifted_instant() {
    let creation_time = 1_686_799_200_000_000;
    let fallback = creation_time + 3_600_000_000;
    for (date_time, expected) in [
        (Some("2024-01-05T19:46:12"), 1_704_483_972_000_000),
        (Some("2024-01-05T19:46:12.250+05:30"), 1_704_483_972_250_000),
        (Some("2024:01:05 19:46:12"), 1_704_483_972_000_000),
        (None, fallback),
        (Some("2024-01-05"), fallback),
        (Some("not a date"), fallback),
    ] {
        assert_eq!(
            photo_local_time(creation_time, date_time, 3600),
            expected,
            "{date_time:?}"
        );
    }
}

#[test]
fn reads_display_dimensions_capture_time_and_xmp_location() -> TestResult {
    let properties = r#"tiff:Orientation="6" exif:DateTimeOriginal="2024-01-01T12:00:00.123456-00:30"
        exif:GPSLatitude="40,30N" exif:GPSLongitude="74,15W""#;
    let metadata = read(properties)?;
    assert_eq!(
        metadata.dimensions,
        Some(Dimensions {
            width: 48,
            height: 64
        })
    );
    assert_eq!(
        metadata.capture_date_time.as_ref().map(|date| (
            date.date_time.as_str(),
            date.offset_time.as_deref(),
            date.timestamp_micros,
        )),
        Some((
            "2024-01-01T12:00:00.123456000",
            Some("-00:30"),
            Some(1_704_112_200_123_456),
        ))
    );
    assert_eq!(
        metadata.location,
        Some(Location {
            latitude: 40.5,
            longitude: -74.25
        })
    );
    Ok(())
}

#[test]
fn prefers_full_capture_times_and_skips_incomplete_dates_and_sentinels() -> TestResult {
    for (original, rejected) in [
        ("2004", true),
        ("2004-06", true),
        ("2004-06-15", true),
        ("2004-06-15T12:30Z", true),
        ("1970-01-01T00:00:00Z", true),
        ("1970-01-01T00:00:00", true),
        ("1970-01-01T00:00:01", false),
        ("1970-01-01T05:30:00+05:30", true),
        ("4501-01-01T00:00:00.000Z", true),
        ("4501-01-01T00:00:00+05:30", true),
        ("1970-01-01T00:00:00+05:30", false),
        ("1969-12-31T23:59:59Z", false),
        ("2024-01-01T12:00:00", false),
        ("2024-01-01T00:00:00Z", false),
        ("4501-01-02T00:00:00Z", false),
    ] {
        let metadata = read(&format!(
            r#"exif:DateTimeOriginal="{original}" xmp:CreateDate="2024-01-02T12:00:00Z""#
        ))?;
        let expected = if rejected {
            DateTimeSource::Xmp(namespace::XMP, "CreateDate")
        } else {
            DateTimeSource::Xmp(namespace::EXIF, "DateTimeOriginal")
        };
        assert_eq!(
            metadata.capture_date_time.as_ref().map(|d| d.source),
            Some(expected),
            "{original}"
        );
    }
    assert!(
        read(r#"exif:DateTimeOriginal="2004" xmp:CreateDate="2004-06-15""#)?
            .capture_date_time
            .is_none()
    );
    assert!(
        read(
            r#"exif:DateTimeOriginal="4501-01-01T00:00:00Z" xmp:CreateDate="1970-01-01T00:00:00Z""#
        )?
        .capture_date_time
        .is_none()
    );
    Ok(())
}

#[test]
fn minute_precision_capture_times_take_precedence_over_edits() -> TestResult {
    for source in ["xmp:CreateDate", "exif:DateTimeOriginal"] {
        let metadata = read(&format!(
            r#"{source}="2024-06-15T12:30+02:00" xmp:MetadataDate="2024-06-18T09:05:01+02:00""#
        ))?;
        let date = metadata.capture_date_time.ok_or("missing capture time")?;
        assert_eq!(date.date_time, "2024-06-15T12:30:00");
        assert_eq!(date.offset_time.as_deref(), Some("+02:00"));
        assert_eq!(date.precision, ente_exif::DateTimePrecision::Minute);
    }
    let local = read(r#"xmp:CreateDate="2024-06-15T12:30""#)?;
    let date = local.capture_date_time.ok_or("missing local time")?;
    assert_eq!(date.date_time, "2024-06-15T12:30:00");
    assert_eq!(date.timestamp_micros, None);
    Ok(())
}

#[test]
fn edit_times_require_seconds_as_a_capture_fallback() -> TestResult {
    for field in ["xmp:MetadataDate", "tiff:DateTime", "xmp:ModifyDate"] {
        let minute = read(&format!(r#"{field}="2024-06-15T12:30Z""#))?;
        assert!(minute.capture_date_time.is_none(), "{field}");
        let second = read(&format!(r#"{field}="2024-06-15T12:30:01Z""#))?;
        assert!(second.capture_date_time.is_some(), "{field}");
    }
    Ok(())
}

#[test]
fn reads_panorama_and_motion_video() -> TestResult {
    let plain = read("")?;
    assert!(!plain.is_panorama);
    assert_eq!(plain.motion_video, None);
    let video = b"\0\0\0\x10ftypisom\0\0\0\0\0\0\0\x08moov\0\0\0\x08mdat";
    let metadata = read_with_tail(
        r#"xmlns:GPano="http://ns.google.com/photos/1.0/panorama/"
            GPano:ProjectionType="equirectangular"
            xmlns:GCamera="http://ns.google.com/photos/1.0/camera/"
            GCamera:MicroVideoOffset="32""#,
        video,
    )?;
    assert!(metadata.is_panorama);
    assert!(
        metadata.motion_video.as_ref().is_some_and(|range| {
            range.start > 0 && range.end - range.start == video.len() as u64
        })
    );
    Ok(())
}

fn read(properties: &str) -> TestResult<PhotoMetadata> {
    read_with_tail(properties, &[])
}

fn read_with_tail(properties: &str, tail: &[u8]) -> TestResult<PhotoMetadata> {
    let xmp = format!(
        "http://ns.adobe.com/xap/1.0/\0<rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\"><rdf:Description xmlns:exif=\"http://ns.adobe.com/exif/1.0/\" xmlns:tiff=\"http://ns.adobe.com/tiff/1.0/\" xmlns:xmp=\"http://ns.adobe.com/xap/1.0/\" {properties}/></rdf:RDF>"
    );
    let mut file = tempfile::NamedTempFile::new()?;
    file.write_all(&[0xff, 0xd8, 0xff, 0xe1])?;
    file.write_all(&u16::try_from(xmp.len() + 2)?.to_be_bytes())?;
    file.write_all(xmp.as_bytes())?;
    file.write_all(&[
        0xff, 0xc0, 0, 11, 8, 0, 48, 0, 64, 1, 1, 0x11, 0, 0xff, 0xd9,
    ])?;
    file.write_all(tail)?;
    Ok(read_photo_metadata(file.path())?)
}
