use std::cmp::Ordering;
use std::collections::{BinaryHeap, HashSet};

use super::strong_links::Linked;
use super::{Input, Neighbours, photo_rule_blocks, root, shared_photos, unit_vector};

pub(super) const AVERAGE_BAR: f64 = 0.6;
const SINGLE_FACE_BAR: f64 = 0.8;
const BAR_SIZE_POWER: f64 = 0.25;
const SHARED_PHOTO_PENALTY: f64 = 0.05;

struct Cluster {
    sum: Vec<f64>,
    faces: usize,
    photos: HashSet<i64>,
    near: HashSet<usize>,
    frozen: bool,
    version: usize,
}

impl Cluster {
    fn new(dimensions: usize, frozen: bool) -> Self {
        Self {
            sum: vec![0.0; dimensions],
            faces: 0,
            photos: HashSet::new(),
            near: HashSet::new(),
            frozen,
            version: 0,
        }
    }

    fn add(&mut self, embedding: &[f32]) {
        for (total, value) in self.sum.iter_mut().zip(unit_vector(embedding)) {
            *total += value;
        }
        self.faces += 1;
    }

    fn absorb(&mut self, other: Self, keep: usize, gone: usize) {
        for (total, value) in self.sum.iter_mut().zip(&other.sum) {
            *total += value;
        }
        self.faces += other.faces;
        self.frozen |= other.frozen;
        self.photos.extend(other.photos);
        self.near.extend(other.near);
        self.near.remove(&keep);
        self.near.remove(&gone);
        self.version += 1;
    }
}

#[derive(Debug, PartialEq)]
struct Candidate {
    margin: f64,
    first: usize,
    second: usize,
    first_version: usize,
    second_version: usize,
}

impl Eq for Candidate {}

impl Ord for Candidate {
    fn cmp(&self, other: &Self) -> Ordering {
        self.margin
            .total_cmp(&other.margin)
            .then(other.first.cmp(&self.first))
            .then(other.second.cmp(&self.second))
            .then(other.first_version.cmp(&self.first_version))
            .then(other.second_version.cmp(&self.second_version))
    }
}

impl PartialOrd for Candidate {
    fn partial_cmp(&self, other: &Self) -> Option<Ordering> {
        Some(self.cmp(other))
    }
}

pub(super) fn merge_by_averages<N: Neighbours>(
    input: &Input<'_, N>,
    linked: &Linked,
) -> Vec<usize> {
    let mut clusters = clusters(input, linked);
    let mut heap = BinaryHeap::new();
    for (first, cluster) in clusters.iter().enumerate() {
        let Some(cluster) = cluster else {
            continue;
        };
        for &second in cluster.near.iter().filter(|&&second| first < second) {
            heap.extend(scored(&clusters, first, second));
        }
    }
    let mut parent: Vec<usize> = (0..clusters.len()).collect();
    while let Some(best) = heap.pop() {
        let (Some(first), Some(second)) = (
            clusters[best.first].as_ref(),
            clusters[best.second].as_ref(),
        ) else {
            continue;
        };
        if first.version != best.first_version || second.version != best.second_version {
            continue;
        }
        let (keep, gone) = if first.faces >= second.faces {
            (best.first, best.second)
        } else {
            (best.second, best.first)
        };
        let Some(removed) = clusters[gone].take() else {
            continue;
        };
        for &other in removed.near.iter().filter(|&&other| other != keep) {
            if let Some(neighbour) = clusters[other].as_mut() {
                neighbour.near.remove(&gone);
                neighbour.near.insert(keep);
            }
        }
        let Some(survivor) = clusters[keep].as_mut() else {
            continue;
        };
        survivor.absorb(removed, keep, gone);
        parent[gone] = keep;
        let near: Vec<usize> = survivor.near.iter().copied().collect();
        for other in near {
            heap.extend(scored(&clusters, keep.min(other), keep.max(other)));
        }
    }
    linked
        .label
        .iter()
        .map(|&label| root(&mut parent, label))
        .collect()
}

fn clusters<N: Neighbours>(input: &Input<'_, N>, linked: &Linked) -> Vec<Option<Cluster>> {
    let mut clusters: Vec<Option<Cluster>> = (0..input.groups()).map(|_| None).collect();
    for face in (0..input.len()).filter(|&face| input.is_good(face)) {
        let label = linked.label[face];
        let embedding = input.faces[face].embedding;
        clusters[label]
            .get_or_insert_with(|| Cluster::new(embedding.len(), linked.frozen[label]))
            .add(embedding);
    }
    for face in 0..input.len() {
        if let Some(cluster) = clusters[linked.label[face]].as_mut() {
            cluster.photos.insert(input.file(face));
        }
    }
    for face in (0..input.len()).filter(|&face| input.is_new(face) && input.is_good(face)) {
        let label = linked.label[face];
        for (neighbour, _) in input.neighbours_of(face) {
            let other = linked.label[neighbour];
            if !input.is_good(neighbour) || other == label {
                continue;
            }
            if let Some(cluster) = clusters[label].as_mut() {
                cluster.near.insert(other);
            }
            if let Some(cluster) = clusters[other].as_mut() {
                cluster.near.insert(label);
            }
        }
    }
    clusters
}

fn scored(clusters: &[Option<Cluster>], first: usize, second: usize) -> Option<Candidate> {
    let (a, b) = (clusters[first].as_ref()?, clusters[second].as_ref()?);
    let margin = margin(a, b)?;
    Some(Candidate {
        margin,
        first,
        second,
        first_version: a.version,
        second_version: b.version,
    })
}

fn margin(a: &Cluster, b: &Cluster) -> Option<f64> {
    if a.frozen && b.frozen {
        return None;
    }
    let shared = shared_photos(&a.photos, &b.photos);
    if photo_rule_blocks(shared, a.faces.min(b.faces)) {
        return None;
    }
    let pairs = a.faces as f64 * b.faces as f64;
    let average = dot(&a.sum, &b.sum) / pairs;
    let adjusted = average - SHARED_PHOTO_PENALTY * shared as f64;
    let bar = average_bar(pairs);
    (adjusted >= bar).then_some(adjusted - bar)
}

pub(super) fn average_bar(pairs: f64) -> f64 {
    AVERAGE_BAR + (SINGLE_FACE_BAR - AVERAGE_BAR) * pairs.powf(-BAR_SIZE_POWER)
}

pub(super) fn dot(a: &[f64], b: &[f64]) -> f64 {
    a.iter().zip(b).map(|(x, y)| x * y).sum()
}
