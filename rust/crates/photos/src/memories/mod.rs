mod calendar;
mod clip;
mod collage;
mod filler;
mod framing;
mod geo;
mod input;
mod on_this_day;
mod output;
mod people;
mod photo;
mod places;
mod request;
mod rng;
mod selector;
mod signals;
mod specials;
mod store;
mod text_embeddings;
mod time;
mod trips;
mod vectors;
mod video_end_card;
mod video_opening;

use std::collections::HashSet;
use std::time::Instant;

pub use calendar::LocalDate;
pub use collage::select_memory_collage_photos;
pub use framing::{
    MemoryPhotoFraming, MemoryPhotoPose, memory_video_scale, plan_memory_photo_framing,
};
pub use input::{
    CachedTrip, CityLookup, ClipVectors, MemoriesRequest, MemoryFile, MemoryPerson, MlInputs,
    PeopleInputs, Period, ShownClipMemory, ShownPerson, ShownSpecial, ShownTrip, TripDetection,
    UnnamedCluster,
};
pub use output::{
    BaseLocation, BaseMemory, Birthday, ClipMemoryType, Memory, MemoryBoundary, MemoryKind, OneDay,
    PeopleActivity, PeopleMemory, PeopleMemoryType, SmartMemories, Special, SpecialFormat,
    ThenAndNow, TimeMemory, TripMemory, TripName,
};
pub use request::{
    MemoryAlbums, MemoryPeople, is_junk_album_name, is_screenshot_name, memory_people,
};
pub use store::compute_smart_memories_from_store;
pub use video_end_card::select_memory_video_end_card_photos;
pub use video_opening::{MemoryVideoOpeningPlan, plan_memory_video_opening};

use clip::ClipHistory;
use input::PhotoSignals;
use people::People;
use photo::Photo;
use places::Places;
use selector::Selector;
use signals::Signals;
use specials::Specials;
use trips::TripHistory;

use crate::ml_store::Result;

pub(crate) use request::{SCREENSHOT_ALBUM_NAME, normalized_email};

const UPDATE_FREQUENCY_DAYS: i64 = 3;
const SPECIALS_SEED: u64 = 0x5EC1_A15E_ED5E_EDED;
const MAX_MEMORY_ITEMS: usize = 100;
const HOME_MEMORY_ITEM_LIMIT: usize = 20;
const MINIMUM_MEMORY_LENGTH: usize = 5;

pub fn compute_smart_memories(
    request: &MemoriesRequest,
    periods: &[Period],
    ml: Option<&MlInputs>,
    cities: Option<&dyn CityLookup>,
) -> Result<SmartMemories> {
    let signals = ml.map(Signals::load).transpose()?;
    let screenshots = signals
        .as_ref()
        .map(Signals::screenshots)
        .transpose()?
        .unwrap_or_default();
    let mut photos = photo::prepare(&request.files);
    photos.retain(|photo| !screenshots.contains(&photo.id));
    let excluded_collection_ids: HashSet<i64> =
        request.excluded_collection_ids.iter().copied().collect();
    let located = geo::located(&photos);
    let places = Places::new(&located, cities);
    let analysis = periods
        .first()
        .map(|&period| trips::v3::analyze(&photos, &located, period, &places, cities));
    let mut trip_history = TripHistory::new(&request.shown_trips, &request.cached_trips);
    let mut clip_history = ClipHistory::new(&request.shown_clip_memories);
    let people = ml
        .zip(signals.as_ref())
        .map(|(ml, signals)| People::new(&photos, request, &ml.people, signals))
        .transpose()?;
    let photo_signals = signals.as_ref().map(|signals| signals as &dyn PhotoSignals);
    let item_limit = request.item_limit();
    let mut selector = Selector::new(photo_signals, request.seed).with_item_limit(item_limit);
    let mut first_period_specials = request
        .shows_specials
        .then(|| {
            Specials::new(
                &photos,
                &located,
                &places,
                photo_signals,
                analysis.as_ref(),
                request.surface_all,
            )
        })
        .transpose()?;
    let special_history = specials::History::new(&request.shown_specials);
    let mut special_selector =
        Selector::new(photo_signals, request.seed ^ SPECIALS_SEED).with_item_limit(item_limit);
    let mut period_memories = Vec::with_capacity(periods.len());
    for &period in periods {
        let mut memories =
            on_this_day::memories(&photos, period, &excluded_collection_ids, &mut selector)?;
        let special_position = memories.len();
        if let Some(people) = &people {
            memories.extend(people.memories(period, &mut selector)?);
        }
        if let Some(analysis) = &analysis {
            let trip_memories = trips::memories(
                analysis,
                &trip_history,
                period,
                request,
                &places,
                &mut selector,
            )?;
            trip_history.record(&trip_memories);
            memories.extend(trip_memories);
        }
        if let Some(signals) = &signals {
            let clip_memories = clip::memories(
                &photos,
                period,
                request,
                &clip_history,
                signals,
                &mut selector,
            )?;
            clip_history.record(&clip_memories);
            memories.extend(clip_memories);
        }
        let time_memories = time::memories(
            &unused_photos(&photos, &memories),
            &photos,
            period,
            &mut selector,
        )?;
        memories.extend(time_memories);
        let filler_memories =
            filler::memories(&unused_photos(&photos, &memories), period, &mut selector)?;
        memories.extend(filler_memories);
        if let Some(specials) = first_period_specials.take() {
            let mut shown_elsewhere = used_file_ids(&memories);
            if let Some(analysis) = &analysis {
                shown_elsewhere.extend(trips::photos_on_screen(analysis, &trip_history, period));
            }
            let special_memories = specials.memories(
                period,
                &special_history,
                &shown_elsewhere,
                &mut special_selector,
            )?;
            memories.splice(special_position..special_position, special_memories);
        }
        period_memories.push(memories);
    }
    let base_locations = analysis
        .map(|analysis| {
            analysis
                .bases
                .into_iter()
                .map(|base| BaseLocation {
                    file_ids: base.members.iter().map(|member| member.photo.id).collect(),
                    location: base.location,
                    is_current: base.is_current,
                })
                .collect()
        })
        .unwrap_or_default();
    Ok(SmartMemories {
        periods: period_memories,
        base_locations,
    })
}

pub fn compute_simple_memories(request: &MemoriesRequest, period: Period) -> Vec<Memory> {
    log::info!(
        "computing simple memories for {} files with seed {}",
        request.files.len(),
        request.seed
    );
    let photos = photo::prepare(&request.files);
    let excluded_collection_ids: HashSet<i64> =
        request.excluded_collection_ids.iter().copied().collect();
    let mut selector = Selector::new(None, request.seed).with_item_limit(request.item_limit());
    let mut memories: Vec<Memory> =
        on_this_day::memories(&photos, period, &excluded_collection_ids, &mut selector)
            .unwrap_or_default()
            .into_iter()
            .take(1)
            .filter(|memory| memory.is_shown_at(period))
            .collect();
    let filler_memories =
        filler::memories(&unused_photos(&photos, &memories), period, &mut selector)
            .unwrap_or_default();
    memories.extend(filler_memories);
    memories
}

pub fn compute_all_trip_memories(
    request: &MemoriesRequest,
    period: Period,
    cities: Option<&dyn CityLookup>,
    detection: TripDetection,
) -> Vec<Memory> {
    let started = Instant::now();
    let photos = photo::prepare(&request.files);
    let located = geo::located(&photos);
    let places = Places::new(&located, cities);
    let analysis = match detection {
        TripDetection::Legacy => trips::analyze(&located, period.now, &places),
        TripDetection::Improved => trips::v3::analyze(&photos, &located, period, &places, cities),
    };
    let memories = trips::all_memories(&analysis, &places, period);
    log::info!(
        "computed {} {detection:?} trip memories for {} files in {} ms",
        memories.len(),
        request.files.len(),
        started.elapsed().as_millis()
    );
    memories
}

fn used_file_ids(memories: &[Memory]) -> HashSet<i64> {
    memories
        .iter()
        .flat_map(|memory| memory.file_ids.iter().copied())
        .collect()
}

fn unused_photos<'p>(
    photos: impl IntoIterator<Item = &'p Photo>,
    memories: &[Memory],
) -> Vec<&'p Photo> {
    let used = used_file_ids(memories);
    photos
        .into_iter()
        .filter(|photo| !used.contains(&photo.id))
        .collect()
}

#[cfg(test)]
mod tests {
    use std::collections::{HashMap, HashSet};

    use ente_exif::DateTime;
    use ente_location::Coordinate;

    use super::text_embeddings::SCREENSHOT;
    use super::{
        ClipVectors, MemoriesRequest, Memory, MemoryFile, MemoryKind, MlInputs, PeopleInputs,
        Period, TimeMemory, compute_simple_memories, compute_smart_memories,
    };
    use crate::ml_store::Result;

    pub(super) fn micros(date_time: &str) -> i64 {
        DateTime::parse(&format!("{date_time}Z"))
            .and_then(DateTime::unix_micros)
            .unwrap()
    }

    pub(super) fn file(id: i64, date_time: &str) -> MemoryFile {
        MemoryFile {
            id,
            name: None,
            creation_time: micros(date_time),
            local_date_time: None,
            local_time: micros(date_time),
            collection_id: None,
            location: None,
            shared: false,
            is_video: false,
        }
    }

    pub(super) fn file_at(id: i64, time: i64) -> MemoryFile {
        MemoryFile {
            creation_time: time,
            local_time: time,
            ..file(id, "1970-01-01T00:00:00")
        }
    }

    pub(super) fn located_file(
        id: i64,
        creation_time: i64,
        (latitude, longitude): (f64, f64),
    ) -> MemoryFile {
        MemoryFile {
            location: Some(Coordinate::new(latitude, longitude)),
            ..file_at(id, creation_time)
        }
    }

    pub(super) fn files_on(first_id: i64, date: &str, count: i64) -> Vec<MemoryFile> {
        (0..count)
            .map(|index| {
                let minutes = 8 * 60 + index * 20;
                file(
                    first_id + index,
                    &format!("{date}T{:02}:{:02}:00", minutes / 60, minutes % 60),
                )
            })
            .collect()
    }

    pub(super) fn period(date_time: &str) -> Period {
        Period {
            now: micros(date_time),
            utc_offset_seconds: 0,
        }
    }

    fn kinds(memories: &[Memory]) -> Vec<MemoryKind> {
        memories.iter().map(|memory| memory.kind.clone()).collect()
    }

    fn library() -> Vec<MemoryFile> {
        let background_start = micros("2019-03-01T00:00:00");
        let mut files: Vec<MemoryFile> = (0..1500)
            .map(|index| file_at(1000 + index, background_start + index * 20 * 60_000_000))
            .collect();
        files.extend(files_on(1, "2023-10-30", 3));
        files.extend(files_on(10, "2021-10-30", 3));
        files.extend(files_on(20, "2024-11-01", 1));
        files.extend(files_on(30, "2026-10-20", 6));
        files
    }

    fn request() -> MemoriesRequest {
        MemoriesRequest {
            files: library(),
            seed: 3,
            ..MemoriesRequest::default()
        }
    }

    #[test]
    fn each_period_runs_on_this_day_then_time_then_fillers_without_reusing_photos() {
        let periods = compute_smart_memories(
            &request(),
            &[period("2026-10-30T09:00:00"), period("2026-11-02T09:00:00")],
            None,
            None,
        )
        .unwrap()
        .periods;

        let current = &periods[0];
        assert_eq!(
            kinds(current),
            [
                MemoryKind::OnThisDay,
                MemoryKind::Time(TimeMemory::LastWeek),
                MemoryKind::Filler { years_ago: 2 },
            ]
        );
        assert_eq!(current[0].file_ids, [10, 11, 12, 1, 2, 3]);
        assert_eq!(current[1].file_ids, [30, 31, 32, 33, 34, 35]);
        assert_eq!(current[2].file_ids, [20]);

        let next = &periods[1];
        assert_eq!(
            kinds(next),
            [
                MemoryKind::Time(TimeMemory::LastMonth),
                MemoryKind::Time(TimeMemory::Week { years_ago: Some(3) }),
                MemoryKind::Time(TimeMemory::Week { years_ago: Some(5) }),
                MemoryKind::Time(TimeMemory::Month {
                    year: 2024,
                    month: 11,
                    years_ago: Some(2),
                }),
            ]
        );
        assert_eq!(
            next[0].first_date_to_show,
            super::LocalDate::new(2026, 11, 1).into()
        );
        assert_eq!(
            next[0].last_date_to_show,
            super::LocalDate::new(2026, 12, 1).into()
        );
    }

    #[test]
    fn simple_memories_keep_on_this_day_only_when_it_shows_today() {
        let today = compute_simple_memories(&request(), period("2026-10-30T09:00:00"));
        assert_eq!(
            kinds(&today),
            [MemoryKind::OnThisDay, MemoryKind::Filler { years_ago: 2 }]
        );

        let day_before = compute_simple_memories(&request(), period("2026-10-29T09:00:00"));
        assert_eq!(
            kinds(&day_before),
            [
                MemoryKind::Filler { years_ago: 3 },
                MemoryKind::Filler { years_ago: 5 },
            ]
        );
    }

    #[test]
    fn files_named_like_screenshots_stay_out_of_every_memory() {
        let mut request = request();
        for (id, name) in [
            (1, "Screenshot_20231030-101500.png"),
            (12, "Screen Shot 2021-10-30 at 10.15.00.png"),
            (30, "screenshot.jpg"),
            (31, "IMG_0031.jpg"),
        ] {
            request
                .files
                .iter_mut()
                .find(|file| file.id == id)
                .unwrap()
                .name = Some(name.to_owned());
        }
        let shown = |memories: Vec<Memory>| -> HashSet<i64> {
            memories
                .into_iter()
                .flat_map(|memory| memory.file_ids)
                .collect()
        };

        let smart = shown(
            compute_smart_memories(&request, &[period("2026-10-30T09:00:00")], None, None)
                .unwrap()
                .periods
                .remove(0),
        );
        let simple = shown(compute_simple_memories(
            &request,
            period("2026-10-30T09:00:00"),
        ));

        assert!([2, 3, 10, 11, 31].iter().all(|id| smart.contains(id)));
        assert!([2, 3, 10, 11].iter().all(|id| simple.contains(id)));
        assert!(
            [1, 12, 30]
                .iter()
                .all(|id| !smart.contains(id) && !simple.contains(id))
        );
    }

    #[test]
    fn simple_anniversaries_span_the_whole_window_on_each_surface() {
        let mut request = MemoriesRequest {
            files: (0..150)
                .map(|index| {
                    file(
                        index,
                        &format!("2020-10-29T{:02}:{:02}:00", index / 60, index % 60),
                    )
                })
                .collect(),
            ..MemoriesRequest::default()
        };

        let period = period("2026-10-28T09:00:00");
        let memories = compute_simple_memories(&request, period);

        assert_eq!(kinds(&memories), [MemoryKind::Filler { years_ago: 6 }]);
        let ids = &memories[0].file_ids;
        assert_eq!(ids.len(), 20);
        assert!(ids.windows(2).all(|pair| pair[0] < pair[1]));
        assert!(ids[0] < 8 && ids[19] >= 142, "{ids:?}");

        request.surface_all = true;
        let memories = compute_simple_memories(&request, period);
        assert_eq!(kinds(&memories), [MemoryKind::Filler { years_ago: 6 }]);
        let ids = &memories[0].file_ids;
        assert_eq!(ids.len(), 100);
        assert!(ids[0] < 2 && ids[99] >= 148, "{ids:?}");
    }

    #[test]
    fn home_historical_memories_cover_the_years_within_twenty_items() {
        let files = (2001..=2012)
            .flat_map(|year| files_on(year * 10, &format!("{year}-10-30"), 5))
            .collect();
        let mut request = MemoriesRequest {
            files,
            ..MemoriesRequest::default()
        };
        let historical_ids = |request: &MemoriesRequest| {
            compute_smart_memories(request, &[period("2026-10-30T09:00:00")], None, None)
                .unwrap()
                .periods
                .into_iter()
                .flatten()
                .find(|memory| matches!(memory.kind, MemoryKind::Time(TimeMemory::Day { .. })))
                .unwrap()
                .file_ids
        };
        let home_ids = historical_ids(&request);
        assert_eq!(home_ids.len(), 20);
        assert_eq!(
            home_ids.iter().map(|id| id / 10).collect::<HashSet<_>>(),
            (2001..=2012).collect(),
        );

        request.surface_all = true;
        assert_eq!(historical_ids(&request).len(), 36);
    }

    #[test]
    fn on_this_day_ranks_photos_within_time_slots_for_each_year() {
        let mut files = files_on(1, "2022-10-30", 20);
        files.extend(files_on(21, "2023-10-30", 20));
        let request = MemoriesRequest {
            files,
            ..MemoriesRequest::default()
        };
        let ml = with_face_weights((1..=40).map(|id| (id, id as u32)));

        let result =
            compute_smart_memories(&request, &[period("2026-10-30T09:00:00")], Some(&ml), None)
                .unwrap();

        let memory = &result.periods[0][0];
        assert_eq!(memory.kind, MemoryKind::OnThisDay);
        assert_eq!(memory.file_ids, (2..=40).step_by(2).collect::<Vec<_>>());
    }

    pub(super) fn with_face_weights(
        weights: impl IntoIterator<Item = (i64, u32)>,
    ) -> MlInputs<'static> {
        static EMPTY: Screenshots = Screenshots(Vec::new());
        MlInputs {
            clip: &EMPTY,
            face_weights: weights.into_iter().collect(),
            people: PeopleInputs::default(),
        }
    }

    struct Screenshots(Vec<(i64, f32)>);

    impl ClipVectors for Screenshots {
        fn matches(&self, query: &[f32], min_similarity: f32) -> Result<Vec<(i64, f32)>> {
            let asks_for_screenshots = SCREENSHOT
                .iter()
                .copied()
                .map(f32::from)
                .eq(query.iter().copied());
            Ok(self
                .0
                .iter()
                .copied()
                .filter(|&(_, similarity)| asks_for_screenshots && similarity >= min_similarity)
                .collect())
        }

        fn vector(&self, _: i64) -> Result<Option<Vec<f32>>> {
            Ok(None)
        }
    }

    #[test]
    fn photos_that_look_like_screenshots_stay_out_of_every_memory() {
        let shown_file_ids = |clip: &Screenshots| -> HashSet<i64> {
            let ml = MlInputs {
                clip,
                face_weights: HashMap::new(),
                people: PeopleInputs::default(),
            };
            compute_smart_memories(
                &request(),
                &[period("2026-10-30T09:00:00")],
                Some(&ml),
                None,
            )
            .unwrap()
            .periods
            .remove(0)
            .into_iter()
            .flat_map(|memory| memory.file_ids)
            .collect()
        };

        let without_screenshots = shown_file_ids(&Screenshots(Vec::new()));
        let with_screenshots = shown_file_ids(&Screenshots(vec![
            (1, 0.3),
            (12, 0.1),
            (30, 0.3),
            (31, 0.09),
        ]));

        assert!(
            [1, 12, 30, 31]
                .iter()
                .all(|id| without_screenshots.contains(id))
        );
        assert!([1, 12, 30].iter().all(|id| !with_screenshots.contains(id)));
        assert!(with_screenshots.contains(&31));
    }
}
