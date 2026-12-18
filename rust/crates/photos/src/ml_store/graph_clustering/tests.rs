use std::collections::{BTreeMap, HashMap, HashSet};
use std::time::{Duration, UNIX_EPOCH};

use ente_vecdb::SearchParams;

use super::schedule::{CLUSTERING_VERSION_KEY, GRAPH_CLUSTERING_VERSION};
use super::{GraphClustering, GraphClusteringRequest, GraphRegroup, GraphUpdate, RegroupPolicy};
use crate::ml_db::FaceRow;
use crate::ml_db::tests::deny_cluster_summary_inserts_after;
use crate::ml_store::tests::{
    DB_FILE, assign, face, index_path, live_count, lose_index_files, meta, one_hot, open, seed,
    summary_of,
};
use crate::ml_store::{Error, FaceClusteringRequest, Index, MlStore, RegroupReason};

fn request(
    file_ids: impl IntoIterator<Item = i64>,
    regroup: RegroupPolicy,
) -> GraphClusteringRequest {
    GraphClusteringRequest {
        file_ids: file_ids.into_iter().collect(),
        regroup,
        caught_up: Some(true),
        expected_epoch: None,
        rejected_faces: HashMap::new(),
    }
}

fn clustered(store: &MlStore, request: &GraphClusteringRequest) -> GraphClustering {
    store
        .cluster_faces_by_graph_at(request, UNIX_EPOCH + Duration::from_secs(1))
        .unwrap()
}

fn regrouped(store: &MlStore, request: &GraphClusteringRequest) -> GraphRegroup {
    match clustered(store, request) {
        GraphClustering::Regrouped(regroup) => regroup,
        other => panic!("expected a regroup, got {other:?}"),
    }
}

fn updated(store: &MlStore, request: &GraphClusteringRequest) -> GraphUpdate {
    match clustered(store, request) {
        GraphClustering::Updated(update) => update,
        other => panic!("expected an update, got {other:?}"),
    }
}

fn clusters(store: &MlStore) -> BTreeMap<String, Vec<i64>> {
    store
        .db()
        .get_all_cluster_id_to_face_ids()
        .unwrap()
        .into_iter()
        .map(|(cluster_id, face_ids)| {
            let mut files: Vec<i64> = face_ids
                .iter()
                .map(|face_id| face_id.split('_').next().unwrap().parse().unwrap())
                .collect();
            files.sort_unstable();
            (cluster_id, files)
        })
        .collect()
}

fn groups(store: &MlStore) -> Vec<Vec<i64>> {
    let mut groups: Vec<Vec<i64>> = clusters(store).into_values().collect();
    groups.sort();
    groups
}

fn cluster_of(store: &MlStore, file_id: i64) -> String {
    store
        .db()
        .get_cluster_id_for_face_id(&format!("{file_id}_0"))
        .unwrap()
        .unwrap()
}

fn has_summary(store: &MlStore, cluster_id: &str) -> bool {
    !store
        .db()
        .get_cluster_to_cluster_summary(&[cluster_id.to_owned()])
        .unwrap()
        .is_empty()
}

fn weak(file_id: i64, degrees: f64) -> FaceRow {
    FaceRow {
        score: 0.82,
        blur: 20.0,
        ..face(file_id, degrees)
    }
}

fn add(store: &MlStore, faces: &[(i64, f64)]) {
    let rows: Vec<FaceRow> = faces
        .iter()
        .map(|&(file_id, degrees)| face(file_id, degrees))
        .collect();
    store.bulk_insert_faces(&rows).unwrap();
}

fn two_people(store: &MlStore) {
    seed(
        store,
        &[(1, 0.0), (2, 5.0), (3, 10.0), (4, 90.0), (5, 95.0)],
    );
}

#[test]
fn the_first_run_regroups_unnamed_faces_under_new_ids_and_leaves_persons_alone() {
    let (_directory, store) = open();
    store.fill_cluster_centroid_index(false).unwrap();
    two_people(&store);
    seed(&store, &[(6, 2.0), (7, 180.0)]);
    assign(
        &store,
        &[
            (1, "mixed"),
            (2, "mixed"),
            (4, "mixed"),
            (5, "mixed"),
            (6, "named"),
            (7, "lone"),
        ],
    );
    store.assign_cluster_to_person("person", "named").unwrap();
    store
        .cluster_summary_update(&HashMap::from([
            crate::ml_store::tests::centroid("mixed", 0),
            crate::ml_store::tests::centroid("lone", 1),
        ]))
        .unwrap();

    let regroup = regrouped(&store, &request(1..=7, RegroupPolicy::WhenDue));

    assert_eq!(regroup.reason, RegroupReason::FirstRun);
    assert_eq!(regroup.faces, 6);
    assert_eq!(
        (regroup.groups, regroup.lone_faces, regroup.kept_ids),
        (2, 1, 1)
    );
    assert_eq!(
        groups(&store),
        [vec![1, 2, 3], vec![4, 5], vec![6], vec![7]]
    );
    assert_eq!(cluster_of(&store, 6), "named");
    assert_eq!(cluster_of(&store, 7), "lone");
    for file_id in [1, 4] {
        let cluster_id = cluster_of(&store, file_id);
        assert_ne!(cluster_id, "mixed");
        assert!(store.contains(Index::ClusterCentroid, &cluster_id).unwrap());
    }
    assert_eq!(summary_of(&store, &cluster_of(&store, 1)).1, 3);
    assert!(!has_summary(&store, "mixed"));
    assert!(!store.contains(Index::ClusterCentroid, "mixed").unwrap());
    assert_eq!(
        meta(&store, CLUSTERING_VERSION_KEY).as_deref(),
        Some(GRAPH_CLUSTERING_VERSION)
    );
}

#[test]
fn without_a_full_run_the_first_regroup_waits() {
    let (_directory, store) = open();
    two_people(&store);

    assert_eq!(
        clustered(&store, &request(1..=5, RegroupPolicy::Never)),
        GraphClustering::Deferred
    );
    assert!(groups(&store).is_empty());
    assert_eq!(meta(&store, CLUSTERING_VERSION_KEY), None);

    let first = regrouped(&store, &request(1..=5, RegroupPolicy::WhenDue));
    assert_eq!(first.reason, RegroupReason::FirstRun);
    assert_eq!(groups(&store), [vec![1, 2, 3], vec![4, 5]]);
}

#[test]
fn updates_place_new_faces_without_moving_existing_ones() {
    let (_directory, store) = open();
    two_people(&store);
    seed(&store, &[(6, 50.0)]);
    regrouped(&store, &request(1..=6, RegroupPolicy::WhenDue));
    let before = clusters(&store);
    add(&store, &[(7, 3.0), (8, 180.0), (9, 182.0), (10, 52.0)]);

    let update = updated(&store, &request(1..=10, RegroupPolicy::Never));

    assert_eq!(update.new_faces, 4);
    assert_eq!(update.joined_existing, 2);
    assert_eq!((update.new_groups, update.lone_faces), (1, 0));
    assert_eq!(
        groups(&store),
        [vec![1, 2, 3, 7], vec![4, 5], vec![6, 10], vec![8, 9]]
    );
    for (cluster_id, files) in before {
        let current = &clusters(&store)[&cluster_id];
        assert!(files.iter().all(|file| current.contains(file)));
    }
    assert_eq!(summary_of(&store, &cluster_of(&store, 1)).1, 4);
    assert_eq!(summary_of(&store, &cluster_of(&store, 8)).1, 2);
    assert_eq!(meta(&store, "clustering.added_faces").as_deref(), Some("4"));
    assert_eq!(
        clustered(&store, &request(1..=10, RegroupPolicy::Never)),
        GraphClustering::UpToDate
    );
}

#[test]
fn weak_new_faces_join_a_group_or_get_their_own_cluster() {
    let (_directory, store) = open();
    two_people(&store);
    regrouped(&store, &request(1..=5, RegroupPolicy::WhenDue));
    store
        .bulk_insert_faces(&[weak(6, 4.0), weak(7, 140.0)])
        .unwrap();

    let update = updated(&store, &request(1..=7, RegroupPolicy::Never));

    assert_eq!((update.joined_existing, update.lone_faces), (1, 1));
    assert_eq!(groups(&store), [vec![1, 2, 3, 6], vec![4, 5], vec![7]]);
}

#[test]
fn later_regroups_keep_the_ids_of_the_groups_they_mostly_hold() {
    let (_directory, store) = open();
    store.fill_cluster_centroid_index(false).unwrap();
    two_people(&store);
    seed(&store, &[(6, 140.0)]);
    regrouped(&store, &request(1..=6, RegroupPolicy::WhenDue));
    let first = cluster_of(&store, 1);
    let second = cluster_of(&store, 4);
    let lone = cluster_of(&store, 6);

    let unchanged = regrouped(&store, &request(1..=6, RegroupPolicy::Now));
    assert_eq!(unchanged.reason, RegroupReason::Requested);
    assert_eq!((unchanged.kept_ids, unchanged.moved_faces), (3, 0));

    store
        .force_update_cluster_ids(&HashMap::from([("6_0".to_owned(), first.clone())]))
        .unwrap();
    add(&store, &[(7, 7.0)]);
    let regroup = regrouped(&store, &request(1..=7, RegroupPolicy::Now));

    assert_eq!((regroup.kept_ids, regroup.moved_faces), (2, 2));
    assert_eq!(clusters(&store)[&first], [1, 2, 3, 7]);
    assert_eq!(clusters(&store)[&second], [4, 5]);
    assert!(![first.as_str(), lone.as_str()].contains(&cluster_of(&store, 6).as_str()));
    assert_eq!(summary_of(&store, &first).1, 4);
}

#[test]
fn regroups_clear_the_cached_covers_of_clusters_they_change() {
    let (_directory, store) = open();
    two_people(&store);
    regrouped(&store, &request(1..=5, RegroupPolicy::WhenDue));
    let first = cluster_of(&store, 1);
    let second = cluster_of(&store, 4);
    store
        .put_face_id_cached_for_person_or_cluster(&first, "1_0")
        .unwrap();
    store
        .put_face_id_cached_for_person_or_cluster(&second, "4_0")
        .unwrap();
    add(&store, &[(6, 3.0)]);

    regrouped(&store, &request(1..=6, RegroupPolicy::Now));

    let cover = |cluster_id: &str| {
        store
            .db()
            .get_face_id_used_for_person_or_cluster(cluster_id)
            .unwrap()
    };
    assert_eq!(cover(&first), None);
    assert_eq!(cover(&second).as_deref(), Some("4_0"));
}

#[test]
fn growth_and_a_finished_backlog_bring_the_next_regroup() {
    let (_directory, store) = open();
    two_people(&store);
    let mut mid_backlog = request(1..=6, RegroupPolicy::WhenDue);
    mid_backlog.caught_up = Some(false);
    regrouped(&store, &mid_backlog);
    add(&store, &[(6, 3.0)]);

    updated(&store, &mid_backlog);
    add(&store, &[(7, 4.0)]);
    let regroup = regrouped(&store, &request(1..=7, RegroupPolicy::WhenDue));
    assert_eq!(regroup.reason, RegroupReason::BacklogDone);

    let more: Vec<(i64, f64)> = (8..=57)
        .map(|file_id| (file_id, 0.1 * file_id as f64))
        .collect();
    add(&store, &more[..42]);
    updated(&store, &request(1..=57, RegroupPolicy::WhenDue));
    add(&store, &more[42..]);
    let regroup = regrouped(&store, &request(1..=57, RegroupPolicy::WhenDue));
    assert_eq!((regroup.reason, regroup.faces), (RegroupReason::Growth, 57));
}

#[test]
fn faces_of_unknown_files_are_left_out_and_pruned_until_clustered() {
    let (_directory, store) = open();
    two_people(&store);
    seed(&store, &[(6, 0.0), (7, 2.0)]);
    assign(&store, &[(7, "kept")]);

    let regroup = regrouped(&store, &request(1..=5, RegroupPolicy::WhenDue));

    assert_eq!(regroup.faces, 5);
    assert!(
        store
            .db()
            .get_faces_for_given_file_id(6)
            .unwrap()
            .is_empty()
    );
    assert_eq!(cluster_of(&store, 7), "kept");
}

#[test]
fn a_failed_write_leaves_every_cluster_as_it_was() {
    let (directory, store) = open();
    two_people(&store);
    assign(&store, &[(1, "a"), (2, "a"), (3, "b"), (4, "b"), (5, "b")]);
    let before = clusters(&store);
    deny_cluster_summary_inserts_after(&directory.path().join(DB_FILE), 0);

    assert!(matches!(
        store.cluster_faces_by_graph(&request(1..=5, RegroupPolicy::WhenDue)),
        Err(Error::Database(_))
    ));
    assert_eq!(clusters(&store), before);
    assert_eq!(meta(&store, CLUSTERING_VERSION_KEY), None);
}

#[test]
fn concurrent_cluster_changes_make_the_run_stale() {
    let (_directory, store) = open();
    two_people(&store);
    let mut stale = request(1..=5, RegroupPolicy::WhenDue);
    stale.expected_epoch = Some(store.current_cluster_mutation_epoch());
    store
        .force_update_cluster_ids(&HashMap::from([("1_0".to_owned(), "manual".to_owned())]))
        .unwrap();

    assert!(matches!(
        store.cluster_faces_by_graph(&stale),
        Err(Error::StaleClusteringRun)
    ));
    assert_eq!(groups(&store), [vec![1]]);
    assert!(matches!(
        store.write_clustering_if_epoch_matches(0, crate::ml_db::ClusteringWrite::default()),
        Err(Error::StaleClusteringRun)
    ));
}

#[test]
fn updates_wait_for_a_full_run_when_the_face_index_needs_filling() {
    let (_directory, store) = open();
    two_people(&store);
    regrouped(&store, &request(1..=5, RegroupPolicy::WhenDue));
    super::super::state::mark_stale(store.db(), Index::Face).unwrap();
    add(&store, &[(6, 3.0)]);

    assert_eq!(
        clustered(&store, &request(1..=6, RegroupPolicy::Never)),
        GraphClustering::Deferred
    );
    let update = updated(&store, &request(1..=6, RegroupPolicy::WhenDue));
    assert_eq!(update.joined_existing, 1);
}

#[test]
fn turning_the_old_clustering_on_and_off_again_reruns_no_first_regroup() {
    let (_directory, store) = open();
    two_people(&store);
    regrouped(&store, &request(1..=5, RegroupPolicy::WhenDue));
    let first = cluster_of(&store, 1);
    seed(&store, &[(6, 2.0)]);

    let mut run = store
        .start_face_clustering(FaceClusteringRequest {
            file_creation_times: (1..=6).map(|file_id| (file_id, file_id)).collect(),
            rejected_cluster_ids: HashMap::new(),
            distance_threshold: 0.24,
            expected_epoch: None,
        })
        .unwrap();
    while store.cluster_next_bucket(&mut run).unwrap().is_some() {}
    assert_eq!(cluster_of(&store, 6), first);
    add(&store, &[(7, 92.0)]);

    let update = updated(&store, &request(1..=7, RegroupPolicy::WhenDue));
    assert_eq!(update.joined_existing, 1);
    let kept: HashSet<String> = clusters(&store).into_keys().collect();
    assert!(kept.contains(&first));
}

#[test]
fn a_month_without_a_regroup_brings_one_once_faces_were_added() {
    let (_directory, store) = open();
    two_people(&store);
    regrouped(&store, &request(1..=5, RegroupPolicy::WhenDue));
    let later = UNIX_EPOCH + Duration::from_secs(1 + 30 * 24 * 60 * 60);

    assert_eq!(
        store
            .cluster_faces_by_graph_at(&request(1..=6, RegroupPolicy::WhenDue), later)
            .unwrap(),
        GraphClustering::UpToDate
    );
    add(&store, &[(6, 3.0)]);
    let clustering = store
        .cluster_faces_by_graph_at(&request(1..=6, RegroupPolicy::WhenDue), later)
        .unwrap();
    assert!(matches!(
        clustering,
        GraphClustering::Regrouped(GraphRegroup {
            reason: RegroupReason::Age,
            ..
        })
    ));
}

struct Noise(u64);

impl Noise {
    fn uniform(&mut self) -> f64 {
        self.0 = self
            .0
            .wrapping_mul(6_364_136_223_846_793_005)
            .wrapping_add(1_442_695_040_888_963_407);
        ((self.0 >> 11) as f64 + 0.5) / (1_u64 << 53) as f64
    }

    fn gaussian(&mut self) -> f64 {
        let (u, v) = (self.uniform(), self.uniform());
        (-2.0 * u.ln()).sqrt() * (std::f64::consts::TAU * v).cos()
    }

    fn direction(&mut self) -> Vec<f64> {
        let values: Vec<f64> = (0..192).map(|_| self.gaussian()).collect();
        let norm = values.iter().map(|value| value * value).sum::<f64>().sqrt();
        values.into_iter().map(|value| value / norm).collect()
    }
}

fn crowd(people: usize, faces_each: usize) -> Vec<FaceRow> {
    let mut noise = Noise(417);
    let centres: Vec<Vec<f64>> = (0..people).map(|_| noise.direction()).collect();
    let mut rows = Vec::new();
    for index in 0..people * faces_each {
        let spread = 0.02 + 0.03 * noise.uniform();
        let centre = &centres[index % people];
        let wander = noise.direction();
        let embedding: Vec<f64> = centre
            .iter()
            .zip(&wander)
            .map(|(centre, wander)| centre + spread * 14.0 * wander)
            .collect();
        let file_id = 1_000 + (noise.uniform() * 600.0) as i64;
        let weak = noise.uniform() < 0.15;
        rows.push(FaceRow {
            face_id: format!("{file_id}_{index}"),
            embedding,
            blur: if weak { 30.0 } else { 300.0 },
            ..face(file_id, 0.0)
        });
    }
    rows
}

#[test]
fn updates_place_new_faces_as_an_update_over_every_unnamed_face_would() {
    let (_directory, store) = open();
    let rows = crowd(14, 24);
    let (old, new) = rows.split_at(rows.len() * 3 / 4);
    store.bulk_insert_faces(old).unwrap();
    let file_ids: HashSet<i64> = rows.iter().map(|row| row.file_id).collect();
    let everything = GraphClusteringRequest {
        file_ids,
        regroup: RegroupPolicy::WhenDue,
        caught_up: Some(true),
        expected_epoch: None,
        rejected_faces: HashMap::new(),
    };
    regrouped(&store, &everything);
    store.bulk_insert_faces(new).unwrap();

    let mut faces = store.db().get_faces_for_clustering().unwrap();
    faces.sort_by(|a, b| a.face_id.cmp(&b.face_id));
    let new_ids: Vec<String> = faces
        .iter()
        .filter(|face| face.cluster_id.is_none())
        .map(|face| face.face_id.clone())
        .collect();
    let all_ids: Vec<String> = faces.iter().map(|face| face.face_id.clone()).collect();
    let found = store
        .face_neighbours_among(&new_ids, &all_ids, super::FACE_GRAPH_WIDTH)
        .unwrap();
    let positions: HashMap<&str, usize> = all_ids
        .iter()
        .enumerate()
        .map(|(position, face_id)| (face_id.as_str(), position))
        .collect();
    let rows = super::Rows(
        all_ids
            .iter()
            .map(|face_id| {
                found
                    .get(face_id)
                    .into_iter()
                    .flatten()
                    .map(|(neighbour, similarity)| (positions[neighbour.as_str()], *similarity))
                    .collect()
            })
            .collect(),
    );
    let mut keys: HashMap<&str, usize> = HashMap::new();
    let mut key_ids: Vec<&str> = Vec::new();
    let graph_faces = super::graph_faces(&faces);
    let input: Vec<crate::face_clustering::graph::UpdateFace<'_>> = faces
        .iter()
        .zip(&graph_faces)
        .map(
            |(face, &graph_face)| crate::face_clustering::graph::UpdateFace {
                face: graph_face,
                membership: match face.cluster_id.as_deref() {
                    Some(cluster_id) => {
                        super::Membership::Grouped(*keys.entry(cluster_id).or_insert_with(|| {
                            key_ids.push(cluster_id);
                            key_ids.len() - 1
                        }))
                    }
                    None => super::Membership::New,
                },
            },
        )
        .collect();
    let expected = crate::face_clustering::graph::update(&input, &rows);

    let update = updated(
        &store,
        &GraphClusteringRequest {
            regroup: RegroupPolicy::Never,
            ..everything
        },
    );

    assert_eq!(update.new_faces, new.len());
    let mut fresh: HashMap<usize, String> = HashMap::new();
    let mut joined = 0;
    for (face, placement) in faces.iter().zip(expected) {
        if face.cluster_id.is_some() {
            continue;
        }
        let placed = cluster_of_face(&store, &face.face_id);
        match placement {
            Some(super::Placement::Existing(key)) => {
                joined += 1;
                assert_eq!(placed, key_ids[key], "{}", face.face_id);
            }
            Some(super::Placement::New(group)) => {
                assert!(!keys.contains_key(placed.as_str()), "{}", face.face_id);
                assert_eq!(
                    fresh.entry(group).or_insert_with(|| placed.clone()),
                    &placed
                );
            }
            None => {
                assert!(!keys.contains_key(placed.as_str()), "{}", face.face_id);
                assert_eq!(
                    store.db().get_face_ids_for_cluster(&placed).unwrap().len(),
                    1
                );
            }
        }
    }
    assert_eq!(update.joined_existing, joined);
    assert!(joined > new.len() / 2, "{joined} of {} joined", new.len());
    assert!(update.new_groups + update.lone_faces > 0);
}

fn cluster_of_face(store: &MlStore, face_id: &str) -> String {
    store
        .db()
        .get_cluster_id_for_face_id(face_id)
        .unwrap()
        .unwrap()
}

#[test]
fn a_first_run_keeps_no_old_id_whose_faces_were_partly_left_out() {
    let (_directory, store) = open();
    seed(&store, &[(1, 0.0), (2, 1.0), (3, 90.0)]);
    assign(&store, &[(1, "mixed"), (2, "mixed"), (3, "mixed")]);

    let first = regrouped(&store, &request(1..=2, RegroupPolicy::WhenDue));

    assert_eq!(first.kept_ids, 0);
    assert_ne!(cluster_of(&store, 1), "mixed");
    assert_eq!(cluster_of(&store, 3), "mixed");
    assert_eq!(summary_of(&store, "mixed").1, 1);
    assert_eq!(
        clustered(&store, &request(1..=3, RegroupPolicy::WhenDue)),
        GraphClustering::UpToDate
    );
    assert_eq!(groups(&store), [vec![1, 2], vec![3]]);
}

#[test]
fn failed_writes_leave_the_centroid_index_as_it_was() {
    let (directory, store) = open();
    store.fill_cluster_centroid_index(false).unwrap();
    two_people(&store);
    regrouped(&store, &request(1..=5, RegroupPolicy::WhenDue));
    assert_eq!(
        meta(&store, "cluster_centroid.fill").as_deref(),
        Some("filled")
    );
    let first = cluster_of(&store, 1);
    let centroids = live_count(&store, Index::ClusterCentroid);
    let centroid = store.get_vector(Index::ClusterCentroid, &first).unwrap();
    add(&store, &[(6, 30.0)]);
    deny_cluster_summary_inserts_after(&directory.path().join(DB_FILE), 0);

    for regroup in [RegroupPolicy::WhenDue, RegroupPolicy::Now] {
        assert!(matches!(
            store.cluster_faces_by_graph(&request(1..=6, regroup)),
            Err(Error::Database(_))
        ));
    }

    assert_eq!(live_count(&store, Index::ClusterCentroid), centroids);
    assert_eq!(
        store.get_vector(Index::ClusterCentroid, &first).unwrap(),
        centroid
    );
    assert_eq!(
        meta(&store, "cluster_centroid.fill").as_deref(),
        Some("filled")
    );
}

#[test]
fn a_failed_centroid_write_keeps_the_clusters_and_leaves_the_index_to_be_refilled() {
    let (directory, store) = open();
    std::fs::create_dir(index_path(&directory, Index::ClusterCentroid)).unwrap();
    store
        .db()
        .set_meta("cluster_centroid.fill", "filled")
        .unwrap();
    two_people(&store);

    regrouped(&store, &request(1..=5, RegroupPolicy::WhenDue));

    assert_eq!(groups(&store), [vec![1, 2, 3], vec![4, 5]]);
    assert_eq!(meta(&store, "cluster_centroid.fill"), None);
    assert_eq!(
        meta(&store, CLUSTERING_VERSION_KEY).as_deref(),
        Some(GRAPH_CLUSTERING_VERSION)
    );
}

#[test]
fn resetting_clusters_brings_back_the_first_run() {
    let (_directory, store) = open();
    two_people(&store);
    regrouped(&store, &request(1..=5, RegroupPolicy::WhenDue));

    store.drop_clusters_and_person_table(false).unwrap();

    assert_eq!(meta(&store, CLUSTERING_VERSION_KEY), None);
    assert_eq!(
        clustered(&store, &request(1..=5, RegroupPolicy::Never)),
        GraphClustering::Deferred
    );
    assert_eq!(
        regrouped(&store, &request(1..=5, RegroupPolicy::WhenDue)).reason,
        RegroupReason::FirstRun
    );
}

fn centroid_drift(store: &MlStore, cluster_id: &str) -> f32 {
    let ids = vec![cluster_id.to_owned()];
    store
        .search_cluster_centroids(&ids, ids.clone(), 1, 2.0)
        .unwrap()[0][0]
        .distance
}

fn every_summary_has_a_centroid(store: &MlStore) -> bool {
    i64::try_from(live_count(store, Index::ClusterCentroid)).unwrap()
        == store.db().count_cluster_summaries().unwrap()
}

#[test]
fn lost_centroid_index_files_are_rebuilt_in_full_after_clustering() {
    let (directory, store) = open();
    store.fill_cluster_centroid_index(false).unwrap();
    two_people(&store);
    regrouped(&store, &request(1..=5, RegroupPolicy::WhenDue));
    let path = index_path(&directory, Index::ClusterCentroid);

    lose_index_files(&store, &path);
    add(&store, &[(6, 3.0)]);
    updated(&store, &request(1..=6, RegroupPolicy::Never));
    assert_eq!(meta(&store, "cluster_centroid.fill"), None);
    store.fill_cluster_centroid_index(false).unwrap();
    assert!(every_summary_has_a_centroid(&store));

    lose_index_files(&store, &path);
    regrouped(&store, &request(1..=6, RegroupPolicy::Now));
    store.fill_cluster_centroid_index(false).unwrap();
    assert!(every_summary_has_a_centroid(&store));
}

#[test]
fn clustering_during_an_unfinished_centroid_rebuild_restarts_it() {
    let (_directory, store) = open();
    store.fill_cluster_centroid_index(false).unwrap();
    two_people(&store);
    regrouped(&store, &request(1..=5, RegroupPolicy::WhenDue));
    let first = cluster_of(&store, 1);
    store
        .db()
        .set_meta("cluster_centroid.fill", "filling")
        .unwrap();
    store.db().set_meta("cluster_centroid.cursor", "").unwrap();

    add(&store, &[(6, 30.0)]);
    updated(&store, &request(1..=6, RegroupPolicy::Never));

    assert_eq!(
        meta(&store, "cluster_centroid.fill").as_deref(),
        Some("stale")
    );
    store.fill_cluster_centroid_index(false).unwrap();
    assert_eq!(
        meta(&store, "cluster_centroid.fill").as_deref(),
        Some("filled")
    );
    assert!(every_summary_has_a_centroid(&store));
    assert!(centroid_drift(&store, &first) < 1e-3);
}

#[test]
fn summaries_count_cluster_members_left_out_of_a_run() {
    let (_directory, store) = open();
    two_people(&store);
    regrouped(&store, &request(1..=5, RegroupPolicy::WhenDue));
    let first = cluster_of(&store, 1);
    add(&store, &[(6, 3.0)]);

    updated(&store, &request([1, 3, 4, 5, 6], RegroupPolicy::Never));
    assert_eq!(summary_of(&store, &first).1, 4);

    let regroup = regrouped(&store, &request([1, 3, 4, 5, 6], RegroupPolicy::Now));
    assert_eq!(regroup.faces, 5);
    assert_eq!(clusters(&store)[&first], [1, 2, 3, 6]);
    assert_eq!(summary_of(&store, &first).1, 4);
}

#[test]
fn a_regroup_that_does_not_know_the_backlog_keeps_the_known_state() {
    let (_directory, store) = open();
    two_people(&store);
    regrouped(&store, &request(1..=5, RegroupPolicy::WhenDue));
    let mut requested = request(1..=6, RegroupPolicy::Now);
    requested.caught_up = None;

    regrouped(&store, &requested);
    assert_eq!(
        meta(&store, "clustering.regrouped_caught_up").as_deref(),
        Some("1")
    );
    add(&store, &[(6, 3.0)]);
    let update = updated(&store, &request(1..=6, RegroupPolicy::WhenDue));
    assert_eq!(update.new_faces, 1);
}

fn name_cluster(store: &MlStore, person_id: &str, cluster_id: &str, faces: &[(i64, f64)]) {
    seed(store, faces);
    let assignments: Vec<(i64, &str)> = faces
        .iter()
        .map(|&(file_id, _)| (file_id, cluster_id))
        .collect();
    assign(store, &assignments);
    store
        .assign_cluster_to_person(person_id, cluster_id)
        .unwrap();
}

fn alice(store: &MlStore) {
    name_cluster(
        store,
        "alice",
        "alice-cluster",
        &[(1, 0.0), (2, 2.0), (3, 4.0), (4, 6.0)],
    );
}

#[test]
fn a_regrouped_group_that_matches_a_person_folds_into_their_cluster() {
    let (_directory, store) = open();
    alice(&store);
    seed(
        &store,
        &[(5, 1.0), (6, 3.0), (7, 5.0), (8, 90.0), (9, 92.0)],
    );

    let regroup = regrouped(&store, &request(1..=9, RegroupPolicy::WhenDue));

    assert_eq!((regroup.person_joins, regroup.person_join_faces), (1, 3));
    assert_eq!(clusters(&store)["alice-cluster"], [1, 2, 3, 4, 5, 6, 7]);
    assert_eq!(groups(&store), [vec![1, 2, 3, 4, 5, 6, 7], vec![8, 9]]);
    assert_eq!(summary_of(&store, "alice-cluster").1, 7);
}

#[test]
fn a_group_holding_a_face_rejected_for_the_person_stays_unnamed() {
    let (_directory, store) = open();
    alice(&store);
    seed(&store, &[(5, 1.0), (6, 3.0), (7, 5.0)]);
    let mut rejecting = request(1..=7, RegroupPolicy::WhenDue);
    rejecting
        .rejected_faces
        .insert("alice".to_owned(), vec!["6_0".to_owned()]);

    let regroup = regrouped(&store, &rejecting);

    assert_eq!(regroup.person_joins, 0);
    assert_eq!(groups(&store), [vec![1, 2, 3, 4], vec![5, 6, 7]]);
}

#[test]
fn a_new_face_that_matches_a_person_joins_their_cluster() {
    let (_directory, store) = open();
    alice(&store);
    seed(&store, &[(8, 90.0), (9, 92.0)]);
    regrouped(&store, &request(1..=9, RegroupPolicy::WhenDue));
    add(&store, &[(10, 3.0), (11, 91.0)]);

    let update = updated(&store, &request(1..=11, RegroupPolicy::Never));

    assert_eq!((update.person_joins, update.person_join_faces), (1, 1));
    assert_eq!(cluster_of(&store, 10), "alice-cluster");
    assert_eq!(groups(&store), [vec![1, 2, 3, 4, 10], vec![8, 9, 11]]);
    assert_eq!(summary_of(&store, "alice-cluster").1, 5);
}

#[test]
fn an_unnamed_cluster_that_grows_into_a_match_moves_whole_into_the_person() {
    let (_directory, store) = open();
    store.fill_cluster_centroid_index(false).unwrap();
    alice(&store);
    seed(&store, &[(8, 90.0), (9, 92.0)]);
    regrouped(&store, &request(1..=9, RegroupPolicy::WhenDue));
    add(&store, &[(5, 1.0), (6, 3.0)]);
    assign(&store, &[(5, "loose"), (6, "loose")]);
    store
        .cluster_summary_update(&HashMap::from([crate::ml_store::tests::centroid(
            "loose", 0,
        )]))
        .unwrap();
    add(&store, &[(7, 5.0)]);

    let update = updated(&store, &request(1..=9, RegroupPolicy::Never));

    assert_eq!((update.person_joins, update.person_join_faces), (1, 3));
    assert_eq!(groups(&store), [vec![1, 2, 3, 4, 5, 6, 7], vec![8, 9]]);
    assert!(!has_summary(&store, "loose"));
    assert_eq!(summary_of(&store, "alice-cluster").1, 7);
    assert!(!centroid_keys(&store).contains(&"loose".to_owned()));
    assert!(centroid_keys(&store).contains(&"alice-cluster".to_owned()));
}

fn centroid_keys(store: &MlStore) -> Vec<String> {
    let params = SearchParams {
        limit: Some(100),
        ..SearchParams::default()
    };
    let query = one_hot(Index::ClusterCentroid.dims(), 0);
    store
        .search(Index::ClusterCentroid, &query, &params)
        .unwrap()
        .into_iter()
        .map(|found| found.key)
        .collect()
}

#[test]
fn ungrouping_a_person_returns_their_own_faces_to_unnamed_clustering() {
    let (_directory, store) = open();
    alice(&store);
    name_cluster(&store, "alice", "shared", &[(5, 60.0), (6, 62.0)]);
    store.assign_cluster_to_person("bob", "shared").unwrap();
    seed(&store, &[(8, 90.0), (9, 92.0)]);
    regrouped(&store, &request(1..=9, RegroupPolicy::WhenDue));
    let epoch = store.current_cluster_mutation_epoch();

    store.ungroup_person("alice").unwrap();

    assert!(store.current_cluster_mutation_epoch() > epoch);
    assert!(!has_summary(&store, "alice-cluster"));
    assert!(
        store
            .db()
            .get_person_to_cluster_id_to_face_ids()
            .unwrap()
            .keys()
            .eq(["bob"])
    );
    assert_eq!(groups(&store), [vec![5, 6], vec![8, 9]]);

    let update = updated(&store, &request(1..=9, RegroupPolicy::Never));

    assert_eq!((update.new_faces, update.person_joins), (4, 0));
    assert_eq!(groups(&store), [vec![1, 2, 3, 4], vec![5, 6], vec![8, 9]]);
    assert_ne!(cluster_of(&store, 1), "alice-cluster");
}

#[test]
fn two_faces_of_one_photo_never_both_join_a_person_in_one_run() {
    let (_directory, store) = open();
    alice(&store);
    seed(&store, &[(5, 1.0), (6, 3.0), (7, 5.0)]);
    store
        .db()
        .bulk_insert_faces(&[FaceRow {
            face_id: "7_1".to_owned(),
            ..face(7, 2.0)
        }])
        .unwrap();

    let regroup = regrouped(&store, &request(1..=7, RegroupPolicy::WhenDue));

    assert_eq!(regroup.person_joins, 1);
    let alice_photos = &clusters(&store)["alice-cluster"];
    assert_eq!(alice_photos.iter().filter(|&&photo| photo == 7).count(), 1);
}

#[test]
fn a_cluster_with_a_rejected_face_left_out_of_the_run_stays_unnamed() {
    let (_directory, store) = open();
    alice(&store);
    seed(&store, &[(8, 90.0), (9, 92.0)]);
    regrouped(&store, &request(1..=9, RegroupPolicy::WhenDue));
    add(&store, &[(5, 1.0), (6, 3.0), (12, 2.0)]);
    assign(&store, &[(5, "loose"), (6, "loose"), (12, "loose")]);
    add(&store, &[(7, 5.0)]);
    let mut rejecting = request(1..=9, RegroupPolicy::Never);
    rejecting
        .rejected_faces
        .insert("alice".to_owned(), vec!["12_0".to_owned()]);

    let update = updated(&store, &rejecting);

    assert_eq!(update.person_joins, 0);
    assert_eq!(
        groups(&store),
        [vec![1, 2, 3, 4], vec![5, 6, 7, 12], vec![8, 9]]
    );
}

#[test]
fn a_cluster_named_for_two_people_takes_no_joins() {
    let (_directory, store) = open();
    alice(&store);
    store
        .assign_cluster_to_person("bob", "alice-cluster")
        .unwrap();
    seed(&store, &[(8, 90.0), (9, 92.0)]);
    regrouped(&store, &request(1..=9, RegroupPolicy::WhenDue));
    add(&store, &[(10, 3.0)]);

    let update = updated(&store, &request(1..=10, RegroupPolicy::Never));

    assert_eq!(update.person_joins, 0);
    assert_ne!(cluster_of(&store, 10), "alice-cluster");
}

#[test]
fn a_cluster_whose_members_outside_the_run_do_not_match_stays_unnamed() {
    let (_directory, store) = open();
    alice(&store);
    seed(&store, &[(8, 90.0), (9, 92.0)]);
    regrouped(&store, &request(1..=9, RegroupPolicy::WhenDue));
    add(&store, &[(5, 1.0), (12, 150.0), (13, 152.0), (14, 154.0)]);
    assign(
        &store,
        &[(5, "loose"), (12, "loose"), (13, "loose"), (14, "loose")],
    );
    add(&store, &[(7, 3.0)]);

    updated(&store, &request(1..=9, RegroupPolicy::Never));

    assert_eq!(cluster_of(&store, 12), "loose");
    assert_eq!(clusters(&store)["alice-cluster"], [1, 2, 3, 4]);
}

#[test]
fn the_closer_of_two_faces_of_one_photo_wins_the_join() {
    let (_directory, store) = open();
    alice(&store);
    seed(&store, &[(5, 28.0), (6, 30.0), (9, 32.0)]);
    store
        .db()
        .bulk_insert_faces(&[FaceRow {
            face_id: "9_1".to_owned(),
            ..face(9, 3.0)
        }])
        .unwrap();

    let regroup = regrouped(&store, &request(1..=9, RegroupPolicy::WhenDue));

    assert_eq!(regroup.person_joins, 1);
    assert_eq!(cluster_of_face(&store, "9_1"), "alice-cluster");
    assert_ne!(cluster_of_face(&store, "9_0"), "alice-cluster");
}
