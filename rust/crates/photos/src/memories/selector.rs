use std::cmp::Ordering;
use std::collections::{BTreeMap, HashSet};

use ente_location::Coordinate;

use super::MAX_MEMORY_ITEMS;
use super::calendar::MICROS_PER_MINUTE;
use super::input::PhotoSignals;
use super::photo::{Photo, sort_chronologically};
use super::rng::Rng;
use crate::ml_store::Result;

const DEFAULT_SELECTION_SIZE: usize = 10;
const TOP_MATCHES: usize = 50;
const TOP_SCORES_PERCENT: usize = 30;
const MINIMUM_TIME_GAP: i64 = 10 * MICROS_PER_MINUTE;
const NEAR_DUPLICATE_SIMILARITY: f32 = 0.80;
const FACE_WEIGHT_SCORE: f64 = 1000.0;

pub(super) struct Selector<'s> {
    signals: Option<&'s dyn PhotoSignals>,
    rng: Rng,
    item_limit: Option<usize>,
}

enum BucketPick<'r> {
    Best(&'r mut Rng),
    FarthestOfTheBest,
}

impl BucketPick<'_> {
    fn rank(&mut self, candidates: &mut [Candidate]) {
        sort_by_score(candidates);
        if let Self::Best(rng) = self {
            for tied in candidates.chunk_by_mut(|a, b| a.score == b.score) {
                rng.shuffle(tied);
            }
        }
    }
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
        if photos.len() <= size {
            return Ok(photos);
        }

        let mut selected = if photos
            .windows(2)
            .any(|pair| pair[0].date.year != pair[1].date.year)
        {
            let years = by_year(&photos);
            if preferred_size.is_none() && years.len() * 2 > DEFAULT_SELECTION_SIZE {
                size = self.limit(years.len() * 3);
                if photos.len() < size {
                    return Ok(photos);
                }
            }
            self.best_across_years(years, size)?
        } else if let Some(signals) = self.signals {
            let mut candidates = scored(&photos, signals);
            sort_by_score(&mut candidates);
            take_ranked(candidates, size, signals)?
        } else {
            self.random_over_time(&photos, size)
        };
        sort_chronologically(&mut selected);
        Ok(selected)
    }

    pub(super) fn best_over_time<'p>(
        &mut self,
        mut photos: Vec<&'p Photo>,
        size: usize,
    ) -> Result<Vec<&'p Photo>> {
        sort_chronologically(&mut photos);
        let size = self.limit(size);
        if photos.len() <= size {
            return Ok(photos);
        }
        let mut selected = match self.signals {
            Some(signals) => ranked_over_time(
                scored(&photos, signals),
                size,
                BucketPick::Best(&mut self.rng),
                signals,
            )?,
            None => self.random_over_time(&photos, size),
        };
        sort_chronologically(&mut selected);
        Ok(selected)
    }

    pub(super) fn best_matches<'p>(
        &mut self,
        mut matches: Vec<(&'p Photo, f32)>,
    ) -> Result<Vec<&'p Photo>> {
        matches.sort_by(by_similarity);
        matches.truncate(TOP_MATCHES);
        self.rng.shuffle(&mut matches);
        let total = matches.len();
        let mut selected: Vec<(&Photo, f32)> = Vec::with_capacity(DEFAULT_SELECTION_SIZE);
        let mut chosen: Vec<&Photo> = Vec::with_capacity(DEFAULT_SELECTION_SIZE);
        let mut skipped = 0;
        for (photo, similarity) in matches {
            if chosen.len() >= DEFAULT_SELECTION_SIZE {
                break;
            }
            let signals = self
                .signals
                .filter(|_| total - skipped > DEFAULT_SELECTION_SIZE);
            if is_redundant(photo, &chosen, signals)? {
                skipped += 1;
                continue;
            }
            selected.push((photo, similarity));
            chosen.push(photo);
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
    ) -> Vec<&'p Photo> {
        let size = self.limit(size);
        sort_chronologically(&mut photos);
        if photos.len() <= size {
            return photos;
        }
        let mut years: Vec<Vec<&Photo>> = by_year(&photos).into_values().collect();
        self.rng.shuffle(&mut years);
        years.truncate(size);
        years.sort_by_key(Vec::len);
        let mut selected = Vec::with_capacity(size);
        let year_count = years.len();
        for (index, year) in years.into_iter().enumerate() {
            let share = (size - selected.len()) / (year_count - index);
            selected.extend(self.sample_over_time(year, share));
        }
        sort_chronologically(&mut selected);
        selected
    }

    pub(super) fn sample_over_time<'p>(
        &mut self,
        mut photos: Vec<&'p Photo>,
        size: usize,
    ) -> Vec<&'p Photo> {
        let size = self.limit(size);
        sort_chronologically(&mut photos);
        if photos.len() <= size {
            return photos;
        }
        let buckets = time_buckets(&photos, size, |photo| photo.creation_time);
        let mut selected = self.spread_groups(buckets, size);
        sort_chronologically(&mut selected);
        selected
    }

    pub(super) fn distinct_over_time<'p>(
        &mut self,
        photos: &[&'p Photo],
        minimum_distinct: usize,
    ) -> Result<Vec<&'p Photo>> {
        let limit = self.limit(MAX_MEMORY_ITEMS);
        let ordered = (photos.len() > limit).then(|| {
            let buckets = time_buckets(photos, limit, |photo| photo.creation_time);
            self.spread_groups(buckets, photos.len())
        });
        let mut selected = first_distinct_and_spaced(
            ordered.as_deref().unwrap_or(photos),
            minimum_distinct,
            limit,
            self.signals,
        )?;
        sort_chronologically(&mut selected);
        Ok(selected)
    }

    fn spread_groups<'p>(
        &mut self,
        mut groups: Vec<Vec<&'p Photo>>,
        limit: usize,
    ) -> Vec<&'p Photo> {
        for group in &mut groups {
            if let Some(signals) = self.signals {
                let mut ranked = scored(group, signals);
                BucketPick::Best(&mut self.rng).rank(&mut ranked);
                *group = ranked
                    .into_iter()
                    .map(|candidate| candidate.photo)
                    .collect();
            } else {
                self.rng.shuffle(group);
            }
        }
        round_robin(&groups)
            .take(limit)
            .map(|(_, photo)| photo)
            .collect()
    }

    fn best_across_years<'p>(
        &mut self,
        years: BTreeMap<i32, Vec<&'p Photo>>,
        size: usize,
    ) -> Result<Vec<&'p Photo>> {
        let total: usize = years.values().map(Vec::len).sum();
        let mut years: Vec<_> = years.into_values().rev().collect();
        for year in &mut years {
            if let Some(signals) = self.signals {
                *year = best_first(year, signals);
            } else {
                self.rng.shuffle(year);
            }
        }
        let mut selected = Vec::with_capacity(size);
        let mut skipped = 0;
        for (round, photo) in round_robin(&years) {
            if selected.len() == size {
                break;
            }
            let signals = self.signals.filter(|_| round > 0 && total - skipped > size);
            if is_redundant(photo, &selected, signals)? {
                skipped += 1;
            } else {
                selected.push(photo);
            }
        }
        Ok(selected)
    }

    fn random_over_time<'p>(&mut self, photos: &[&'p Photo], size: usize) -> Vec<&'p Photo> {
        if is_single_moment(photos, |photo| photo.creation_time) {
            let mut shuffled = photos.to_vec();
            self.rng.shuffle(&mut shuffled);
            shuffled.truncate(size);
            return shuffled;
        }
        let mut selected = Vec::with_capacity(size);
        for mut bucket in time_buckets(photos, size, |photo| photo.creation_time) {
            self.rng.shuffle(&mut bucket);
            if let Some(photo) = bucket
                .into_iter()
                .find(|photo| !is_too_close(photo, &selected))
            {
                selected.push(photo);
            }
        }
        for photo in photos {
            if selected.len() >= size {
                break;
            }
            if !selected.iter().any(|chosen| chosen.id == photo.id)
                && !is_too_close(photo, &selected)
            {
                selected.push(photo);
            }
        }
        selected
    }
}

pub(super) fn best_for_person<'p>(
    mut photos: Vec<&'p Photo>,
    signals: &dyn PhotoSignals,
) -> Result<Vec<&'p Photo>> {
    sort_chronologically(&mut photos);
    if photos.len() > DEFAULT_SELECTION_SIZE {
        let candidates = photos
            .iter()
            .map(|&photo| Candidate {
                photo,
                score: signals.nostalgia(photo.id).map_or(0.0, f64::from),
            })
            .collect();
        photos = ranked_over_time(
            candidates,
            DEFAULT_SELECTION_SIZE,
            BucketPick::FarthestOfTheBest,
            signals,
        )?;
        sort_chronologically(&mut photos);
    }
    photos.reverse();
    Ok(photos)
}

fn first_distinct_and_spaced<'p>(
    photos: &[&'p Photo],
    minimum_distinct: usize,
    limit: usize,
    signals: Option<&dyn PhotoSignals>,
) -> Result<Vec<&'p Photo>> {
    let mut distinct = Vec::new();
    let mut spaced = Vec::with_capacity(limit);
    let mut skipped = 0;
    for &photo in photos {
        if spaced.len() == limit {
            break;
        }
        if photos.len() - skipped > minimum_distinct
            && let Some(signals) = signals
            && is_near_duplicate(photo, &distinct, signals)?
        {
            skipped += 1;
            continue;
        }
        distinct.push(photo);
        if !is_too_close(photo, &spaced) {
            spaced.push(photo);
        }
    }
    Ok(spaced)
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

fn take_ranked<'p>(
    candidates: Vec<Candidate<'p>>,
    size: usize,
    signals: &dyn PhotoSignals,
) -> Result<Vec<&'p Photo>> {
    let total = candidates.len();
    let mut selected: Vec<&Photo> = Vec::with_capacity(size);
    let mut skipped = 0;
    for candidate in candidates {
        if selected.len() >= size {
            break;
        }
        let photo = candidate.photo;
        if is_redundant(
            photo,
            &selected,
            (total - skipped > size).then_some(signals),
        )? {
            skipped += 1;
            continue;
        }
        selected.push(photo);
    }
    Ok(selected)
}

fn ranked_over_time<'p>(
    mut candidates: Vec<Candidate<'p>>,
    size: usize,
    mut pick: BucketPick,
    signals: &dyn PhotoSignals,
) -> Result<Vec<&'p Photo>> {
    if is_single_moment(&candidates, |candidate| candidate.photo.creation_time) {
        pick.rank(&mut candidates);
        return take_ranked(candidates, size, signals);
    }
    let mut selected: Vec<&Photo> = Vec::with_capacity(size);
    for mut bucket in time_buckets(&candidates, size, |candidate| candidate.photo.creation_time) {
        pick.rank(&mut bucket);
        if matches!(pick, BucketPick::FarthestOfTheBest) {
            keep_top_scores(&mut bucket, signals);
        }
        let mut distinct: Vec<Candidate> = Vec::new();
        for &candidate in &bucket {
            if !is_near_duplicate(candidate.photo, &selected, signals)? {
                distinct.push(candidate);
            }
        }
        let pool = if distinct.is_empty() {
            bucket
        } else {
            distinct
        };
        let spaced: Vec<Candidate> = pool
            .into_iter()
            .filter(|candidate| !is_too_close(candidate.photo, &selected))
            .collect();
        let winner = match pick {
            BucketPick::Best(_) => spaced.first(),
            BucketPick::FarthestOfTheBest => farthest_from(&spaced, &selected),
        };
        if let Some(winner) = winner {
            selected.push(winner.photo);
        }
    }
    if selected.len() < size {
        let chosen: HashSet<i64> = selected.iter().map(|photo| photo.id).collect();
        let mut rest: Vec<Candidate> = candidates
            .into_iter()
            .filter(|candidate| !chosen.contains(&candidate.photo.id))
            .collect();
        pick.rank(&mut rest);
        for candidate in rest {
            if selected.len() >= size {
                break;
            }
            if !is_redundant(candidate.photo, &selected, Some(signals))? {
                selected.push(candidate.photo);
            }
        }
    }
    Ok(selected)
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

fn round_robin<'p>(groups: &[Vec<&'p Photo>]) -> impl Iterator<Item = (usize, &'p Photo)> {
    let rounds = groups.iter().map(Vec::len).max().unwrap_or(0);
    (0..rounds).flat_map(move |round| {
        groups
            .iter()
            .filter_map(move |group| group.get(round).map(|&photo| (round, photo)))
    })
}

fn by_year<'p>(photos: &[&'p Photo]) -> BTreeMap<i32, Vec<&'p Photo>> {
    let mut years: BTreeMap<i32, Vec<&Photo>> = BTreeMap::new();
    for &photo in photos {
        years.entry(photo.date.year).or_default().push(photo);
    }
    years
}

fn time_buckets<T: Copy>(items: &[T], count: usize, time: impl Fn(&T) -> i64) -> Vec<Vec<T>> {
    let mut buckets = vec![Vec::new(); count];
    let (Some(first), Some(last)) = (items.first(), items.last()) else {
        return buckets;
    };
    let start = time(first);
    let range = i128::from(time(last) - start) + 1;
    for item in items {
        let index = i128::from(time(item) - start) * count as i128 / range;
        buckets[(index as usize).min(count - 1)].push(*item);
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

fn is_single_moment<T>(items: &[T], time: impl Fn(&T) -> i64) -> bool {
    items.first().map(&time) == items.last().map(&time)
}

fn is_too_close(photo: &Photo, selected: &[&Photo]) -> bool {
    selected
        .iter()
        .any(|other| (photo.creation_time - other.creation_time).abs() < MINIMUM_TIME_GAP)
}

fn is_redundant(
    photo: &Photo,
    selected: &[&Photo],
    signals: Option<&dyn PhotoSignals>,
) -> Result<bool> {
    if is_too_close(photo, selected) {
        return Ok(true);
    }
    match signals {
        Some(signals) => is_near_duplicate(photo, selected, signals),
        None => Ok(false),
    }
}

fn is_near_duplicate(
    photo: &Photo,
    selected: &[&Photo],
    signals: &dyn PhotoSignals,
) -> Result<bool> {
    for other in selected {
        if signals
            .similarity(photo.id, other.id)?
            .is_some_and(|similarity| similarity > NEAR_DUPLICATE_SIMILARITY)
        {
            return Ok(true);
        }
    }
    Ok(false)
}

#[cfg(test)]
mod tests {
    use std::collections::{HashMap, HashSet};

    use ente_location::Coordinate;

    use super::{Selector, best_for_person, first_distinct_and_spaced};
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
    fn single_year_picks_rank_faces_then_nostalgia_and_skip_duplicates_and_bursts() {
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

        assert_eq!(ids(&selected), [3, 5, 6, 7, 8, 9, 10, 11, 13, 15]);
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
    fn the_first_pick_from_each_year_can_resemble_an_earlier_pick() {
        let mut files = daily(1, "2023-01-01T12:00:00", 3);
        files.extend(daily(4, "2024-01-01T12:00:00", 3));
        let photos = prepare(&files);
        let signals = Signals {
            near_duplicates: HashSet::from([(1, 4), (1, 5)]),
            ..Signals::default()
        };

        let selected = Selector::new(Some(&signals), 0)
            .best(photos.iter().collect(), Some(4))
            .unwrap();

        assert_eq!(ids(&selected), [1, 2, 4, 6]);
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
            .distinct_over_time(&photos.iter().collect::<Vec<_>>(), 2)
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

        let selected = best_for_person(photos.iter().collect(), &signals).unwrap();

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

        let selected = best_for_person(photos.iter().collect(), &signals).unwrap();

        assert_eq!(ids(&selected), [100, 90, 80, 70, 60, 50, 40, 30, 15, 10]);
    }

    #[test]
    fn small_person_sets_are_kept_whole_newest_first() {
        let photos = prepare(&daily(1, "2024-01-01T12:00:00", 3));

        let selected = best_for_person(photos.iter().collect(), &Signals::default()).unwrap();

        assert_eq!(ids(&selected), [3, 2, 1]);
    }

    #[test]
    fn near_duplicates_go_until_only_the_minimum_remains() {
        let photos = prepare(&daily(1, "2024-01-01T12:00:00", 4));
        let photos: Vec<&Photo> = photos.iter().collect();
        let signals = Signals {
            near_duplicates: HashSet::from([(1, 2), (1, 3), (1, 4)]),
            ..Signals::default()
        };

        let kept = first_distinct_and_spaced(&photos, 2, 10, Some(&signals)).unwrap();

        assert_eq!(ids(&kept), [1, 4]);
    }

    #[test]
    fn photos_within_ten_minutes_of_a_kept_one_go_and_the_limit_ends_the_pass() {
        let start = micros("2024-01-01T12:00:00");
        let files: Vec<MemoryFile> = [0, 5, 10, 12, 20, 30]
            .into_iter()
            .map(|minutes| file_at(minutes, start + minutes * 60_000_000))
            .collect();
        let photos = prepare(&files);
        let photos: Vec<&Photo> = photos.iter().collect();
        let signals = Signals::default();

        let kept = first_distinct_and_spaced(&photos, 2, 3, Some(&signals)).unwrap();

        assert_eq!(ids(&kept), [0, 10, 20]);
    }

    #[test]
    fn small_sets_are_kept_whole_in_chronological_order() {
        let photos = prepare(&daily(0, "2024-01-01T12:00:00", 5));
        let reversed: Vec<&Photo> = photos.iter().rev().collect();

        let selected = Selector::new(None, 0).best(reversed, None).unwrap();

        assert_eq!(ids(&selected), [0, 1, 2, 3, 4]);
    }
}
