use std::cmp::Reverse;
use std::collections::{HashMap, HashSet};
use std::time::{Duration, Instant};

use super::clustering::{check_distance_threshold, cluster_in_memory, is_clusterable};
use super::face_graph::FACE_GRAPH_WIDTH;
use super::{FaceGraph, Index, MlStore, Result};
use crate::face_clustering::graph::{GraphFace, Quality, regroup};
use crate::face_clustering::{Face, IncrementalFace};
use crate::ml_db::FaceForClustering;

pub struct ClusteringPreviewRequest {
    pub file_creation_times: HashMap<i64, i64>,
    pub keep_persons: bool,
    pub distance_threshold: f64,
}

pub struct ClusteringPreview {
    pub faces: usize,
    pub person_of_face: HashMap<String, String>,
    pub graph_build: Duration,
    pub linear: PreviewClusters,
    pub graph: PreviewClusters,
}

pub struct PreviewClusters {
    pub clusters: Vec<Vec<String>>,
    pub elapsed: Duration,
}

impl MlStore {
    pub fn preview_face_clustering(
        &self,
        request: &ClusteringPreviewRequest,
    ) -> Result<ClusteringPreview> {
        check_distance_threshold(request.distance_threshold)?;
        let preview = self
            .fill_face_index(false)
            .and_then(|_| self.build_clustering_preview(request));
        let released = self.release_index(Index::Face);
        let preview = preview?;
        released?;
        Ok(preview)
    }

    fn build_clustering_preview(
        &self,
        request: &ClusteringPreviewRequest,
    ) -> Result<ClusteringPreview> {
        let mut person_of_face = HashMap::new();
        self.db.for_each_person_face_id(|person_id, face_id| {
            person_of_face.insert(face_id, person_id);
        })?;
        let faces: Vec<FaceForClustering> = self
            .db
            .get_faces_for_clustering()?
            .into_iter()
            .filter(|face| {
                request.file_creation_times.contains_key(&face.file_id)
                    && face.embedding.as_deref().is_some_and(is_clusterable)
                    && !(request.keep_persons && person_of_face.contains_key(&face.face_id))
            })
            .collect();
        let mut graph_order: Vec<&FaceForClustering> = faces.iter().collect();
        graph_order.sort_by(|a, b| a.face_id.cmp(&b.face_id));
        let face_ids = graph_order
            .iter()
            .map(|face| face.face_id.clone())
            .collect();
        let started = Instant::now();
        let graph = self.face_graph(face_ids, FACE_GRAPH_WIDTH)?;
        let graph_build = started.elapsed();
        let started = Instant::now();
        let graph_clusters = PreviewClusters {
            clusters: regrouped(&graph, &graph_order),
            elapsed: started.elapsed(),
        };
        drop(graph);
        let face_count = faces.len();
        let started = Instant::now();
        let linear = PreviewClusters {
            clusters: linear_clusters(faces, request),
            elapsed: started.elapsed(),
        };
        Ok(ClusteringPreview {
            faces: face_count,
            person_of_face,
            graph_build,
            linear,
            graph: graph_clusters,
        })
    }
}

fn regrouped(graph: &FaceGraph, faces: &[&FaceForClustering]) -> Vec<Vec<String>> {
    let graph_faces: Vec<GraphFace<'_>> = faces
        .iter()
        .map(|face| GraphFace {
            file_id: face.file_id,
            embedding: face.embedding.as_deref().unwrap_or_default(),
            quality: if face.bad {
                Quality::Weak
            } else {
                Quality::Good
            },
            ml_version: face.ml_version,
        })
        .collect();
    let mut clusters: Vec<Vec<String>> = Vec::new();
    for (face, group) in faces.iter().zip(regroup(&graph_faces, graph)) {
        let Some(group) = group else {
            continue;
        };
        if group == clusters.len() {
            clusters.push(Vec::new());
        }
        clusters[group].push(face.face_id.clone());
    }
    clusters
}

fn linear_clusters(
    faces: Vec<FaceForClustering>,
    request: &ClusteringPreviewRequest,
) -> Vec<Vec<String>> {
    let mut faces: Vec<IncrementalFace> = faces
        .into_iter()
        .map(|face| IncrementalFace {
            face: Face {
                creation_time: request.file_creation_times.get(&face.file_id).copied(),
                face_id: face.face_id,
                embedding: face.embedding.unwrap_or_default(),
            },
            cluster_id: None,
            bad: face.bad,
            rejected_cluster_ids: HashSet::new(),
        })
        .collect();
    faces.sort_by_key(|face| Reverse(face.face.creation_time));
    let mut clusters: HashMap<String, Vec<String>> = HashMap::new();
    for (face_id, cluster_id) in cluster_in_memory(faces, request.distance_threshold) {
        clusters.entry(cluster_id).or_default().push(face_id);
    }
    clusters
        .into_values()
        .map(|mut members| {
            members.sort();
            members
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use std::collections::HashMap;

    use super::{ClusteringPreviewRequest, FACE_GRAPH_WIDTH};
    use crate::ml_store::FaceClusteringRequest;
    use crate::ml_store::tests::{assign, open, seed};

    fn sorted(clusters: Vec<Vec<String>>) -> Vec<Vec<String>> {
        let mut clusters: Vec<Vec<String>> = clusters
            .into_iter()
            .map(|mut cluster| {
                cluster.sort();
                cluster
            })
            .collect();
        clusters.sort();
        clusters
    }

    fn request(keep_persons: bool) -> ClusteringPreviewRequest {
        ClusteringPreviewRequest {
            file_creation_times: (1..=5).map(|file_id| (file_id, file_id)).collect(),
            keep_persons,
            distance_threshold: 0.24,
        }
    }

    #[test]
    fn previews_both_clusterings_without_writing_clusters() {
        let (_directory, store) = open();
        seed(
            &store,
            &[(1, 0.0), (2, 5.0), (3, 10.0), (4, 90.0), (5, 95.0)],
        );
        assign(&store, &[(1, "named")]);
        store.assign_cluster_to_person("person", "named").unwrap();
        let epoch = store.current_cluster_mutation_epoch();

        let preview = store.preview_face_clustering(&request(false)).unwrap();

        assert_eq!(preview.faces, 5);
        let expected = [vec!["1_0", "2_0", "3_0"], vec!["4_0", "5_0"]];
        assert_eq!(sorted(preview.graph.clusters), expected);
        assert_eq!(sorted(preview.linear.clusters), expected);
        assert_eq!(
            preview.person_of_face,
            HashMap::from([("1_0".to_string(), "person".to_string())])
        );
        assert_eq!(store.current_cluster_mutation_epoch(), epoch);
        let face_ids: Vec<String> = (1..=5).map(|file_id| format!("{file_id}_0")).collect();
        let clustered: HashMap<String, Option<String>> = store
            .db()
            .get_face_ids_to_cluster_ids(&face_ids)
            .unwrap()
            .into_iter()
            .filter(|(_, cluster_id)| cluster_id.is_some())
            .collect();
        assert_eq!(
            clustered,
            HashMap::from([("1_0".to_string(), Some("named".to_string()))])
        );
    }

    #[test]
    fn keeping_persons_leaves_their_faces_out_of_both_clusterings() {
        let (_directory, store) = open();
        seed(
            &store,
            &[(1, 0.0), (2, 5.0), (3, 10.0), (4, 90.0), (5, 95.0)],
        );
        assign(&store, &[(1, "named")]);
        store.assign_cluster_to_person("person", "named").unwrap();

        let preview = store.preview_face_clustering(&request(true)).unwrap();

        assert_eq!(preview.faces, 4);
        let expected = [vec!["2_0", "3_0"], vec!["4_0", "5_0"]];
        assert_eq!(sorted(preview.graph.clusters), expected);
        assert_eq!(sorted(preview.linear.clusters), expected);
    }

    #[test]
    fn faces_of_files_it_does_not_know_take_no_neighbour_slots() {
        let (_directory, store) = open();
        let unknown_files = (6..6 + FACE_GRAPH_WIDTH as i64).map(|file_id| (file_id, 0.0));
        let faces: Vec<(i64, f64)> = [(1, -8.0), (2, 8.0)]
            .into_iter()
            .chain(unknown_files)
            .collect();
        seed(&store, &faces);

        let preview = store.preview_face_clustering(&request(false)).unwrap();

        assert_eq!(preview.faces, 2);
        assert_eq!(sorted(preview.graph.clusters), [vec!["1_0", "2_0"]]);
        assert_eq!(sorted(preview.linear.clusters), [vec!["1_0", "2_0"]]);
    }

    #[test]
    fn today_clusters_faces_sharing_a_time_in_production_order() {
        let (_directory, store) = open();
        seed(&store, &[(1, 30.0), (2, 0.0), (3, 65.0)]);
        let file_creation_times: HashMap<i64, i64> = (1..=3).map(|file_id| (file_id, 7)).collect();

        let preview = store
            .preview_face_clustering(&ClusteringPreviewRequest {
                file_creation_times: file_creation_times.clone(),
                keep_persons: false,
                distance_threshold: 0.24,
            })
            .unwrap();

        let mut run = store
            .start_face_clustering(FaceClusteringRequest {
                file_creation_times,
                rejected_cluster_ids: HashMap::new(),
                distance_threshold: 0.24,
                expected_epoch: None,
            })
            .unwrap();
        while store.cluster_next_bucket(&mut run).unwrap().is_some() {}
        let face_ids: Vec<String> = (1..=3).map(|file_id| format!("{file_id}_0")).collect();
        let mut production: HashMap<String, Vec<String>> = HashMap::new();
        for (face_id, cluster_id) in store.db().get_face_ids_to_cluster_ids(&face_ids).unwrap() {
            production
                .entry(cluster_id.unwrap())
                .or_default()
                .push(face_id);
        }
        let today = sorted(preview.linear.clusters);
        assert_eq!(today, sorted(production.into_values().collect()));
        assert_eq!(today, [vec!["1_0", "2_0"], vec!["3_0"]]);
    }
}
