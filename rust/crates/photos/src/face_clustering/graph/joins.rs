use std::collections::{HashMap, HashSet};

use super::averages::{average_bar, dot};
use super::unreadable::UnreadableGate;
use super::{GraphFace, MAX_SHARED_PHOTO_FRACTION, Quality, unit_vector};

const SMALLEST_TARGET: usize = 3;
const OTHER_PERSON_SHARE: usize = 3;
const JOIN_BAR_BELOW_MERGE_BAR: f64 = 0.05;
const SUPPORT_RULES: [SupportRule; 2] = [
    SupportRule {
        link: 0.8,
        faces: 3,
    },
    SupportRule {
        link: 0.75,
        faces: 4,
    },
];

struct SupportRule {
    link: f32,
    faces: usize,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct Join {
    pub person: usize,
    pub cluster: usize,
}

#[derive(Clone, Debug)]
pub struct KnownFace<'a> {
    pub face: GraphFace<'a>,
    pub member_of: Option<Join>,
    pub rejected_for: Vec<usize>,
}

#[derive(Clone, Copy, Debug)]
pub struct JoinCandidate<'a> {
    pub faces: &'a [GraphFace<'a>],
    pub rejected_for: &'a HashSet<usize>,
    pub photos: &'a [i64],
}

#[derive(Clone, Debug, PartialEq)]
pub struct JoinProposal {
    pub join: Join,
    pub good_faces: Vec<usize>,
    pub margin: f64,
}

pub struct JoinTargets {
    targets: Vec<Target>,
    photos: HashMap<usize, HashSet<i64>>,
    supports: Vec<Option<usize>>,
    opposes: Vec<Vec<usize>>,
    anchors: Vec<usize>,
    gate: UnreadableGate,
}

struct Target {
    join: Join,
    sum: Vec<f64>,
    faces: usize,
}

impl JoinTargets {
    pub fn new(known: &[KnownFace<'_>]) -> Self {
        let gate = UnreadableGate::new();
        let mut sums: HashMap<Join, Target> = HashMap::new();
        let mut photos: HashMap<usize, HashSet<i64>> = HashMap::new();
        let mut supports = Vec::with_capacity(known.len());
        let mut opposes = Vec::with_capacity(known.len());
        let mut anchors = Vec::new();
        for (index, known) in known.iter().enumerate() {
            let good = is_good(&gate, &known.face);
            if let Some(join) = known.member_of {
                photos
                    .entry(join.person)
                    .or_default()
                    .insert(known.face.file_id);
                if good {
                    sums.entry(join)
                        .or_insert_with(|| Target {
                            join,
                            sum: vec![0.0; known.face.embedding.len()],
                            faces: 0,
                        })
                        .add(known.face.embedding);
                }
            }
            let anchor = good && (known.member_of.is_some() || !known.rejected_for.is_empty());
            if anchor {
                anchors.push(index);
            }
            supports.push(known.member_of.filter(|_| good).map(|join| join.person));
            opposes.push(if good {
                known.rejected_for.clone()
            } else {
                Vec::new()
            });
        }
        let mut targets: Vec<Target> = sums
            .into_values()
            .filter(|target| target.faces >= SMALLEST_TARGET)
            .collect();
        targets.sort_by_key(|target| target.join);
        Self {
            targets,
            photos,
            supports,
            opposes,
            anchors,
            gate,
        }
    }

    pub fn add_photo(&mut self, person: usize, file_id: i64) {
        self.photos.entry(person).or_default().insert(file_id);
    }

    pub fn anchors(&self) -> &[usize] {
        &self.anchors
    }

    pub fn has_targets(&self) -> bool {
        !self.targets.is_empty()
    }

    pub fn propose(&self, candidate: &JoinCandidate<'_>) -> Option<JoinProposal> {
        let good_faces: Vec<usize> = candidate
            .faces
            .iter()
            .enumerate()
            .filter(|(_, face)| is_good(&self.gate, face))
            .map(|(position, _)| position)
            .collect();
        let first = candidate.faces.get(*good_faces.first()?)?;
        let mut sum = vec![0.0; first.embedding.len()];
        for &face in &good_faces {
            for (total, value) in sum
                .iter_mut()
                .zip(unit_vector(candidate.faces[face].embedding))
            {
                *total += value;
            }
        }
        let size = good_faces.len() as f64;
        let mut best: Option<(&Target, f64)> = None;
        for target in &self.targets {
            let pairs = size * target.faces as f64;
            let margin =
                dot(&sum, &target.sum) / pairs - (average_bar(pairs) - JOIN_BAR_BELOW_MERGE_BAR);
            if best.is_none_or(|(_, best_margin)| margin > best_margin) {
                best = Some((target, margin));
            }
        }
        let (target, margin) = best?;
        let person = target.join.person;
        if margin < 0.0
            || candidate.rejected_for.contains(&person)
            || !self.photos_allow(person, candidate.photos)
        {
            return None;
        }
        Some(JoinProposal {
            join: target.join,
            good_faces,
            margin,
        })
    }

    pub fn photos_allow(&self, person: usize, photos: &[i64]) -> bool {
        let known = self.photos.get(&person);
        let mut seen = HashSet::new();
        let shared = photos
            .iter()
            .filter(|&&photo| {
                !seen.insert(photo) || known.is_some_and(|known| known.contains(&photo))
            })
            .count();
        shared as f64 <= MAX_SHARED_PHOTO_FRACTION * photos.len() as f64
    }

    pub fn confirm(&self, join: Join, links: impl IntoIterator<Item = (usize, f32)>) -> bool {
        let links: Vec<(usize, f32)> = links
            .into_iter()
            .filter(|&(anchor, _)| anchor < self.supports.len())
            .collect();
        SUPPORT_RULES
            .iter()
            .any(|rule| self.supported(join, &links, rule))
    }

    fn supported(&self, join: Join, links: &[(usize, f32)], rule: &SupportRule) -> bool {
        let mut support: HashMap<usize, HashSet<usize>> = HashMap::new();
        let mut against = HashSet::new();
        for &(anchor, similarity) in links {
            if similarity < rule.link {
                continue;
            }
            if let Some(person) = self.supports[anchor] {
                support.entry(person).or_default().insert(anchor);
            }
            if self.opposes[anchor].contains(&join.person) {
                against.insert(anchor);
            }
        }
        let own = support.get(&join.person).map_or(0, HashSet::len);
        let strongest_other = support
            .iter()
            .filter(|&(&person, _)| person != join.person)
            .map(|(_, anchors)| anchors.len())
            .max()
            .unwrap_or(0);
        own >= rule.faces && strongest_other * OTHER_PERSON_SHARE <= own && against.len() < own
    }
}

impl Target {
    fn add(&mut self, embedding: &[f32]) {
        for (total, value) in self.sum.iter_mut().zip(unit_vector(embedding)) {
            *total += value;
        }
        self.faces += 1;
    }
}

pub(super) fn is_good(gate: &UnreadableGate, face: &GraphFace<'_>) -> bool {
    face.quality == Quality::Good && !gate.blocks(face)
}
