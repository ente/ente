use std::collections::HashSet;

use super::unreadable::UNREADABLE_FACE;
use super::{
    GraphFace, Join, JoinCandidate, JoinTargets, KnownFace, Membership, Neighbours, Placement,
    Quality, SuggestionCandidate, SuggestionTargets, UNREADABLE_FACE_ML_VERSION, UpdateFace,
    photo_rule_blocks, rank_for_everyone, rank_for_person, regroup, update,
};

struct Face {
    file_id: i64,
    embedding: Vec<f32>,
    quality: Quality,
    ml_version: i64,
}

fn direction(degrees: f64) -> Vec<f32> {
    let radians = degrees.to_radians();
    let mut embedding = vec![0.0; 192];
    embedding[0] = radians.cos() as f32;
    embedding[1] = radians.sin() as f32;
    embedding
}

fn face(file_id: i64, degrees: f64, quality: Quality) -> Face {
    Face {
        file_id,
        embedding: direction(degrees),
        quality,
        ml_version: 1,
    }
}

fn good(file_id: i64, degrees: f64) -> Face {
    face(file_id, degrees, Quality::Good)
}

fn weak(file_id: i64, degrees: f64) -> Face {
    face(file_id, degrees, Quality::Weak)
}

fn unreadable(file_id: i64) -> Face {
    Face {
        file_id,
        embedding: UNREADABLE_FACE.to_vec(),
        quality: Quality::Good,
        ml_version: UNREADABLE_FACE_ML_VERSION,
    }
}

struct Exact(Vec<Vec<(usize, f32)>>);

impl Exact {
    fn of(faces: &[&Face]) -> Self {
        Self::nearest(faces, faces.len())
    }

    fn nearest(faces: &[&Face], width: usize) -> Self {
        Self(
            faces
                .iter()
                .enumerate()
                .map(|(position, face)| {
                    let mut row: Vec<(usize, f32)> = faces
                        .iter()
                        .enumerate()
                        .filter(|&(other, _)| other != position)
                        .map(|(other, neighbour)| {
                            (other, cosine(&face.embedding, &neighbour.embedding))
                        })
                        .collect();
                    row.sort_by(|a, b| b.1.total_cmp(&a.1).then(a.0.cmp(&b.0)));
                    row.truncate(width);
                    row
                })
                .collect(),
        )
    }
}

impl Neighbours for Exact {
    fn similar_to(&self, face: usize) -> impl Iterator<Item = (usize, f32)> {
        self.0[face].iter().copied()
    }
}

fn cosine(a: &[f32], b: &[f32]) -> f32 {
    let norm = |v: &[f32]| v.iter().map(|x| x * x).sum::<f32>().sqrt();
    a.iter().zip(b).map(|(x, y)| x * y).sum::<f32>() / (norm(a) * norm(b))
}

fn graph_face(face: &Face) -> GraphFace<'_> {
    GraphFace {
        file_id: face.file_id,
        embedding: &face.embedding,
        quality: face.quality,
        ml_version: face.ml_version,
    }
}

fn regrouped(faces: &[Face]) -> Vec<Option<usize>> {
    regrouped_within(faces, faces.len())
}

fn regrouped_within(faces: &[Face], width: usize) -> Vec<Option<usize>> {
    let graph_faces: Vec<GraphFace<'_>> = faces.iter().map(graph_face).collect();
    regroup(
        &graph_faces,
        &Exact::nearest(&faces.iter().collect::<Vec<_>>(), width),
    )
}

fn updated(faces: &[(Face, Membership)]) -> Vec<Option<Placement>> {
    let update_faces: Vec<UpdateFace<'_>> = faces
        .iter()
        .map(|(face, membership)| UpdateFace {
            face: graph_face(face),
            membership: *membership,
        })
        .collect();
    let graph = Exact::of(&faces.iter().map(|(face, _)| face).collect::<Vec<_>>());
    update(&update_faces, &graph)
}

#[test]
fn strong_links_join_faces_from_different_photos() {
    let groups = regrouped(&[good(1, 0.0), good(2, 10.0), good(3, 20.0), good(4, 90.0)]);

    assert_eq!(groups, [Some(0), Some(0), Some(0), Some(1)]);
}

#[test]
fn strong_links_hold_when_only_one_face_lists_the_other() {
    let listed_last = [good(1, 0.0), good(2, -30.0), good(3, -30.0), good(4, 30.0)];
    let listed_first = [good(4, 30.0), good(1, 0.0), good(2, -30.0), good(3, -30.0)];

    assert_eq!(regrouped_within(&listed_last, 2), [Some(0); 4]);
    assert_eq!(regrouped_within(&listed_first, 2), [Some(0); 4]);
}

#[test]
fn faces_in_one_photo_never_share_a_group() {
    let groups = regrouped(&[good(1, 0.0), good(1, 3.0), good(2, 1.0)]);

    assert_eq!(groups, [Some(0), Some(1), Some(0)]);
}

#[test]
fn photo_rule_tolerates_one_shared_photo_once_the_smaller_group_has_twenty_faces() {
    assert!(photo_rule_blocks(2, 1000));
    assert!(photo_rule_blocks(1, 1));
    assert!(photo_rule_blocks(1, 19));
    assert!(!photo_rule_blocks(1, 20));
    assert!(!photo_rule_blocks(0, 1));
}

#[test]
fn groups_sharing_one_photo_merge_once_the_smaller_has_twenty_faces() {
    for (size, merges) in [(19, false), (20, true)] {
        let first = (0..size).map(|i| good(i, i as f64 * 0.01));
        let second = (0..size).map(|i| good(size - 1 + i, 30.0 + i as f64 * 0.01));
        let faces: Vec<Face> = first.chain(second).collect();

        let groups = regrouped(&faces);

        assert_eq!(groups[0] == groups[size as usize], merges, "{size} faces");
    }
}

#[test]
fn group_averages_merge_groups_that_no_strong_link_joins() {
    let groups = regrouped(&[
        good(1, 0.0),
        good(2, 1.0),
        good(3, 2.0),
        good(4, 39.0),
        good(5, 40.0),
        good(6, 41.0),
    ]);

    assert_eq!(groups, [Some(0); 6]);
}

#[test]
fn single_faces_need_the_strong_link_bar_to_merge() {
    let groups = regrouped(&[good(1, 0.0), good(2, 39.0)]);

    assert_eq!(groups, [Some(0), Some(1)]);
}

#[test]
fn unreadable_faces_are_not_clustered() {
    let groups = regrouped(&[unreadable(1), unreadable(2), good(3, 0.0)]);

    assert_eq!(groups, [None, None, Some(0)]);
}

#[test]
fn unreadable_gate_only_applies_to_the_model_it_was_built_for() {
    let faces = [1, 2].map(|file_id| Face {
        ml_version: UNREADABLE_FACE_ML_VERSION + 1,
        ..unreadable(file_id)
    });

    assert_eq!(regrouped(&faces), [Some(0), Some(0)]);
}

#[test]
fn weak_faces_join_the_clearly_closest_group_but_never_link_groups() {
    let groups = regrouped(&[
        good(1, 0.0),
        good(2, 1.0),
        good(3, 50.0),
        good(4, 51.0),
        weak(5, 25.5),
        weak(6, 12.0),
    ]);

    assert_eq!(groups, [Some(0), Some(0), Some(1), Some(1), None, Some(0)]);
}

#[test]
fn weak_faces_only_join_groups_of_two_or_more_faces() {
    let groups = regrouped(&[good(1, 0.0), weak(2, 1.0)]);

    assert_eq!(groups, [Some(0), None]);
}

#[test]
fn weak_faces_skip_groups_that_hold_their_photo() {
    let groups = regrouped(&[good(1, 0.0), good(2, 1.0), weak(1, 0.5)]);

    assert_eq!(groups, [Some(0), Some(0), None]);
}

#[test]
fn only_the_closest_weak_face_of_a_photo_joins_a_group() {
    let groups = regrouped(&[good(1, 0.0), good(2, 1.0), weak(3, 5.0), weak(3, 0.5)]);

    assert_eq!(groups, [Some(0), Some(0), None, Some(0)]);
}

#[test]
fn update_keeps_new_faces_out_of_groups_holding_their_photo() {
    let placements = updated(&[
        (good(1, 0.0), Membership::Grouped(7)),
        (weak(2, 0.5), Membership::Grouped(7)),
        (good(2, 1.0), Membership::New),
    ]);

    assert_eq!(
        placements,
        [
            Some(Placement::Existing(7)),
            Some(Placement::Existing(7)),
            Some(Placement::New(0)),
        ]
    );
}

#[test]
fn update_matches_weak_faces_against_good_members_only() {
    let placements = updated(&[
        (good(1, 0.0), Membership::Grouped(7)),
        (good(2, 1.0), Membership::Grouped(7)),
        (weak(3, 32.0), Membership::Grouped(7)),
        (weak(4, 64.0), Membership::New),
    ]);

    assert_eq!(
        placements,
        [
            Some(Placement::Existing(7)),
            Some(Placement::Existing(7)),
            Some(Placement::Existing(7)),
            None,
        ]
    );
}

#[test]
fn update_never_links_new_faces_through_ungrouped_faces() {
    let placements = updated(&[
        (good(1, 0.0), Membership::Ungrouped),
        (good(2, 35.0), Membership::New),
        (good(3, -35.0), Membership::New),
    ]);

    assert_eq!(
        placements,
        [None, Some(Placement::New(0)), Some(Placement::New(1))]
    );
}

#[test]
fn update_never_merges_two_existing_groups() {
    let faces = [
        (good(1, 0.0), Membership::Grouped(7)),
        (good(2, 2.0), Membership::Grouped(7)),
        (good(3, 20.0), Membership::Grouped(9)),
        (good(4, 22.0), Membership::Grouped(9)),
        (good(5, 11.0), Membership::New),
    ];

    let placements = updated(&faces);

    assert_eq!(
        placements[..4],
        [7, 7, 9, 9].map(|key| Some(Placement::Existing(key)))
    );
    assert!(matches!(placements[4], Some(Placement::Existing(7 | 9))));
    let one_run = regrouped(&faces.map(|(face, _)| face));
    assert_eq!(one_run, [Some(0); 5]);
}

#[test]
fn update_groups_new_faces_with_each_other_and_with_existing_groups() {
    let placements = updated(&[
        (good(1, 0.0), Membership::Grouped(3)),
        (good(2, 1.0), Membership::Grouped(3)),
        (good(3, 0.5), Membership::New),
        (good(4, 90.0), Membership::New),
        (good(5, 91.0), Membership::New),
        (weak(6, 90.5), Membership::New),
    ]);

    assert_eq!(
        placements,
        [
            Some(Placement::Existing(3)),
            Some(Placement::Existing(3)),
            Some(Placement::Existing(3)),
            Some(Placement::New(0)),
            Some(Placement::New(0)),
            Some(Placement::New(0)),
        ]
    );
}

#[test]
fn update_leaves_existing_faces_where_they_are() {
    let placements = updated(&[
        (weak(1, 0.0), Membership::Ungrouped),
        (good(2, 0.2), Membership::Grouped(0)),
        (good(3, 0.4), Membership::Grouped(0)),
        (good(4, 60.0), Membership::Grouped(1)),
        (good(5, 0.3), Membership::New),
    ]);

    assert_eq!(
        placements,
        [
            None,
            Some(Placement::Existing(0)),
            Some(Placement::Existing(0)),
            Some(Placement::Existing(1)),
            Some(Placement::Existing(0)),
        ]
    );
}

#[test]
fn grouping_is_deterministic() {
    let mut state: u64 = 0x2545_f491_4f6c_dd1d;
    let mut next = move || {
        state = state
            .wrapping_mul(6_364_136_223_846_793_005)
            .wrapping_add(1_442_695_040_888_963_407);
        state >> 33
    };
    let faces: Vec<Face> = (0..200)
        .map(|position| {
            let degrees = (next() % 12) as f64 * 30.0 + (next() % 1000) as f64 / 100.0;
            let quality = if position % 7 == 0 {
                Quality::Weak
            } else {
                Quality::Good
            };
            face(position / 3, degrees, quality)
        })
        .collect();

    let first = regrouped(&faces);

    assert!(first.iter().flatten().collect::<HashSet<_>>().len() > 1);
    for _ in 0..3 {
        assert_eq!(regrouped(&faces), first);
    }
}

struct Person {
    clusters: Vec<Vec<Face>>,
}

fn person(clusters: &[&[(i64, f64)]]) -> Person {
    Person {
        clusters: clusters
            .iter()
            .map(|faces| {
                faces
                    .iter()
                    .map(|&(file_id, degrees)| good(file_id, degrees))
                    .collect()
            })
            .collect(),
    }
}

fn joined(persons: &[Person], rejected: &[(Face, usize)], candidate: &[Face]) -> Option<Join> {
    joined_rejecting(persons, rejected, candidate, &HashSet::new())
}

fn joined_rejecting(
    persons: &[Person],
    rejected: &[(Face, usize)],
    candidate: &[Face],
    rejected_for: &HashSet<usize>,
) -> Option<Join> {
    let mut known = Vec::new();
    for (person, faces) in persons.iter().enumerate() {
        for (cluster, faces) in faces.clusters.iter().enumerate() {
            known.extend(faces.iter().map(|face| KnownFace {
                face: graph_face(face),
                member_of: Some(Join { person, cluster }),
                rejected_for: Vec::new(),
            }));
        }
    }
    known.extend(rejected.iter().map(|(face, person)| KnownFace {
        face: graph_face(face),
        member_of: None,
        rejected_for: vec![*person],
    }));
    let targets = JoinTargets::new(&known);
    let faces: Vec<GraphFace<'_>> = candidate.iter().map(graph_face).collect();
    let photos: Vec<i64> = candidate.iter().map(|face| face.file_id).collect();
    let proposal = targets.propose(&JoinCandidate {
        faces: &faces,
        rejected_for,
        photos: &photos,
    })?;
    let mut links = Vec::new();
    for &face in &proposal.good_faces {
        for &anchor in targets.anchors() {
            links.push((
                anchor,
                cosine(faces[face].embedding, known[anchor].face.embedding),
            ));
        }
    }
    targets
        .confirm(proposal.join, links)
        .then_some(proposal.join)
}

fn alice() -> Person {
    person(&[
        &[(1, 0.0), (2, 2.0), (3, 4.0), (4, 6.0)],
        &[(5, 60.0), (6, 62.0), (7, 64.0), (8, 66.0)],
    ])
}

#[test]
fn a_candidate_close_to_a_person_joins_their_nearest_cluster() {
    let persons = [alice()];

    assert_eq!(
        joined(&persons, &[], &[good(20, 1.0), good(21, 3.0)]),
        Some(Join {
            person: 0,
            cluster: 0
        })
    );
    assert_eq!(
        joined(&persons, &[], &[good(20, 63.0)]),
        Some(Join {
            person: 0,
            cluster: 1
        })
    );
}

#[test]
fn persons_take_joins_a_little_below_the_merge_bar() {
    let spread_over = |degrees: f64| {
        person(&[&[
            (1, 0.0),
            (2, 2.0),
            (3, 4.0),
            (4, degrees),
            (5, degrees + 2.0),
            (6, degrees + 4.0),
        ]])
    };

    assert_eq!(
        joined(&[spread_over(66.0)], &[], &[good(20, 2.0)]),
        Some(Join {
            person: 0,
            cluster: 0
        })
    );
    assert_eq!(joined(&[spread_over(75.0)], &[], &[good(20, 2.0)]), None);
}

#[test]
fn four_near_matches_carry_a_join_that_three_do_not() {
    let four = person(&[&[(1, 0.0), (2, 1.0), (3, 2.0), (4, 3.0)]]);
    let three = person(&[&[(1, 0.0), (2, 1.0), (3, 2.0)]]);

    assert_eq!(
        joined(&[four], &[], &[good(20, 41.0)]),
        Some(Join {
            person: 0,
            cluster: 0
        })
    );
    assert_eq!(joined(&[three], &[], &[good(20, 40.0)]), None);
}

#[test]
fn a_candidate_far_from_every_person_stays_unnamed() {
    assert_eq!(
        joined(&[alice()], &[], &[good(20, 120.0), good(21, 122.0)]),
        None
    );
}

#[test]
fn clusters_need_three_good_faces_to_take_joins() {
    let pair = person(&[&[(1, 0.0), (2, 2.0)]]);

    assert_eq!(joined(&[pair], &[], &[good(20, 1.0)]), None);
}

#[test]
fn weak_candidates_never_join() {
    assert_eq!(
        joined(&[alice()], &[], &[weak(20, 1.0), weak(21, 3.0)]),
        None
    );
}

#[test]
fn a_candidate_holding_a_face_rejected_for_the_person_never_joins_them() {
    let rejected_for = HashSet::from([0]);

    assert_eq!(
        joined_rejecting(&[alice()], &[], &[good(20, 1.0)], &rejected_for),
        None
    );
}

#[test]
fn a_candidate_sharing_photos_with_the_person_does_not_join() {
    assert_eq!(
        joined(&[alice()], &[], &[good(2, 1.0), good(21, 3.0)]),
        None
    );
}

#[test]
fn a_candidate_holding_two_faces_of_one_photo_does_not_join() {
    assert_eq!(
        joined(&[alice()], &[], &[good(20, 1.0), good(20, 3.0)]),
        None
    );
}

#[test]
fn a_lookalike_person_with_comparable_support_blocks_the_join() {
    let bob = person(&[&[(10, 8.0), (11, 9.0), (12, 10.0)]]);

    assert_eq!(joined(&[alice(), bob], &[], &[good(20, 5.0)]), None);
}

#[test]
fn faces_rejected_for_the_person_nearby_outweigh_thin_support() {
    let thin = person(&[&[(1, 0.0), (2, 2.0), (3, 4.0)]]);
    let rejected = [(good(10, 1.0), 0), (good(11, 3.0), 0), (good(12, 5.0), 0)];

    assert_eq!(
        joined(&[thin], &[], &[good(20, 2.5)]).map(|join| join.person),
        Some(0)
    );
    let thin = person(&[&[(1, 0.0), (2, 2.0), (3, 4.0)]]);
    assert_eq!(joined(&[thin], &rejected, &[good(20, 2.5)]), None);
}

struct Unnamed {
    faces: Vec<Face>,
    blocked_for: HashSet<usize>,
}

fn unnamed(faces: &[(i64, f64)]) -> Unnamed {
    Unnamed {
        faces: faces
            .iter()
            .map(|&(file_id, degrees)| good(file_id, degrees))
            .collect(),
        blocked_for: HashSet::new(),
    }
}

fn suggested(
    persons: &[Person],
    unnamed: &[Unnamed],
    person: Option<usize>,
) -> Vec<(usize, usize)> {
    let mut targets = SuggestionTargets::default();
    for (person, faces) in persons.iter().enumerate() {
        for faces in &faces.clusters {
            let faces: Vec<GraphFace<'_>> = faces.iter().map(graph_face).collect();
            targets.add_cluster(person, &faces);
        }
    }
    let found = unnamed.iter().enumerate().flat_map(|(index, cluster)| {
        let faces: Vec<GraphFace<'_>> = cluster.faces.iter().map(graph_face).collect();
        let candidate = SuggestionCandidate {
            faces: &faces,
            blocked_for: &cluster.blocked_for,
        };
        match person {
            Some(person) => targets
                .suggest_to(person, index, &candidate)
                .into_iter()
                .collect(),
            None => targets.suggest_to_anyone(index, &candidate),
        }
    });
    let found = found
        .filter(|suggestion| {
            let photos: Vec<i64> = unnamed[suggestion.candidate]
                .faces
                .iter()
                .map(|face| face.file_id)
                .collect();
            !targets.shares_too_many_photos(suggestion.person, &photos)
        })
        .collect();
    let ranked = match person {
        Some(_) => rank_for_person(found),
        None => rank_for_everyone(found),
    };
    ranked
        .into_iter()
        .map(|suggestion| (suggestion.person, suggestion.candidate))
        .collect()
}

#[test]
fn close_unnamed_clusters_are_suggested_closest_first() {
    let clusters = [
        unnamed(&[(20, 30.0), (21, 32.0), (22, 34.0), (23, 36.0), (24, 38.0)]),
        unnamed(&[
            (25, 150.0),
            (26, 152.0),
            (27, 154.0),
            (28, 156.0),
            (29, 158.0),
        ]),
        unnamed(&[(30, 10.0), (31, 12.0), (32, 14.0), (33, 16.0), (34, 18.0)]),
    ];

    assert_eq!(
        suggested(&[alice()], &clusters, Some(0)),
        vec![(0, 2), (0, 0)]
    );
}

#[test]
fn clusters_well_below_the_bar_are_not_suggested() {
    let clusters = [
        unnamed(&[(20, -44.0), (21, -46.0)]),
        unnamed(&[(22, -51.0), (23, -53.0)]),
    ];

    assert_eq!(suggested(&[alice()], &clusters, Some(0)), vec![(0, 0)]);
}

#[test]
fn clusters_closer_to_another_person_are_left_to_them() {
    let bob = person(&[&[(9, 40.0), (10, 42.0), (11, 44.0), (12, 46.0)]]);
    let persons = [alice(), bob];
    let clusters = [unnamed(&[(20, 38.0), (21, 40.0)])];

    assert_eq!(suggested(&persons, &clusters, Some(0)), vec![]);
    assert_eq!(suggested(&persons, &clusters, Some(1)), vec![(1, 0)]);
}

#[test]
fn clusters_rejected_for_a_person_are_never_suggested_to_them() {
    let mut cluster = unnamed(&[(20, 10.0), (21, 12.0)]);
    cluster.blocked_for.insert(0);

    assert_eq!(suggested(&[alice()], &[cluster], Some(0)), vec![]);
}

#[test]
fn clusters_sharing_photos_with_the_person_are_not_suggested() {
    let clusters = [unnamed(&[(1, 10.0), (21, 12.0)])];

    assert_eq!(suggested(&[alice()], &clusters, Some(0)), vec![]);
}

#[test]
fn bigger_clusters_come_before_closer_single_faces() {
    let clusters = [
        unnamed(&[(20, 3.0)]),
        unnamed(&[(21, 20.0), (22, 22.0), (23, 24.0), (24, 26.0), (25, 28.0)]),
    ];

    assert_eq!(suggested(&[alice()], &clusters, Some(0)), vec![(0, 1)]);
}

#[test]
fn everyone_gets_their_closest_cluster() {
    let bob = person(&[&[(9, 120.0), (10, 122.0), (11, 124.0), (12, 126.0)]]);
    let clusters = [
        unnamed(&[(20, 20.0), (21, 22.0)]),
        unnamed(&[(22, 123.0), (23, 125.0)]),
        unnamed(&[(24, 5.0), (25, 7.0)]),
    ];

    assert_eq!(
        suggested(&[alice(), bob], &clusters, None),
        vec![(1, 1), (0, 2)]
    );
}
