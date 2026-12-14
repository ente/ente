use ente_location::Coordinate;

use super::calendar::LocalDate;
use super::input::MemoryFile;
use super::request::is_screenshot_name;
use crate::metadata::wall_clock_micros;

#[derive(Debug)]
pub(super) struct Photo {
    pub(super) id: i64,
    pub(super) creation_time: i64,
    pub(super) local_time: i64,
    pub(super) has_capture_clock: bool,
    pub(super) date: LocalDate,
    pub(super) collection_id: Option<i64>,
    pub(super) location: Option<Coordinate>,
    pub(super) shared: bool,
    pub(super) is_video: bool,
}

pub(super) fn prepare(files: &[MemoryFile]) -> Vec<Photo> {
    let mut photos: Vec<Photo> = files
        .iter()
        .filter(|file| !file.name.as_deref().is_some_and(is_screenshot_name))
        .map(Photo::new)
        .collect();
    photos.sort_by_key(|photo| (photo.creation_time, photo.id));
    photos
}

pub(super) fn sort_chronologically(photos: &mut [&Photo]) {
    photos.sort_by_key(|photo| (photo.creation_time, photo.id));
}

pub(super) fn spans_multiple_years(photos: &[&Photo]) -> bool {
    photos
        .windows(2)
        .any(|pair| pair[0].date.year != pair[1].date.year)
}

impl Photo {
    fn new(file: &MemoryFile) -> Self {
        Self {
            id: file.id,
            creation_time: file.creation_time,
            local_time: file.local_time,
            has_capture_clock: file
                .local_date_time
                .as_deref()
                .and_then(wall_clock_micros)
                .is_some(),
            date: LocalDate::of_local_time(file.local_time),
            collection_id: file.collection_id,
            location: file
                .location
                .filter(|location| location.latitude != 0.0 || location.longitude != 0.0),
            shared: file.shared,
            is_video: file.is_video,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::prepare;
    use crate::memories::calendar::LocalDate;
    use crate::memories::tests::{file, micros};

    #[test]
    fn local_dates_come_from_the_given_local_time() {
        let mut tokyo = file(1, "2024-03-10T23:30:00");
        tokyo.local_time = micros("2024-03-11T08:30:00");
        tokyo.local_date_time = Some("2024-03-11T08:30:00".to_owned());
        let tokyo = prepare(&[tokyo]).remove(0);
        assert_eq!(tokyo.date, LocalDate::new(2024, 3, 11));
        assert_eq!(tokyo.creation_time, micros("2024-03-10T23:30:00"));
        assert!(tokyo.has_capture_clock);

        let mut without_date_time = file(2, "2024-03-10T23:30:00");
        without_date_time.local_time = micros("2024-03-11T08:30:00");
        let without_date_time = prepare(&[without_date_time]).remove(0);
        assert_eq!(without_date_time.date, LocalDate::new(2024, 3, 11));
        assert!(!without_date_time.has_capture_clock);

        let mut unreadable = file(3, "2024-03-10T23:30:00");
        unreadable.local_date_time = Some("not a date".to_owned());
        let unreadable = prepare(&[unreadable]).remove(0);
        assert_eq!(unreadable.date, LocalDate::new(2024, 3, 10));
        assert!(!unreadable.has_capture_clock);
    }

    #[test]
    fn photos_are_ordered_by_creation_time_then_id() {
        let photos = prepare(&[
            file(3, "2024-01-02T00:00:00"),
            file(2, "2024-01-01T00:00:00"),
            file(1, "2024-01-02T00:00:00"),
        ]);
        let ids: Vec<i64> = photos.iter().map(|photo| photo.id).collect();
        assert_eq!(ids, [2, 1, 3]);
    }
}
