use std::collections::{BTreeMap, HashMap, HashSet};

use super::averages::{AVERAGE_BAR, average_bar};
use super::joins::is_good;
use super::unreadable::UnreadableGate;
use super::{GraphFace, unit_vector};

const MAX_SUGGESTIONS: usize = 20;
const MIN_MARGIN: f64 = -0.1;
const SIZE_TIERS: [usize; 4] = [20, 10, 5, 1];
const MAX_PERSON_PHOTO_SHARE: f64 = 0.1;
const LOWEST_AVERAGE: f64 = AVERAGE_BAR + MIN_MARGIN;

#[derive(Clone, Copy, Debug)]
pub struct SuggestionCandidate<'a> {
    pub faces: &'a [GraphFace<'a>],
    pub photos: &'a [i64],
    pub blocked_for: &'a HashSet<usize>,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Suggestion {
    pub person: usize,
    pub candidate: usize,
    pub size: usize,
    pub margin: f64,
}

pub struct SuggestionTargets {
    clusters: Vec<(usize, GoodSum)>,
    photos: HashMap<usize, HashSet<i64>>,
    gate: UnreadableGate,
}

struct GoodSum {
    sum: Vec<f64>,
    faces: usize,
}

impl Default for SuggestionTargets {
    fn default() -> Self {
        Self {
            clusters: Vec::new(),
            photos: HashMap::new(),
            gate: UnreadableGate::new(),
        }
    }
}

impl SuggestionTargets {
    pub fn add_cluster(&mut self, person: usize, faces: &[GraphFace<'_>]) {
        self.photos
            .entry(person)
            .or_default()
            .extend(faces.iter().map(|face| face.file_id));
        if let Some(sum) = GoodSum::of(&self.gate, faces) {
            self.clusters.push((person, sum));
        }
    }

    pub fn add_photo(&mut self, person: usize, file_id: i64) {
        self.photos.entry(person).or_default().insert(file_id);
    }

    pub fn suggest_to(
        &self,
        person: usize,
        index: usize,
        candidate: &SuggestionCandidate<'_>,
    ) -> Option<Suggestion> {
        if candidate.blocked_for.contains(&person) {
            return None;
        }
        let sum = GoodSum::of(&self.gate, candidate.faces)?;
        let margin = self
            .margins(&sum, |owner| owner == person)
            .map(|(_, margin)| margin)
            .reduce(f64::max)?;
        let suggested = margin >= MIN_MARGIN
            && self
                .margins(&sum, |owner| owner != person)
                .all(|(_, rival)| rival <= margin)
            && self.photos_allow(person, candidate.photos);
        suggested.then_some(Suggestion {
            person,
            candidate: index,
            size: candidate.faces.len(),
            margin,
        })
    }

    pub fn suggest_to_anyone(
        &self,
        index: usize,
        candidate: &SuggestionCandidate<'_>,
    ) -> Vec<Suggestion> {
        let Some(sum) = GoodSum::of(&self.gate, candidate.faces) else {
            return Vec::new();
        };
        let mut best: BTreeMap<usize, f64> = BTreeMap::new();
        for (owner, margin) in self.margins(&sum, |_| true) {
            best.entry(owner)
                .and_modify(|kept| *kept = kept.max(margin))
                .or_insert(margin);
        }
        let Some(top) = best.values().copied().reduce(f64::max) else {
            return Vec::new();
        };
        best.into_iter()
            .filter(|&(person, margin)| {
                margin >= MIN_MARGIN
                    && margin == top
                    && !candidate.blocked_for.contains(&person)
                    && self.photos_allow(person, candidate.photos)
            })
            .map(|(person, margin)| Suggestion {
                person,
                candidate: index,
                size: candidate.faces.len(),
                margin,
            })
            .collect()
    }

    fn margins<'a>(
        &'a self,
        sum: &'a GoodSum,
        owned_by: impl Fn(usize) -> bool + 'a,
    ) -> impl Iterator<Item = (usize, f64)> + 'a {
        self.clusters
            .iter()
            .filter(move |(owner, _)| owned_by(*owner))
            .filter_map(move |(owner, cluster)| Some((*owner, sum.margin(cluster)?)))
    }

    fn photos_allow(&self, person: usize, photos: &[i64]) -> bool {
        let Some(known) = self.photos.get(&person) else {
            return true;
        };
        let photos: HashSet<i64> = photos.iter().copied().collect();
        let shared = photos.iter().filter(|photo| known.contains(photo)).count();
        shared as f64 <= MAX_PERSON_PHOTO_SHARE * photos.len() as f64
    }
}

pub fn rank_for_person(mut suggestions: Vec<Suggestion>) -> Vec<Suggestion> {
    suggestions.sort_by(|a, b| {
        b.margin
            .total_cmp(&a.margin)
            .then(a.candidate.cmp(&b.candidate))
    });
    SIZE_TIERS
        .iter()
        .map(|&tier| {
            suggestions
                .iter()
                .copied()
                .filter(|suggestion| suggestion.size >= tier)
                .take(MAX_SUGGESTIONS)
                .collect::<Vec<_>>()
        })
        .find(|tiered| !tiered.is_empty())
        .unwrap_or_default()
}

pub fn rank_for_everyone(suggestions: Vec<Suggestion>) -> Vec<Suggestion> {
    let mut by_person: BTreeMap<usize, Vec<Suggestion>> = BTreeMap::new();
    for suggestion in suggestions {
        by_person
            .entry(suggestion.person)
            .or_default()
            .push(suggestion);
    }
    let mut firsts: HashMap<usize, Suggestion> = HashMap::new();
    for suggestions in by_person.into_values() {
        let Some(&first) = rank_for_person(suggestions).first() else {
            continue;
        };
        firsts
            .entry(first.candidate)
            .and_modify(|kept| {
                if first.margin > kept.margin {
                    *kept = first;
                }
            })
            .or_insert(first);
    }
    let mut firsts: Vec<Suggestion> = firsts.into_values().collect();
    firsts.sort_by(|a, b| {
        b.margin
            .total_cmp(&a.margin)
            .then(a.candidate.cmp(&b.candidate))
    });
    firsts
}

impl GoodSum {
    fn of(gate: &UnreadableGate, faces: &[GraphFace<'_>]) -> Option<Self> {
        let mut good = faces.iter().filter(|face| is_good(gate, face));
        let mut sum = unit_vector(good.next()?.embedding);
        let mut faces = 1;
        for face in good {
            for (total, value) in sum.iter_mut().zip(unit_vector(face.embedding)) {
                *total += value;
            }
            faces += 1;
        }
        Some(Self { sum, faces })
    }

    fn margin(&self, other: &Self) -> Option<f64> {
        let pairs = self.faces as f64 * other.faces as f64;
        let average = dot(&self.sum, &other.sum) / pairs;
        (average >= LOWEST_AVERAGE).then(|| average - average_bar(pairs))
    }
}

fn dot(a: &[f64], b: &[f64]) -> f64 {
    let mut lanes = [0.0; 8];
    let (a_chunks, a_rest) = a.as_chunks::<8>();
    let (b_chunks, b_rest) = b.as_chunks::<8>();
    for (a, b) in a_chunks.iter().zip(b_chunks) {
        for lane in 0..8 {
            lanes[lane] += a[lane] * b[lane];
        }
    }
    let rest: f64 = a_rest.iter().zip(b_rest).map(|(x, y)| x * y).sum();
    lanes.iter().sum::<f64>() + rest
}
