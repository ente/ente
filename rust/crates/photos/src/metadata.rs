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
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum CaptureTime {
    WallClock(i64),
    Instant(i64),
}

#[cfg(not(target_arch = "wasm32"))]
impl CaptureTime {
    pub(crate) fn of(creation_time: i64, local_date_time: Option<&str>) -> Self {
        local_date_time
            .and_then(wall_clock_micros)
            .map_or(Self::Instant(creation_time), Self::WallClock)
    }

    pub(crate) fn local_micros(self, utc_offset_seconds: i32) -> Option<i64> {
        match self {
            Self::WallClock(wall_clock) => Some(wall_clock),
            Self::Instant(instant) => {
                instant.checked_add(i64::from(utc_offset_seconds) * 1_000_000)
            }
        }
    }
}

#[cfg(not(target_arch = "wasm32"))]
pub fn photo_local_time(
    creation_time: i64,
    local_date_time: Option<&str>,
    utc_offset_seconds: i32,
) -> i64 {
    CaptureTime::of(creation_time, local_date_time)
        .local_micros(utc_offset_seconds)
        .unwrap_or(creation_time)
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
