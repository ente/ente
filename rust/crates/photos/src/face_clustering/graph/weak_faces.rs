use std::collections::{HashMap, HashSet};

use super::{Input, Neighbours, Role};

const ATTACH_SIMILARITY: f64 = 0.8;
const ATTACH_MARGIN: f64 = 0.02;
const SMALLEST_GROUP: usize = 2;

#[derive(Clone, Copy)]
struct Choice {
    group: usize,
    similarity: f64,
}

pub(super) fn attach_weak_faces<N: Neighbours>(
    input: &Input<'_, N>,
    labels: &[usize],
) -> Vec<Option<usize>> {
    let anchors = Anchors::new(input, labels);
    let choices: Vec<Option<Choice>> = (0..input.len())
        .map(|face| {
            (input.is_new(face) && input.roles[face] == Role::Weak)
                .then(|| anchors.choice_for(input, face))
                .flatten()
        })
        .collect();
    let mut best_per_photo: HashMap<(usize, i64), (usize, f64)> = HashMap::new();
    for (face, choice) in choices.iter().enumerate() {
        let Some(choice) = choice else {
            continue;
        };
        let best = best_per_photo
            .entry((choice.group, input.file(face)))
            .or_insert((face, choice.similarity));
        if choice.similarity > best.1 {
            *best = (face, choice.similarity);
        }
    }
    choices
        .iter()
        .enumerate()
        .map(|(face, choice)| {
            choice
                .filter(|choice| best_per_photo[&(choice.group, input.file(face))].0 == face)
                .map(|choice| choice.group)
        })
        .collect()
}

struct Anchors<'a> {
    labels: &'a [usize],
    sizes: HashMap<usize, usize>,
    photos: HashMap<usize, HashSet<i64>>,
}

impl<'a> Anchors<'a> {
    fn new<N: Neighbours>(input: &Input<'_, N>, labels: &'a [usize]) -> Self {
        let mut sizes = HashMap::new();
        let mut photos: HashMap<usize, HashSet<i64>> = HashMap::new();
        for (face, &label) in labels.iter().enumerate() {
            if input.is_good(face) {
                *sizes.entry(label).or_insert(0) += 1;
            }
            if input.is_good(face) || !input.is_new(face) {
                photos.entry(label).or_default().insert(input.file(face));
            }
        }
        Self {
            labels,
            sizes,
            photos,
        }
    }

    fn choice_for<N: Neighbours>(&self, input: &Input<'_, N>, face: usize) -> Option<Choice> {
        let mut best: Vec<(usize, f32)> = Vec::new();
        for (neighbour, similarity) in input.neighbours_of(face) {
            let label = self.labels[neighbour];
            if !input.is_good(neighbour)
                || self.sizes.get(&label).copied().unwrap_or(0) < SMALLEST_GROUP
            {
                continue;
            }
            match best.iter_mut().find(|(group, _)| *group == label) {
                Some((_, top)) => *top = top.max(similarity),
                None => best.push((label, similarity)),
            }
        }
        let (target, top) = best
            .iter()
            .copied()
            .reduce(|winner, entry| if entry.1 > winner.1 { entry } else { winner })?;
        let runner_up = best
            .iter()
            .filter(|(group, _)| *group != target)
            .map(|&(_, similarity)| similarity)
            .reduce(f32::max)
            .unwrap_or(0.0);
        let (top, runner_up) = (f64::from(top), f64::from(runner_up));
        let shares_a_photo = self
            .photos
            .get(&target)
            .is_some_and(|photos| photos.contains(&input.file(face)));
        (top >= ATTACH_SIMILARITY && top - runner_up >= ATTACH_MARGIN && !shares_a_photo).then_some(
            Choice {
                group: target,
                similarity: top,
            },
        )
    }
}
