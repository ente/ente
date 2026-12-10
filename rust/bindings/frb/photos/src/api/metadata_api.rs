pub use ente_photos::memories::MemoryVideoOpeningPlan;

use super::location_api::LocationCoordinate;

#[derive(Clone, Debug)]
pub struct PhotoMetadata {
    pub dimensions: Option<Dimensions>,
    pub capture_date_time: Option<CaptureDateTime>,
    pub location: Option<LocationCoordinate>,
    pub motion_video_start: Option<u64>,
    pub is_panorama: bool,
}

#[derive(Clone, Debug)]
pub struct Dimensions {
    pub width: u32,
    pub height: u32,
}

#[derive(Clone, Debug)]
pub struct CaptureDateTime {
    pub date_time: String,
    pub offset_time: Option<String>,
    pub timestamp_micros: Option<i64>,
}

#[flutter_rust_bridge::frb(mirror(MemoryVideoOpeningPlan))]
pub struct _MemoryVideoOpeningPlan {
    pub hold_ms: u32,
    pub fade_ms: u32,
    pub capture_day_micros: Option<i64>,
}

#[flutter_rust_bridge::frb(sync)]
pub fn can_preview_backup(
    current_user_id: Option<i64>,
    file_owner_id: Option<i64>,
    file_visibility: i32,
    collection_deleted: bool,
    collection_hidden: bool,
    collection_archived: bool,
) -> bool {
    let visibility = u8::try_from(file_visibility)
        .ok()
        .and_then(|value| ente_photos::collections::Visibility::from_value(Some(value)).ok());
    ente_photos::files::can_preview_backup(
        current_user_id,
        file_owner_id,
        visibility,
        collection_deleted,
        collection_hidden,
        collection_archived,
    )
}

#[flutter_rust_bridge::frb(sync)]
pub fn plan_memory_video_opening(
    first_photo_duration_ms: Option<u32>,
    date_time: Option<String>,
    creation_time: Option<i64>,
    utc_offset_seconds: Option<i32>,
) -> Option<MemoryVideoOpeningPlan> {
    ente_photos::memories::plan_memory_video_opening(
        first_photo_duration_ms,
        date_time.as_deref(),
        creation_time,
        utc_offset_seconds,
    )
}

#[flutter_rust_bridge::frb(sync)]
pub fn photo_local_time(
    creation_time: i64,
    local_date_time: Option<String>,
    utc_offset_seconds: i32,
) -> i64 {
    ente_photos::metadata::photo_local_time(
        creation_time,
        local_date_time.as_deref(),
        utc_offset_seconds,
    )
}

pub fn read_photo_metadata(file_path: String) -> Result<PhotoMetadata, String> {
    let metadata =
        ente_photos::metadata::read_photo_metadata(file_path).map_err(|error| error.to_string())?;
    Ok(PhotoMetadata {
        motion_video_start: metadata.motion_video.map(|video| video.start),
        is_panorama: metadata.is_panorama,
        dimensions: metadata.dimensions.map(|dimensions| Dimensions {
            width: dimensions.width,
            height: dimensions.height,
        }),
        capture_date_time: metadata.capture_date_time.map(|date| CaptureDateTime {
            date_time: date.date_time,
            offset_time: date.offset_time,
            timestamp_micros: date.timestamp_micros,
        }),
        location: metadata.location.map(|location| LocationCoordinate {
            latitude: location.latitude,
            longitude: location.longitude,
        }),
    })
}
