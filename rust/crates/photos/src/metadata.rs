use std::{fs::File, path::Path};

use ente_exif::{
    CaptureDateTime, DateTimeKind, DateTimePrecision, DateTimeSource, Dimensions, Error, Limits,
    Location, Metadata, Mode, VideoRange,
};

#[derive(Debug)]
pub struct PhotoMetadata {
    pub dimensions: Option<Dimensions>,
    pub capture_date_time: Option<CaptureDateTime>,
    pub location: Option<Location>,
    pub motion_video: Option<VideoRange>,
    pub is_panorama: bool,
}

pub fn megapixels(width: Option<i64>, height: Option<i64>) -> Option<f64> {
    let (width, height) = (width?, height?);
    if width <= 0 || height <= 0 {
        return None;
    }
    let megapixels = width as f64 * height as f64 / 1_000_000.0;
    let tenths = (megapixels * 10.0).round() as i64;
    Some(tenths as f64 / 10.0)
}

pub fn read_photo_metadata(path: impl AsRef<Path>) -> Result<PhotoMetadata, Error> {
    let metadata = ente_exif::read(&mut File::open(path)?, Mode::Summary, Limits::default())?;
    Ok(PhotoMetadata {
        dimensions: metadata.display_dimensions(),
        motion_video: metadata.motion_video,
        is_panorama: metadata.is_panorama(),
        capture_date_time: capture_time(&metadata),
        location: metadata
            .exif_location()
            .filter(|location| location.latitude != 0.0 || location.longitude != 0.0)
            .or_else(|| metadata.xmp_location()),
    })
}

fn capture_time(metadata: &Metadata) -> Option<CaptureDateTime> {
    let mut minute = None;
    let precise = metadata.capture_date_time_with(|date| {
        if date.timestamp_micros == Some(0)
            || (date.offset_time.is_none() && date.date_time == "1970-01-01T00:00:00")
            || date.date_time == "4501-01-01T00:00:00"
        {
            return false;
        }
        let is_edit = matches!(
            date.source,
            DateTimeSource::Exif(DateTimeKind::Modified)
                | DateTimeSource::Xmp(_, "MetadataDate" | "DateTime" | "ModifyDate")
        );
        if !is_edit && date.precision == DateTimePrecision::Minute && minute.is_none() {
            minute = Some(date.clone());
        }
        date.precision == DateTimePrecision::Second && (!is_edit || minute.is_none())
    });
    precise.or(minute)
}

#[cfg(not(target_arch = "wasm32"))]
pub fn photo_local_time(
    creation_time: i64,
    local_date_time: Option<&str>,
    utc_offset_seconds: i32,
) -> i64 {
    local_date_time
        .and_then(wall_clock_micros)
        .unwrap_or(creation_time + i64::from(utc_offset_seconds) * 1_000_000)
}

#[cfg(not(target_arch = "wasm32"))]
pub(crate) fn wall_clock_micros(date_time: &str) -> Option<i64> {
    use ente_exif::DateTime;

    DateTime {
        offset_minutes: Some(0),
        ..DateTime::parse(date_time)?
    }
    .unix_micros()
}
