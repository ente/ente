mod averages;
mod joins;
mod strong_links;
mod suggestions;
#[cfg(test)]
mod tests;
mod unreadable;
mod weak_faces;

use std::collections::{HashMap, HashSet};

pub use joins::{Join, JoinCandidate, JoinProposal, JoinTargets, KnownFace};
pub use suggestions::{
    Suggestion, SuggestionCandidate, SuggestionTargets, rank_for_everyone, rank_for_person,
};
pub use unreadable::UNREADABLE_FACE_ML_VERSION;

use averages::merge_by_averages;
use strong_links::join_strong_links;
use unreadable::UnreadableGate;
use weak_faces::attach_weak_faces;

const MAX_SHARED_PHOTO_FRACTION: f64 = 0.05;
const SMALLEST_NORM: f64 = 1e-12;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Quality {
    Good,
    Weak,
}

#[derive(Clone, Copy, Debug)]
pub struct GraphFace<'a> {
    pub file_id: i64,
    pub embedding: &'a [f32],
    pub quality: Quality,
    pub ml_version: i64,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Membership {
    New,
    Ungrouped,
    Grouped(usize),
}

#[derive(Clone, Copy, Debug)]
pub struct UpdateFace<'a> {
    pub face: GraphFace<'a>,
    pub membership: Membership,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Placement {
    Existing(usize),
    New(usize),
}

pub trait Neighbours {
    fn similar_to(&self, face: usize) -> impl Iterator<Item = (usize, f32)>;
}

pub fn regroup(faces: &[GraphFace<'_>], neighbours: &impl Neighbours) -> Vec<Option<usize>> {
    let membership = vec![Membership::New; faces.len()];
    let labels = group(faces, &membership, neighbours);
    let mut dense = HashMap::new();
    labels
        .into_iter()
        .map(|label| label.map(|label| numbered(&mut dense, label)))
        .collect()
}

pub fn update(faces: &[UpdateFace<'_>], neighbours: &impl Neighbours) -> Vec<Option<Placement>> {
    let membership: Vec<Membership> = faces.iter().map(|face| face.membership).collect();
    let faces: Vec<GraphFace<'_>> = faces.iter().map(|face| face.face).collect();
    let labels = group(&faces, &membership, neighbours);
    let existing: HashMap<usize, usize> = membership
        .iter()
        .zip(&labels)
        .filter_map(|(membership, label)| match (membership, label) {
            (Membership::Grouped(key), Some(label)) => Some((*label, *key)),
            _ => None,
        })
        .collect();
    let mut fresh = HashMap::new();
    labels
        .into_iter()
        .map(|label| {
            label.map(|label| match existing.get(&label) {
                Some(&key) => Placement::Existing(key),
                None => Placement::New(numbered(&mut fresh, label)),
            })
        })
        .collect()
}

fn numbered(numbers: &mut HashMap<usize, usize>, label: usize) -> usize {
    let next = numbers.len();
    *numbers.entry(label).or_insert(next)
}

fn group(
    faces: &[GraphFace<'_>],
    membership: &[Membership],
    neighbours: &impl Neighbours,
) -> Vec<Option<usize>> {
    let input = Input::new(faces, membership, neighbours);
    let linked = join_strong_links(&input);
    let labels = merge_by_averages(&input, &linked);
    let attached = attach_weak_faces(&input, &labels);
    (0..input.len())
        .map(|face| attached[face].or_else(|| input.keeps_its_group(face).then_some(labels[face])))
        .collect()
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Role {
    Good,
    Weak,
    Absent,
}

struct Input<'a, N> {
    faces: &'a [GraphFace<'a>],
    membership: &'a [Membership],
    roles: Vec<Role>,
    initial_group: Vec<usize>,
    frozen: Vec<bool>,
    neighbours: &'a N,
}

impl<'a, N: Neighbours> Input<'a, N> {
    fn new(faces: &'a [GraphFace<'a>], membership: &'a [Membership], neighbours: &'a N) -> Self {
        let gate = UnreadableGate::new();
        let roles = faces
            .iter()
            .zip(membership)
            .map(|(face, membership)| match face.quality {
                _ if *membership == Membership::Ungrouped || gate.blocks(face) => Role::Absent,
                Quality::Weak => Role::Weak,
                Quality::Good => Role::Good,
            })
            .collect();
        let mut existing_groups = HashMap::new();
        let mut frozen = Vec::new();
        let initial_group = membership
            .iter()
            .map(|membership| match membership {
                Membership::Grouped(key) => *existing_groups.entry(*key).or_insert_with(|| {
                    frozen.push(true);
                    frozen.len() - 1
                }),
                Membership::New | Membership::Ungrouped => {
                    frozen.push(false);
                    frozen.len() - 1
                }
            })
            .collect();
        Self {
            faces,
            membership,
            roles,
            initial_group,
            frozen,
            neighbours,
        }
    }

    fn len(&self) -> usize {
        self.faces.len()
    }

    fn groups(&self) -> usize {
        self.frozen.len()
    }

    fn is_good(&self, face: usize) -> bool {
        self.roles[face] == Role::Good
    }

    fn is_new(&self, face: usize) -> bool {
        self.membership[face] == Membership::New
    }

    fn file(&self, face: usize) -> i64 {
        self.faces[face].file_id
    }

    fn keeps_its_group(&self, face: usize) -> bool {
        match self.membership[face] {
            Membership::New => self.is_good(face),
            Membership::Ungrouped => false,
            Membership::Grouped(_) => true,
        }
    }

    fn neighbours_of(&self, face: usize) -> impl Iterator<Item = (usize, f32)> {
        let faces = self.len();
        self.neighbours
            .similar_to(face)
            .filter(move |&(neighbour, _)| neighbour < faces)
    }
}

fn photo_rule_blocks(shared_photos: usize, smaller_group: usize) -> bool {
    shared_photos >= 2
        || (shared_photos > 0
            && shared_photos as f64 / smaller_group as f64 > MAX_SHARED_PHOTO_FRACTION)
}

fn shared_photos(a: &HashSet<i64>, b: &HashSet<i64>) -> usize {
    let (small, large) = if a.len() <= b.len() { (a, b) } else { (b, a) };
    small.iter().filter(|photo| large.contains(photo)).count()
}

fn unit_vector(values: &[f32]) -> Vec<f64> {
    let norm = values
        .iter()
        .map(|&value| f64::from(value) * f64::from(value))
        .sum::<f64>()
        .sqrt()
        .max(SMALLEST_NORM);
    values
        .iter()
        .map(|&value| f64::from(value) / norm)
        .collect()
}

fn root(parent: &mut [usize], mut node: usize) -> usize {
    while parent[node] != node {
        parent[node] = parent[parent[node]];
        node = parent[node];
    }
    node
}
