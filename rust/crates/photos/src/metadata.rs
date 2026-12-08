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
const MICROS_PER_SECOND: i64 = 1_000_000;
#[cfg(not(target_arch = "wasm32"))]
const QUARTER_HOUR_MICROS: i64 = 15 * 60 * MICROS_PER_SECOND;
#[cfg(not(target_arch = "wasm32"))]
const UTC_OFFSET_MICROS: std::ops::RangeInclusive<i64> =
    -12 * 3600 * MICROS_PER_SECOND..=14 * 3600 * MICROS_PER_SECOND;

#[cfg(not(target_arch = "wasm32"))]
pub fn photo_local_time(
    creation_time: i64,
    local_date_time: Option<&str>,
    offset_time: Option<&str>,
    edited_time: Option<i64>,
    utc_offset_seconds: i32,
) -> i64 {
    capture_wall_clock(local_date_time, offset_time, edited_time)
        .unwrap_or(creation_time + i64::from(utc_offset_seconds) * MICROS_PER_SECOND)
}

#[cfg(not(target_arch = "wasm32"))]
pub(crate) fn capture_wall_clock(
    local_date_time: Option<&str>,
    offset_time: Option<&str>,
    edited_time: Option<i64>,
) -> Option<i64> {
    let wall_clock = wall_clock_micros(local_date_time?)?;
    let is_capture_local = match edited_time.filter(|&time| time != 0) {
        Some(edited_time) => is_utc_offset(wall_clock.saturating_sub(edited_time)),
        None => offset_time != Some("Z"),
    };
    is_capture_local.then_some(wall_clock)
}

#[cfg(not(target_arch = "wasm32"))]
fn wall_clock_micros(date_time: &str) -> Option<i64> {
    use ente_exif::DateTime;

    DateTime {
        offset_minutes: Some(0),
        ..DateTime::parse(date_time)?
    }
    .unix_micros()
}

#[cfg(not(target_arch = "wasm32"))]
fn is_utc_offset(difference: i64) -> bool {
    let offset = difference
        .saturating_add(QUARTER_HOUR_MICROS / 2)
        .div_euclid(QUARTER_HOUR_MICROS)
        * QUARTER_HOUR_MICROS;
    UTC_OFFSET_MICROS.contains(&offset) && (difference - offset).abs() < MICROS_PER_SECOND
}

#[cfg(all(test, not(target_arch = "wasm32")))]
mod tests {
    use super::photo_local_time;

    const SECOND: i64 = 1_000_000;
    const HOUR: i64 = 3600 * SECOND;
    const CAPTURE_WALL_CLOCK: i64 = 1_700_000_000 * SECOND;
    const CAPTURE_DATE_TIME: &str = "2023-11-14T22:13:20";
    const DEVICE_OFFSET_SECONDS: i32 = 3600;

    fn local_time(offset_time: Option<&str>, edited_time: Option<i64>) -> i64 {
        photo_local_time(
            edited_time
                .filter(|&time| time != 0)
                .unwrap_or(CAPTURE_WALL_CLOCK - 3 * HOUR),
            Some(CAPTURE_DATE_TIME),
            offset_time,
            edited_time,
            DEVICE_OFFSET_SECONDS,
        )
    }

    fn device_local(instant: i64) -> i64 {
        instant + i64::from(DEVICE_OFFSET_SECONDS) * SECOND
    }

    #[test]
    fn unedited_files_trust_date_time_unless_it_was_stored_in_utc() {
        assert_eq!(local_time(None, None), CAPTURE_WALL_CLOCK);
        assert_eq!(local_time(Some("+05:30"), None), CAPTURE_WALL_CLOCK);
        assert_eq!(local_time(Some("+00:00"), None), CAPTURE_WALL_CLOCK);
        assert_eq!(
            local_time(Some("Z"), Some(0)),
            device_local(CAPTURE_WALL_CLOCK - 3 * HOUR)
        );
        assert_eq!(
            local_time(Some("Z"), None),
            device_local(CAPTURE_WALL_CLOCK - 3 * HOUR)
        );
    }

    #[test]
    fn edited_files_trust_date_time_only_when_it_matches_the_edit() {
        for edited_time in [
            CAPTURE_WALL_CLOCK - 5 * HOUR - 30 * 60 * SECOND,
            CAPTURE_WALL_CLOCK + 12 * HOUR,
            CAPTURE_WALL_CLOCK - 14 * HOUR,
            CAPTURE_WALL_CLOCK + 2 * HOUR + 123_456,
            CAPTURE_WALL_CLOCK + 2 * HOUR - 999_999,
        ] {
            assert_eq!(local_time(Some("Z"), Some(edited_time)), CAPTURE_WALL_CLOCK);
        }
        for edited_time in [
            CAPTURE_WALL_CLOCK - 3 * 24 * HOUR,
            CAPTURE_WALL_CLOCK + 2 * HOUR + SECOND,
            CAPTURE_WALL_CLOCK + 12 * HOUR + 15 * 60 * SECOND,
            CAPTURE_WALL_CLOCK - 14 * HOUR - 15 * 60 * SECOND,
        ] {
            assert_eq!(
                local_time(None, Some(edited_time)),
                device_local(edited_time)
            );
        }
    }

    #[test]
    fn unparseable_date_times_fall_back_to_the_device_offset() {
        assert_eq!(
            photo_local_time(10 * HOUR, Some("not a date"), None, None, -3600),
            9 * HOUR
        );
        assert_eq!(photo_local_time(10 * HOUR, None, None, None, 0), 10 * HOUR);
    }
}
