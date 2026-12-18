use std::collections::{BTreeMap, HashMap, HashSet};
use std::mem;

use super::graph_face;
use crate::face_clustering::graph::{
    GraphFace, SuggestionCandidate, SuggestionTargets, rank_for_everyone, rank_for_person,
};
use crate::ml_db::{FaceForClustering, try_file_id_from_face_id};
use crate::ml_store::clustering::is_clusterable;
use crate::ml_store::{MlStore, Result};

#[derive(Clone, Debug, Default)]
pub struct GraphSuggestionRequest {
    pub person_id: Option<String>,
    pub rejected_faces: HashMap<String, Vec<String>>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct GraphSuggestion {
    pub person_id: String,
    pub cluster_id: String,
    pub margin: f64,
}

type Persons = BTreeMap<String, BTreeMap<String, Vec<String>>>;

impl MlStore {
    pub fn graph_suggestions(
        &self,
        request: &GraphSuggestionRequest,
    ) -> Result<Vec<GraphSuggestion>> {
        let persons: Persons = self
            .db
            .get_person_to_cluster_id_to_face_ids()?
            .into_iter()
            .map(|(person_id, clusters)| {
                let clusters = clusters
                    .into_iter()
                    .map(|(cluster_id, faces)| (cluster_id, faces.into_iter().collect()))
                    .collect();
                (person_id, clusters)
            })
            .collect();
        let person_ids: Vec<&String> = persons.keys().collect();
        let person_index: HashMap<&str, usize> = person_ids
            .iter()
            .enumerate()
            .map(|(index, person_id)| (person_id.as_str(), index))
            .collect();
        let asked = match &request.person_id {
            Some(person_id) => match person_index.get(person_id.as_str()) {
                Some(&person) => Some(person),
                None => return Ok(Vec::new()),
            },
            None => None,
        };
        let targets = self.suggestion_targets(&persons)?;
        let mut blocked: HashMap<String, HashSet<usize>> = HashMap::new();
        for (person_id, cluster_ids) in self.db.get_person_to_rejected_suggestions()? {
            let Some(&person) = person_index.get(person_id.as_str()) else {
                continue;
            };
            for cluster_id in cluster_ids {
                blocked.entry(cluster_id).or_default().insert(person);
            }
        }
        for (person_id, face_ids) in &request.rejected_faces {
            let Some(&person) = person_index.get(person_id.as_str()) else {
                continue;
            };
            let cluster_ids = self.db.get_face_ids_to_cluster_ids(face_ids)?;
            for cluster_id in cluster_ids.into_values().flatten() {
                blocked.entry(cluster_id).or_default().insert(person);
            }
        }
        let excluded = self
            .db
            .get_clusters_with_three_or_more_not_person_feedback()?;
        let mut cluster_ids = Vec::new();
        let mut suggestions = Vec::new();
        self.for_each_cluster(false, |cluster_id, faces| {
            if excluded.contains(&cluster_id) {
                return;
            }
            let blocked_for = blocked.remove(&cluster_id).unwrap_or_default();
            let graph_faces: Vec<GraphFace<'_>> = faces.iter().map(graph_face).collect();
            let candidate = SuggestionCandidate {
                faces: &graph_faces,
                blocked_for: &blocked_for,
            };
            let index = cluster_ids.len();
            let found = match asked {
                Some(person) => targets
                    .suggest_to(person, index, &candidate)
                    .into_iter()
                    .collect(),
                None => targets.suggest_to_anyone(index, &candidate),
            };
            if !found.is_empty() {
                suggestions.extend(found);
                cluster_ids.push(cluster_id);
            }
        })?;
        let photos = self.cluster_photos(&cluster_ids)?;
        suggestions.retain(|suggestion| {
            !targets.shares_too_many_photos(suggestion.person, &photos[suggestion.candidate])
        });
        let ranked = match asked {
            Some(_) => rank_for_person(suggestions),
            None => rank_for_everyone(suggestions),
        };
        Ok(ranked
            .into_iter()
            .map(|suggestion| GraphSuggestion {
                person_id: person_ids[suggestion.person].clone(),
                cluster_id: cluster_ids[suggestion.candidate].clone(),
                margin: suggestion.margin,
            })
            .collect())
    }

    fn suggestion_targets(&self, persons: &Persons) -> Result<SuggestionTargets> {
        let mut owners: HashMap<&str, Vec<usize>> = HashMap::new();
        let mut targets = SuggestionTargets::default();
        for (person, clusters) in persons.values().enumerate() {
            for (cluster_id, face_ids) in clusters {
                owners.entry(cluster_id).or_default().push(person);
                for file_id in face_ids
                    .iter()
                    .filter_map(|id| try_file_id_from_face_id(id))
                {
                    targets.add_photo(person, file_id);
                }
            }
        }
        self.for_each_cluster(true, |cluster_id, faces| {
            if let Some(&[person]) = owners.get(cluster_id.as_str()).map(Vec::as_slice) {
                let faces: Vec<GraphFace<'_>> = faces.iter().map(graph_face).collect();
                targets.add_cluster(person, &faces);
            }
        })?;
        Ok(targets)
    }

    fn cluster_photos(&self, cluster_ids: &[String]) -> Result<Vec<Vec<i64>>> {
        let mut face_ids = self
            .db
            .get_cluster_to_face_ids(&cluster_ids.iter().cloned().collect())?;
        Ok(cluster_ids
            .iter()
            .map(|cluster_id| {
                face_ids
                    .remove(cluster_id)
                    .unwrap_or_default()
                    .iter()
                    .filter_map(|face_id| try_file_id_from_face_id(face_id))
                    .collect()
            })
            .collect())
    }

    fn for_each_cluster(
        &self,
        named: bool,
        mut visit: impl FnMut(String, Vec<FaceForClustering>),
    ) -> Result<()> {
        let mut current: Option<String> = None;
        let mut faces = Vec::new();
        self.db
            .for_each_face_for_clustering_by_cluster(named, |face| {
                if face.cluster_id != current {
                    if let Some(cluster_id) = current.take() {
                        visit(cluster_id, mem::take(&mut faces));
                    }
                    current.clone_from(&face.cluster_id);
                }
                if face.embedding.as_deref().is_some_and(is_clusterable) {
                    faces.push(face);
                }
            })?;
        if let Some(cluster_id) = current {
            visit(cluster_id, faces);
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use std::collections::HashMap;

    use super::GraphSuggestionRequest;
    use crate::ml_db::FaceRow;
    use crate::ml_store::MlStore;
    use crate::ml_store::tests::{assign, face, open, seed};

    fn cluster(store: &MlStore, cluster_id: &str, faces: &[(i64, f64)]) {
        seed(store, faces);
        let assignments: Vec<(i64, &str)> = faces
            .iter()
            .map(|&(file_id, _)| (file_id, cluster_id))
            .collect();
        assign(store, &assignments);
    }

    fn alice_and_two_unnamed_clusters(store: &MlStore) {
        cluster(store, "alice", &[(1, 0.0), (2, 2.0), (3, 4.0), (4, 6.0)]);
        store.assign_cluster_to_person("alice", "alice").unwrap();
        cluster(store, "close", &[(5, 50.0), (6, 52.0), (7, 54.0)]);
        cluster(store, "far", &[(8, 150.0), (9, 152.0)]);
    }

    fn suggested(
        store: &MlStore,
        person_id: Option<&str>,
        rejected: &[(&str, &str)],
    ) -> Vec<(String, String)> {
        let mut rejected_faces: HashMap<String, Vec<String>> = HashMap::new();
        for &(person_id, face_id) in rejected {
            rejected_faces
                .entry(person_id.to_owned())
                .or_default()
                .push(face_id.to_owned());
        }
        store
            .graph_suggestions(&GraphSuggestionRequest {
                person_id: person_id.map(str::to_owned),
                rejected_faces,
            })
            .unwrap()
            .into_iter()
            .map(|suggestion| (suggestion.person_id, suggestion.cluster_id))
            .collect()
    }

    #[test]
    fn unnamed_clusters_close_to_a_person_are_suggested_to_them() {
        let (_directory, store) = open();
        alice_and_two_unnamed_clusters(&store);
        let close = [("alice".to_owned(), "close".to_owned())];

        assert_eq!(suggested(&store, Some("alice"), &[]), close);
        assert_eq!(suggested(&store, None, &[]), close);
        assert!(suggested(&store, Some("bob"), &[]).is_empty());
    }

    #[test]
    fn rejected_faces_keep_a_cluster_out_after_its_id_changes() {
        let (_directory, store) = open();
        alice_and_two_unnamed_clusters(&store);
        store.capture_not_person_feedback("alice", "close").unwrap();
        let rejected = [("alice", "6_0")];

        assert!(suggested(&store, Some("alice"), &[]).is_empty());
        assert!(suggested(&store, None, &[]).is_empty());

        assign(
            &store,
            &[(5, "regrouped"), (6, "regrouped"), (7, "regrouped")],
        );

        assert!(suggested(&store, Some("alice"), &rejected).is_empty());
        assert!(suggested(&store, None, &rejected).is_empty());
        assert_eq!(
            suggested(&store, Some("alice"), &[]),
            [("alice".to_owned(), "regrouped".to_owned())]
        );
    }

    #[test]
    fn a_rejected_face_too_weak_to_cluster_still_keeps_its_cluster_out() {
        let (_directory, store) = open();
        alice_and_two_unnamed_clusters(&store);
        let weak = FaceRow {
            score: 0.1,
            ..face(10, 52.0)
        };
        store.db().bulk_insert_faces(&[weak]).unwrap();
        assign(&store, &[(10, "close")]);
        let rejected = [("alice", "10_0")];

        assert!(suggested(&store, Some("alice"), &rejected).is_empty());
        assert!(suggested(&store, None, &rejected).is_empty());
    }

    #[test]
    fn a_blurry_face_on_a_photo_of_the_person_still_counts_as_shared() {
        let (_directory, store) = open();
        alice_and_two_unnamed_clusters(&store);
        let blurry = FaceRow {
            face_id: "1_1".to_owned(),
            blur: 1.0,
            ..face(1, 52.0)
        };
        store.db().bulk_insert_faces(&[blurry]).unwrap();
        store
            .db()
            .update_face_id_to_cluster_id(&HashMap::from([("1_1".to_owned(), "close".to_owned())]))
            .unwrap();

        assert!(suggested(&store, Some("alice"), &[]).is_empty());
        assert!(suggested(&store, None, &[]).is_empty());
    }
}
