use std::{fs::File, path::Path};

use ente_exif::{
    CaptureDateTime, DateTimePrecision, Dimensions, Error, Limits, Location, Mode, VideoRange,
};

#[derive(Debug)]
pub struct PhotoMetadata {
    pub dimensions: Option<Dimensions>,
    pub capture_date_time: Option<CaptureDateTime>,
    pub location: Option<Location>,
    pub motion_video: Option<VideoRange>,
    pub is_panorama: bool,
}

pub fn read_photo_metadata(path: impl AsRef<Path>) -> Result<PhotoMetadata, Error> {
    let metadata = ente_exif::read(&mut File::open(path)?, Mode::Summary, Limits::default())?;
    Ok(PhotoMetadata {
        dimensions: metadata.display_dimensions(),
        motion_video: metadata.motion_video,
        is_panorama: metadata.is_panorama(),
        capture_date_time: metadata.capture_date_time_with(|date| {
            date.precision == DateTimePrecision::Second
                && date.timestamp_micros != Some(0)
                && !(date.offset_time.is_none() && date.date_time == "1970-01-01T00:00:00")
                && date.date_time != "4501-01-01T00:00:00"
        }),
        location: metadata
            .exif_location()
            .filter(|location| location.latitude != 0.0 || location.longitude != 0.0)
            .or_else(|| metadata.xmp_location()),
    })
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
pub fn capture_day_micros(
    date_time: Option<&str>,
    creation_time: Option<i64>,
    utc_offset_seconds: Option<i32>,
) -> Option<i64> {
    const DAY_MICROS: i64 = 86_400_000_000;
    let timestamp = date_time.and_then(wall_clock_micros).or_else(|| {
        let creation_time = creation_time.filter(|&timestamp| timestamp != 0)?;
        creation_time.checked_add(i64::from(utc_offset_seconds?) * 1_000_000)
    })?;
    timestamp.checked_sub(timestamp.rem_euclid(DAY_MICROS))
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

#[cfg(all(test, not(target_arch = "wasm32")))]
mod tests {
    use super::{capture_day_micros, wall_clock_micros};

    #[test]
    fn capture_day_preserves_the_recorded_calendar_date() {
        let midnight = wall_clock_micros("2026-07-04T00:00:00");
        let creation_time = wall_clock_micros("2026-07-04T01:00:00");
        let offset = Some(-7 * 3600);
        let fallback = wall_clock_micros("2026-07-03T00:00:00");
        assert!(midnight.is_some());
        for recorded in ["2026-07-04T00:15:00", "2026-07-04T00:15:00.012+09:00"] {
            assert_eq!(
                capture_day_micros(Some(recorded), creation_time, offset),
                midnight
            );
        }
        for invalid in ["2026-07-04", "2026-02-30T00:15:00", "2026-07-04T25:00:00Z"] {
            assert_eq!(
                capture_day_micros(Some(invalid), creation_time, offset),
                fallback
            );
        }
        assert_eq!(capture_day_micros(None, creation_time, offset), fallback);
        assert_eq!(capture_day_micros(None, None, None), None);
    }
}
