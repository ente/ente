use std::cmp::Ordering;
use std::collections::BTreeMap;

use ente_location::Coordinate;

use super::calendar::MICROS_PER_MINUTE;
use super::input::PhotoSignals;
use super::photo::{Photo, sort_chronologically, spans_multiple_years};
use super::rng::Rng;
use crate::ml_store::Result;

const DEFAULT_SELECTION_SIZE: usize = 10;
const TOP_MATCHES: usize = 50;
const TOP_SCORES_PERCENT: usize = 30;
const BURST_WINDOW: u64 = MICROS_PER_MINUTE as u64;
const NEAR_DUPLICATE_SIMILARITY: f32 = 0.80;
const FACE_WEIGHT_SCORE: f64 = 1000.0;

pub(super) struct Selector<'s> {
    signals: Option<&'s dyn PhotoSignals>,
    rng: Rng,
    item_limit: Option<usize>,
}

#[derive(Clone, Copy)]
struct Candidate<'p> {
    photo: &'p Photo,
    score: f64,
}

impl<'s> Selector<'s> {
    pub(super) fn new(signals: Option<&'s dyn PhotoSignals>, seed: u64) -> Self {
        Self {
            signals,
            rng: Rng::new(seed),
            item_limit: None,
        }
    }

    pub(super) fn with_item_limit(mut self, item_limit: Option<usize>) -> Self {
        self.item_limit = item_limit;
        self
    }

    pub(super) fn limit(&self, size: usize) -> usize {
        self.item_limit.map_or(size, |limit| size.min(limit))
    }

    pub(super) fn best<'p>(
        &mut self,
        mut photos: Vec<&'p Photo>,
        preferred_size: Option<usize>,
    ) -> Result<Vec<&'p Photo>> {
        sort_chronologically(&mut photos);
        let mut size = self.limit(preferred_size.unwrap_or(DEFAULT_SELECTION_SIZE));
        let mut groups = if spans_multiple_years(&photos) {
            let years = by_year(&photos);
            if preferred_size.is_none() && years.len() * 2 > DEFAULT_SELECTION_SIZE {
                size = self.limit(years.len() * 3);
            }
            years.into_values().rev().collect()
        } else if self.signals.is_some() {
            vec![photos]
        } else {
            time_buckets(&photos, size)
        };
        self.rank_groups(&mut groups);
        self.pick(groups, size)
    }

    pub(super) fn best_over_time<'p>(
        &mut self,
        mut photos: Vec<&'p Photo>,
        size: usize,
    ) -> Result<Vec<&'p Photo>> {
        sort_chronologically(&mut photos);
        let size = self.limit(size);
        let mut groups = time_buckets(&photos, size);
        self.rank_groups(&mut groups);
        self.pick(groups, size)
    }

    pub(super) fn best_matches<'p>(
        &mut self,
        mut matches: Vec<(&'p Photo, f32)>,
    ) -> Result<Vec<&'p Photo>> {
        matches.sort_by(by_similarity);
        matches.truncate(TOP_MATCHES);
        self.rng.shuffle(&mut matches);
        let size = self.limit(DEFAULT_SELECTION_SIZE);
        let mut selected = Vec::with_capacity(size);
        let mut chosen = Vec::with_capacity(size);
        for (photo, similarity) in matches {
            if chosen.len() == size {
                break;
            }
            if !is_redundant(photo, &chosen, self.signals)? {
                selected.push((photo, similarity));
                chosen.push(photo);
            }
        }
        selected.sort_by(by_similarity);
        Ok(selected.into_iter().map(|(photo, _)| photo).collect())
    }

    pub(super) fn shuffle<T>(&mut self, items: &mut [T]) {
        self.rng.shuffle(items);
    }

    pub(super) fn below(&mut self, bound: usize) -> usize {
        self.rng.below(bound)
    }

    pub(super) fn sample_across_years<'p>(
        &mut self,
        mut photos: Vec<&'p Photo>,
        size: usize,
    ) -> Result<Vec<&'p Photo>> {
        let size = self.limit(size);
        sort_chronologically(&mut photos);
        let mut years: Vec<_> = by_year(&photos).into_values().collect();
        self.rng.shuffle(&mut years);
        let year_count = years.len();
        if year_count <= size {
            years.sort_by_key(Vec::len);
        }
        let mut remaining = size;
        for (index, year) in years.iter_mut().enumerate() {
            let share = remaining.div_ceil(year_count - index).max(1);
            remaining = remaining.saturating_sub(share.min(year.len()));
            let mut buckets = time_buckets(year, share);
            self.rank_groups(&mut buckets);
            *year = round_robin(&buckets).collect();
        }
        self.pick(years, size)
    }

    fn rank_groups(&mut self, groups: &mut [Vec<&Photo>]) {
        for group in groups {
            if group.len() < 2 {
                continue;
            }
            if let Some(signals) = self.signals {
                let mut ranked = scored(group, signals);
                sort_by_score(&mut ranked);
                for tied in ranked.chunk_by_mut(|a, b| a.score == b.score) {
                    self.rng.shuffle(tied);
                }
                *group = ranked
                    .into_iter()
                    .map(|candidate| candidate.photo)
                    .collect();
            } else {
                self.rng.shuffle(group);
            }
        }
    }

    fn pick<'p>(&self, groups: Vec<Vec<&'p Photo>>, size: usize) -> Result<Vec<&'p Photo>> {
        let mut groups: Vec<_> = groups.into_iter().map(Vec::into_iter).collect();
        let mut selected = Vec::with_capacity(size);
        while selected.len() < size {
            let before = selected.len();
            for group in &mut groups {
                for photo in group.by_ref() {
                    if !is_redundant(photo, &selected, self.signals)? {
                        selected.push(photo);
                        break;
                    }
                }
                if selected.len() == size {
                    break;
                }
            }
            if selected.len() == before {
                break;
            }
        }
        sort_chronologically(&mut selected);
        Ok(selected)
    }
}

pub(super) fn best_for_person<'p>(
    mut photos: Vec<&'p Photo>,
    signals: &dyn PhotoSignals,
    minimum: usize,
) -> Result<Vec<&'p Photo>> {
    sort_chronologically(&mut photos);
    let mut candidates: Vec<_> = photos
        .iter()
        .map(|&photo| Candidate {
            photo,
            score: signals.nostalgia(photo.id).map_or(0.0, f64::from),
        })
        .collect();
    let mut selected = Vec::with_capacity(DEFAULT_SELECTION_SIZE);
    if photos.len() > DEFAULT_SELECTION_SIZE {
        for mut bucket in buckets(&candidates, DEFAULT_SELECTION_SIZE, |candidate| {
            candidate.photo.creation_time
        }) {
            sort_by_score(&mut bucket);
            keep_top_scores(&mut bucket, signals);
            let mut distinct = Vec::new();
            for candidate in bucket {
                if !is_redundant(candidate.photo, &selected, Some(signals))? {
                    distinct.push(candidate);
                }
            }
            if let Some(winner) = farthest_from(&distinct, &selected) {
                selected.push(winner.photo);
            }
        }
    }
    if selected.len() < DEFAULT_SELECTION_SIZE {
        sort_by_score(&mut candidates);
        fill_distinct(
            &mut selected,
            candidates.into_iter().map(|c| c.photo),
            signals,
        )?;
    }
    if selected.len() < minimum {
        selected.clear();
        fill_distinct(&mut selected, photos, signals)?;
    }
    sort_chronologically(&mut selected);
    selected.reverse();
    Ok(selected)
}

fn fill_distinct<'p>(
    selected: &mut Vec<&'p Photo>,
    photos: impl IntoIterator<Item = &'p Photo>,
    signals: &dyn PhotoSignals,
) -> Result<()> {
    for photo in photos {
        if selected.len() == DEFAULT_SELECTION_SIZE {
            break;
        }
        if !is_redundant(photo, selected, Some(signals))? {
            selected.push(photo);
        }
    }
    Ok(())
}

pub(super) fn best_first<'p>(photos: &[&'p Photo], signals: &dyn PhotoSignals) -> Vec<&'p Photo> {
    let mut candidates = scored(photos, signals);
    sort_by_score(&mut candidates);
    candidates
        .into_iter()
        .map(|candidate| candidate.photo)
        .collect()
}

fn scored<'p>(photos: &[&'p Photo], signals: &dyn PhotoSignals) -> Vec<Candidate<'p>> {
    photos
        .iter()
        .map(|&photo| Candidate {
            photo,
            score: f64::from(signals.face_weight(photo.id)) * FACE_WEIGHT_SCORE
                + signals.nostalgia(photo.id).map_or(0.0, f64::from),
        })
        .collect()
}

fn keep_top_scores(bucket: &mut Vec<Candidate>, signals: &dyn PhotoSignals) {
    let scored = bucket
        .iter()
        .filter(|candidate| signals.nostalgia(candidate.photo.id).is_some())
        .count();
    if scored * 2 >= bucket.len() {
        bucket.truncate((bucket.len() * TOP_SCORES_PERCENT / 100).max(1));
    }
}

fn farthest_from<'c, 'p>(
    candidates: &'c [Candidate<'p>],
    selected: &[&Photo],
) -> Option<&'c Candidate<'p>> {
    let selected_locations: Vec<Coordinate> =
        selected.iter().filter_map(|photo| photo.location).collect();
    if selected_locations.is_empty() {
        return candidates.first();
    }
    let mut farthest = candidates.first();
    let mut farthest_distance = -1.0;
    for candidate in candidates {
        let Some(location) = candidate.photo.location else {
            continue;
        };
        let distance = selected_locations
            .iter()
            .map(|&selected_location| location.distance_km(selected_location))
            .fold(f64::INFINITY, f64::min);
        if distance > farthest_distance {
            farthest = Some(candidate);
            farthest_distance = distance;
        }
    }
    farthest
}

fn round_robin<'p>(groups: &[Vec<&'p Photo>]) -> impl Iterator<Item = &'p Photo> {
    let rounds = groups.iter().map(Vec::len).max().unwrap_or(0);
    (0..rounds).flat_map(move |round| {
        groups
            .iter()
            .filter_map(move |group| group.get(round).copied())
    })
}

fn by_year<'p>(photos: &[&'p Photo]) -> BTreeMap<i32, Vec<&'p Photo>> {
    let mut years: BTreeMap<i32, Vec<&Photo>> = BTreeMap::new();
    for &photo in photos {
        years.entry(photo.date.year).or_default().push(photo);
    }
    years
}

fn time_buckets<'p>(photos: &[&'p Photo], count: usize) -> Vec<Vec<&'p Photo>> {
    if photos.len() <= count {
        return vec![photos.to_vec()];
    }
    buckets(photos, count, |photo| photo.creation_time)
}

fn buckets<T: Copy>(items: &[T], count: usize, time: impl Fn(&T) -> i64) -> Vec<Vec<T>> {
    let mut buckets = vec![Vec::new(); count.max(1)];
    let (Some(first), Some(last)) = (items.first(), items.last()) else {
        return buckets;
    };
    let start = time(first);
    let range = i128::from(time(last)) - i128::from(start) + 1;
    for item in items {
        let index = (i128::from(time(item)) - i128::from(start)) * count as i128 / range;
        buckets[index as usize].push(*item);
    }
    buckets
}

fn by_similarity((a, a_similarity): &(&Photo, f32), (b, b_similarity): &(&Photo, f32)) -> Ordering {
    b_similarity
        .total_cmp(a_similarity)
        .then_with(|| (a.creation_time, a.id).cmp(&(b.creation_time, b.id)))
}

fn sort_by_score(candidates: &mut [Candidate]) {
    candidates.sort_by(|a, b| {
        b.score.total_cmp(&a.score).then_with(|| {
            (a.photo.creation_time, a.photo.id).cmp(&(b.photo.creation_time, b.photo.id))
        })
    });
}

fn is_redundant(
    photo: &Photo,
    selected: &[&Photo],
    signals: Option<&dyn PhotoSignals>,
) -> Result<bool> {
    for other in selected {
        if photo.id == other.id {
            return Ok(true);
        }
        let similarity = match signals {
            Some(signals) => signals.similarity(photo.id, other.id)?,
            None => None,
        };
        let duplicate = match similarity {
            Some(score) if score.is_finite() => score > NEAR_DUPLICATE_SIMILARITY,
            _ => photo.creation_time.abs_diff(other.creation_time) < BURST_WINDOW,
        };
        if duplicate {
            return Ok(true);
        }
    }
    Ok(false)
}

#[cfg(test)]
mod tests {
    use std::collections::{HashMap, HashSet};

    use ente_location::Coordinate;

    use super::{Selector, best_for_person};
    use crate::memories::input::{MemoryFile, PhotoSignals};
    use crate::memories::photo::{Photo, prepare};
    use crate::memories::tests::{file_at, micros};
    use crate::ml_store::Result;

    #[derive(Default)]
    struct Signals {
        face_weights: HashMap<i64, u32>,
        nostalgia: HashMap<i64, f32>,
        near_duplicates: HashSet<(i64, i64)>,
    }

    impl PhotoSignals for Signals {
        fn face_weight(&self, file_id: i64) -> u32 {
            self.face_weights.get(&file_id).copied().unwrap_or(0)
        }

        fn nostalgia(&self, file_id: i64) -> Option<f32> {
            self.nostalgia.get(&file_id).copied()
        }

        fn similarity(&self, file_id: i64, other_file_id: i64) -> Result<Option<f32>> {
            let pair = (file_id.min(other_file_id), file_id.max(other_file_id));
            Ok(Some(if self.near_duplicates.contains(&pair) {
                0.95
            } else {
                0.1
            }))
        }
    }

    fn daily(first_id: i64, start: &str, count: i64) -> Vec<MemoryFile> {
        let start = micros(start);
        (0..count)
            .map(|index| file_at(first_id + index, start + index * 86_400_000_000))
            .collect()
    }

    fn ids(photos: &[&Photo]) -> Vec<i64> {
        photos.iter().map(|photo| photo.id).collect()
    }

    #[test]
    fn single_year_picks_rank_faces_then_nostalgia_and_keep_distinct_closeups() {
        let mut files = daily(1, "2024-01-01T12:00:00", 15);
        files[12].creation_time = micros("2024-01-12T12:05:00");
        files[12].local_time = files[12].creation_time;
        let photos = prepare(&files);
        let signals = Signals {
            face_weights: HashMap::from([(3, 10)]),
            nostalgia: (1..=15).map(|id| (id, id as f32 / 100.0)).collect(),
            near_duplicates: HashSet::from([(14, 15)]),
        };

        let selected = Selector::new(Some(&signals), 0)
            .best(photos.iter().collect(), None)
            .unwrap();

        assert_eq!(ids(&selected), [3, 6, 7, 8, 9, 10, 11, 12, 13, 15]);
    }

    fn six_years_of_four_photos() -> Vec<MemoryFile> {
        (2015..2021)
            .flat_map(|year| daily(year * 10, &format!("{year}-06-01T12:00:00"), 4))
            .collect()
    }

    fn assert_three_per_year(selected: &[&Photo]) {
        assert_eq!(selected.len(), 18);
        for year in 2015..2021 {
            let from_year = selected
                .iter()
                .filter(|photo| photo.id / 10 == year)
                .count();
            assert_eq!(from_year, 3, "{year}");
        }
    }

    #[test]
    fn many_years_get_three_photos_each_in_turn() {
        let photos = prepare(&six_years_of_four_photos());
        let signals = Signals::default();

        let ranked = Selector::new(Some(&signals), 0)
            .best(photos.iter().collect(), None)
            .unwrap();
        let random = Selector::new(None, 0)
            .best(photos.iter().collect(), None)
            .unwrap();

        assert_three_per_year(&ranked);
        assert_three_per_year(&random);
    }

    #[test]
    fn each_year_can_supply_an_alternative_to_a_duplicate() {
        let mut files = daily(1, "2023-01-01T12:00:00", 3);
        files.extend(daily(4, "2024-01-01T12:00:00", 3));
        let photos = prepare(&files);
        let signals = Signals {
            face_weights: HashMap::from([(4, 10), (1, 10), (2, 5), (5, 5)]),
            near_duplicates: HashSet::from([(1, 4)]),
            ..Signals::default()
        };

        let selected = Selector::new(Some(&signals), 0)
            .best(photos.iter().collect(), Some(4))
            .unwrap();

        assert_eq!(ids(&selected), [2, 3, 4, 5]);
    }

    #[test]
    fn a_preferred_size_holds_across_many_years_with_or_without_signals() {
        let photos = prepare(&six_years_of_four_photos());
        let signals = Signals::default();

        let random = Selector::new(None, 0)
            .best(photos.iter().collect(), Some(20))
            .unwrap();
        let ranked = Selector::new(Some(&signals), 0)
            .best(photos.iter().collect(), Some(20))
            .unwrap();

        assert_eq!(random.len(), 20);
        assert_eq!(ranked.len(), 20);
    }

    #[test]
    fn picks_over_time_take_the_best_photo_per_period_unless_it_repeats_an_earlier_pick() {
        let photos = prepare(&daily(1, "2024-01-01T12:00:00", 30));
        let signals = Signals {
            face_weights: HashMap::from([(5, 10)]),
            nostalgia: (1..=30).map(|id| (id, id as f32 / 100.0)).collect(),
            near_duplicates: HashSet::from([(5, 9)]),
        };

        let selected = Selector::new(Some(&signals), 0)
            .best_over_time(photos.iter().collect(), 10)
            .unwrap();

        assert_eq!(ids(&selected), [3, 5, 8, 12, 15, 18, 21, 24, 27, 30]);
    }

    #[test]
    fn equally_ranked_time_picks_vary_without_displacing_a_clear_winner() {
        let photos = prepare(&daily(1, "2024-01-01T12:00:00", 40));
        let signals = Signals {
            face_weights: HashMap::from([(3, 1)]),
            ..Signals::default()
        };
        let pick = |seed| {
            let mut selector = Selector::new(Some(&signals), seed);
            let selected = selector
                .best_over_time(photos.iter().collect(), 10)
                .unwrap();
            assert_eq!(selected[0].id, 3);
            ids(&selected)
        };

        assert_eq!(pick(1), pick(1));
        assert_ne!(pick(1), pick(2));
    }

    #[test]
    fn last_seen_can_replace_a_duplicate_with_another_photo_from_the_visit() {
        let photos = prepare(&daily(1, "2024-01-01T12:00:00", 6));
        let signals = Signals {
            face_weights: HashMap::from([(1, 1), (3, 1), (5, 1)]),
            near_duplicates: HashSet::from([(1, 2), (1, 3)]),
            ..Signals::default()
        };
        let mut selector = Selector::new(Some(&signals), 0).with_item_limit(Some(3));

        let selected = selector
            .best_over_time(photos.iter().collect(), 100)
            .unwrap();

        assert_eq!(ids(&selected), [1, 4, 5]);
    }

    #[test]
    fn random_picks_spread_over_time_and_follow_the_seed() {
        let photos = prepare(&daily(0, "2024-01-01T12:00:00", 40));
        let pick = |seed| {
            ids(&Selector::new(None, seed)
                .best_over_time(photos.iter().collect(), 10)
                .unwrap())
        };

        let selected = pick(5);

        assert_eq!(selected.len(), 10);
        for bucket in 0..10 {
            assert_eq!(selected[bucket] / 4, bucket as i64, "{selected:?}");
        }
        assert_eq!(selected, pick(5));
        assert_ne!(selected, pick(6));
    }

    fn hundred_days_with_a_few_locations() -> Vec<MemoryFile> {
        let mut files = daily(1, "2024-01-01T12:00:00", 100);
        for (id, latitude) in [(10, 1.0), (15, 80.0), (18, 40.0), (19, 1.0), (20, 1.0)] {
            files[id - 1].location = Some(Coordinate::new(latitude, 10.0));
        }
        files
    }

    #[test]
    fn person_picks_favour_new_places_among_the_top_scores_of_each_period_newest_first() {
        let photos = prepare(&hundred_days_with_a_few_locations());
        let signals = Signals {
            nostalgia: (1..=100).map(|id| (id, id as f32 / 1000.0)).collect(),
            ..Signals::default()
        };

        let selected = best_for_person(photos.iter().collect(), &signals, 5).unwrap();

        assert_eq!(ids(&selected), [100, 90, 80, 70, 60, 50, 40, 30, 18, 10]);
    }

    #[test]
    fn person_picks_consider_a_whole_period_when_most_of_it_has_no_score() {
        let photos = prepare(&hundred_days_with_a_few_locations());
        let signals = Signals {
            nostalgia: (1..=100)
                .filter(|id| !(15..=20).contains(id))
                .map(|id| (id, id as f32 / 1000.0))
                .collect(),
            ..Signals::default()
        };

        let selected = best_for_person(photos.iter().collect(), &signals, 5).unwrap();

        assert_eq!(ids(&selected), [100, 90, 80, 70, 60, 50, 40, 30, 15, 10]);
    }

    #[test]
    fn a_high_scoring_photo_can_overlap_two_distinct_scenes() {
        let photos = prepare(&daily(1, "2024-01-01T12:00:00", 6));
        let signals = Signals {
            near_duplicates: HashSet::from([(1, 2), (2, 3)]),
            nostalgia: HashMap::from([(2, 1.0)]),
            ..Signals::default()
        };
        let pick =
            |minimum| ids(&best_for_person(photos.iter().collect(), &signals, minimum).unwrap());

        assert_eq!(pick(1), [6, 5, 4, 2]);
        assert_eq!(pick(5), [6, 5, 4, 3, 1]);
    }

    #[test]
    fn small_person_sets_are_kept_whole_newest_first() {
        let photos = prepare(&daily(1, "2024-01-01T12:00:00", 3));

        let selected = best_for_person(photos.iter().collect(), &Signals::default(), 1).unwrap();

        assert_eq!(ids(&selected), [3, 2, 1]);
    }

    #[test]
    fn small_sets_are_kept_whole_in_chronological_order() {
        let photos = prepare(&daily(0, "2024-01-01T12:00:00", 5));
        let reversed: Vec<&Photo> = photos.iter().rev().collect();

        let selected = Selector::new(None, 0).best(reversed, None).unwrap();

        assert_eq!(ids(&selected), [0, 1, 2, 3, 4]);
    }

    #[test]
    fn close_photos_with_different_scenes_survive_on_both_sides_of_the_limit() {
        let start = micros("2024-01-01T12:00:00");
        let files: Vec<_> = (0..11)
            .map(|id| file_at(id, start + id * 5_000_000))
            .collect();
        let photos = prepare(&files);
        let signals = Signals::default();

        for count in [10, 11] {
            let mut selector = Selector::new(Some(&signals), 0);
            let candidates = &photos[..count];
            assert_eq!(
                selector
                    .best_over_time(candidates.iter().collect(), 10)
                    .unwrap()
                    .len(),
                10
            );
            assert_eq!(
                selector
                    .best(candidates.iter().collect(), None)
                    .unwrap()
                    .len(),
                10
            );
            assert_eq!(
                best_for_person(candidates.iter().collect(), &signals, 5)
                    .unwrap()
                    .len(),
                10
            );
        }
    }

    #[test]
    fn a_duplicate_never_fills_an_empty_slot_even_in_a_small_set() {
        let photos = prepare(&daily(1, "2024-01-01T12:00:00", 3));
        let signals = Signals {
            near_duplicates: HashSet::from([(1, 2), (1, 3), (2, 3)]),
            nostalgia: HashMap::from([(2, 1.0)]),
            ..Signals::default()
        };
        let mut selector = Selector::new(Some(&signals), 0);
        assert_eq!(
            ids(&selector.best(photos.iter().collect(), None).unwrap()),
            [2]
        );
        assert_eq!(
            ids(&selector
                .best_over_time(photos.iter().collect(), 10)
                .unwrap()),
            [2]
        );
        assert_eq!(
            ids(&best_for_person(photos.iter().collect(), &signals, 1).unwrap()),
            [2]
        );
        assert_eq!(
            selector
                .best_over_time(photos.iter().collect(), 2)
                .unwrap()
                .len(),
            1
        );
        assert_eq!(
            selector
                .best_matches(photos.iter().map(|p| (p, 0.3)).collect())
                .unwrap()
                .len(),
            1
        );
    }

    #[test]
    fn without_vectors_only_photos_within_one_minute_are_skipped() {
        let start = micros("2024-01-01T12:00:00");
        let files: Vec<_> = [0, 0, 60, 120, 120]
            .into_iter()
            .enumerate()
            .map(|(id, seconds)| file_at(id as i64, start + seconds * 1_000_000))
            .collect();
        let photos = prepare(&files);
        let mut selector = Selector::new(None, 0);

        for size in [4, 5] {
            let selected = selector
                .best_over_time(photos.iter().collect(), size)
                .unwrap();
            let times: Vec<_> = selected
                .iter()
                .map(|photo| (photo.creation_time - start) / 1_000_000)
                .collect();
            assert_eq!(times, [0, 60, 120]);
        }
    }
}
