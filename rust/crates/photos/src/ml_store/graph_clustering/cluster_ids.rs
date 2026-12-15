use std::collections::HashMap;

use crate::face_clustering::new_cluster_id;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum Carryover {
    SameFacesOnly,
    MostFaces,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(super) struct GroupId {
    pub(super) id: String,
    pub(super) kept: bool,
}

pub(super) fn group_ids(
    groups: &[Vec<usize>],
    old_ids: &[Option<&str>],
    stored_sizes: &HashMap<String, usize>,
    carryover: Carryover,
) -> Vec<GroupId> {
    let mut claims: HashMap<&str, (usize, usize)> = HashMap::new();
    for (group, faces) in groups.iter().enumerate() {
        let Some((id, overlap)) = largest_overlap(faces, old_ids) else {
            continue;
        };
        let qualifies = match carryover {
            Carryover::SameFacesOnly => {
                overlap == faces.len() && stored_sizes.get(id) == Some(&overlap)
            }
            Carryover::MostFaces => overlap * 2 > faces.len(),
        };
        if !qualifies {
            continue;
        }
        let best = claims.entry(id).or_insert((overlap, group));
        if overlap > best.0 {
            *best = (overlap, group);
        }
    }
    let kept: HashMap<usize, &str> = claims
        .into_iter()
        .map(|(id, (_, group))| (group, id))
        .collect();
    (0..groups.len())
        .map(|group| match kept.get(&group) {
            Some(&id) => GroupId {
                id: id.to_owned(),
                kept: true,
            },
            None => GroupId {
                id: new_cluster_id(),
                kept: false,
            },
        })
        .collect()
}

fn largest_overlap<'a>(faces: &[usize], old_ids: &[Option<&'a str>]) -> Option<(&'a str, usize)> {
    let mut overlaps: HashMap<&str, usize> = HashMap::new();
    for &face in faces {
        if let Some(id) = old_ids[face] {
            *overlaps.entry(id).or_default() += 1;
        }
    }
    overlaps
        .into_iter()
        .max_by(|(a, a_overlap), (b, b_overlap)| a_overlap.cmp(b_overlap).then(b.cmp(a)))
}

#[cfg(test)]
mod tests {
    use std::collections::HashMap;

    use super::{Carryover, GroupId, group_ids};

    fn ids(
        groups: &[&[usize]],
        old_ids: &[Option<&str>],
        carryover: Carryover,
    ) -> Vec<Option<String>> {
        let mut stored_sizes: HashMap<String, usize> = HashMap::new();
        for &id in old_ids.iter().flatten() {
            *stored_sizes.entry(id.to_owned()).or_default() += 1;
        }
        ids_with_stored(groups, old_ids, &stored_sizes, carryover)
    }

    fn ids_with_stored(
        groups: &[&[usize]],
        old_ids: &[Option<&str>],
        stored_sizes: &HashMap<String, usize>,
        carryover: Carryover,
    ) -> Vec<Option<String>> {
        let groups: Vec<Vec<usize>> = groups.iter().map(|group| group.to_vec()).collect();
        group_ids(&groups, old_ids, stored_sizes, carryover)
            .into_iter()
            .map(|GroupId { id, kept }| kept.then_some(id))
            .collect()
    }

    fn kept(id: &str) -> Option<String> {
        Some(id.to_owned())
    }

    #[test]
    fn groups_keep_the_id_holding_more_than_half_of_their_faces() {
        let old_ids = [
            Some("a"),
            Some("a"),
            Some("a"),
            Some("b"),
            Some("b"),
            None,
            Some("c"),
            Some("c"),
        ];
        assert_eq!(
            ids(
                &[&[0, 1, 3], &[2, 4, 5], &[6, 7]],
                &old_ids,
                Carryover::MostFaces
            ),
            [kept("a"), None, kept("c")]
        );
    }

    #[test]
    fn an_old_id_goes_only_to_the_group_holding_most_of_it() {
        let old_ids = [Some("a"), Some("a"), Some("a"), Some("a"), Some("a")];
        assert_eq!(
            ids(&[&[0, 1], &[2, 3, 4]], &old_ids, Carryover::MostFaces),
            [None, kept("a")]
        );
        assert_eq!(
            ids(&[&[0], &[1], &[2, 3], &[4]], &old_ids, Carryover::MostFaces),
            [None, None, kept("a"), None]
        );
        assert_eq!(
            ids(&[&[0, 1], &[2, 3]], &old_ids[..4], Carryover::MostFaces),
            [kept("a"), None]
        );
    }

    #[test]
    fn lone_faces_keep_their_own_id() {
        let old_ids = [Some("a"), Some("b"), None];
        for carryover in [Carryover::MostFaces, Carryover::SameFacesOnly] {
            assert_eq!(
                ids(&[&[0], &[1], &[2]], &old_ids, carryover),
                [kept("a"), kept("b"), None]
            );
        }
    }

    #[test]
    fn a_first_run_keeps_an_id_only_for_exactly_the_same_faces() {
        let old_ids = [Some("a"), Some("a"), Some("b"), Some("b"), Some("b")];
        assert_eq!(
            ids(
                &[&[0, 1], &[2, 3], &[4]],
                &old_ids,
                Carryover::SameFacesOnly
            ),
            [kept("a"), None, None]
        );
    }

    #[test]
    fn a_first_run_counts_stored_faces_left_out_of_the_run() {
        let old_ids = [Some("a"), Some("a"), Some("b")];
        let stored_sizes = HashMap::from([("a".to_owned(), 3), ("b".to_owned(), 1)]);
        assert_eq!(
            ids_with_stored(
                &[&[0, 1], &[2]],
                &old_ids,
                &stored_sizes,
                Carryover::SameFacesOnly
            ),
            [None, kept("b")]
        );
    }

    #[test]
    fn new_ids_are_distinct() {
        let groups = vec![vec![0], vec![1], vec![2]];
        let assigned = group_ids(
            &groups,
            &[None, None, None],
            &HashMap::new(),
            Carryover::MostFaces,
        );
        assert!(assigned.iter().all(|group| !group.kept));
        assert_ne!(assigned[0].id, assigned[1].id);
        assert_ne!(assigned[1].id, assigned[2].id);
    }
}
