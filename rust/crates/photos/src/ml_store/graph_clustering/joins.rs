use std::collections::{BTreeMap, HashMap, HashSet};

use super::{ClusterSum, GraphClusteringRequest, graph_face, means};
use crate::face_clustering::graph::{
    GraphFace, Join, JoinCandidate, JoinProposal, JoinTargets, KnownFace,
};
use crate::ml_db::{ClusteringWrite, FaceForClustering, try_file_id_from_face_id};
use crate::ml_store::clustering::{is_clusterable, summaries};
use crate::ml_store::face_graph::FACE_GRAPH_WIDTH;
use crate::ml_store::{MlStore, Result};

pub(super) struct PersonJoins {
    targets: JoinTargets,
    cluster_ids: Vec<String>,
    known_ids: Vec<String>,
    known_positions: HashMap<String, usize>,
    rejected_for: HashMap<String, Vec<usize>>,
}

impl MlStore {
    pub(super) fn person_joins(
        &self,
        rejected_faces: &HashMap<String, Vec<String>>,
    ) -> Result<Option<PersonJoins>> {
        let persons: BTreeMap<String, BTreeMap<String, Vec<String>>> = self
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
        if persons.is_empty() {
            return Ok(None);
        }
        let mut person_index: HashMap<&str, usize> = HashMap::new();
        let mut cluster_ids = Vec::new();
        let mut member_of: HashMap<&str, Join> = HashMap::new();
        for (person, (person_id, clusters)) in persons.iter().enumerate() {
            person_index.insert(person_id, person);
            for (cluster_id, faces) in clusters {
                let join = Join {
                    person,
                    cluster: cluster_ids.len(),
                };
                cluster_ids.push(cluster_id.clone());
                for face_id in faces {
                    member_of.insert(face_id, join);
                }
            }
        }
        let mut rejected_for: HashMap<String, Vec<usize>> = HashMap::new();
        for (person_id, face_ids) in rejected_faces {
            let Some(&person) = person_index.get(person_id.as_str()) else {
                continue;
            };
            for face_id in face_ids {
                rejected_for
                    .entry(face_id.clone())
                    .or_default()
                    .push(person);
            }
        }
        let mut face_ids: Vec<String> = member_of
            .keys()
            .map(|face_id| (*face_id).to_owned())
            .chain(rejected_for.keys().cloned())
            .collect();
        face_ids.sort();
        face_ids.dedup();
        let faces: Vec<FaceForClustering> = self
            .db
            .get_faces_for_clustering_by_ids(&face_ids)?
            .into_iter()
            .filter(|face| face.embedding.as_deref().is_some_and(is_clusterable))
            .collect();
        let known: Vec<KnownFace<'_>> = faces
            .iter()
            .map(|face| KnownFace {
                face: graph_face(face),
                member_of: member_of.get(face.face_id.as_str()).copied(),
                rejected_for: rejected_for.get(&face.face_id).cloned().unwrap_or_default(),
            })
            .collect();
        let mut targets = JoinTargets::new(&known);
        if !targets.has_targets() {
            return Ok(None);
        }
        for (face_id, join) in &member_of {
            if let Some(file_id) = try_file_id_from_face_id(face_id) {
                targets.add_photo(join.person, file_id);
            }
        }
        let known_ids: Vec<String> = faces.into_iter().map(|face| face.face_id).collect();
        let known_positions = known_ids
            .iter()
            .enumerate()
            .map(|(position, face_id)| (face_id.clone(), position))
            .collect();
        Ok(Some(PersonJoins {
            targets,
            cluster_ids,
            known_ids,
            known_positions,
            rejected_for,
        }))
    }

    pub(super) fn person_targets(
        &self,
        request: &GraphClusteringRequest,
        faces: &[FaceForClustering],
        groups: &[Vec<usize>],
    ) -> Result<Vec<Option<String>>> {
        let Some(joins) = self.person_joins(&request.rejected_faces)? else {
            return Ok(vec![None; groups.len()]);
        };
        let candidates: Vec<Vec<&FaceForClustering>> = groups
            .iter()
            .map(|group| group.iter().map(|&face| &faces[face]).collect())
            .collect();
        joins.decide(self, &candidates)
    }

    pub(super) fn fold_into_persons(
        &self,
        write: &mut ClusteringWrite,
        faces: &[FaceForClustering],
        joined: &[(Vec<usize>, String)],
    ) -> Result<()> {
        if joined.is_empty() {
            return Ok(());
        }
        let targets: Vec<String> = joined
            .iter()
            .map(|(_, cluster_id)| cluster_id.clone())
            .collect();
        let mut sums = self.stored_members(&targets, &HashSet::new())?;
        for (group, cluster_id) in joined {
            let sum = sums.entry(cluster_id.clone()).or_default();
            for &face in group {
                sum.add(faces[face].embedding.as_deref().unwrap_or_default());
                write
                    .assignments
                    .insert(faces[face].face_id.clone(), cluster_id.clone());
            }
        }
        write.summaries.extend(summaries(&means(sums)));
        Ok(())
    }
}

impl PersonJoins {
    pub(super) fn decide(
        &self,
        store: &MlStore,
        candidates: &[Vec<&FaceForClustering>],
    ) -> Result<Vec<Option<String>>> {
        let proposals: Vec<Option<JoinProposal>> =
            candidates.iter().map(|faces| self.propose(faces)).collect();
        let queries: Vec<String> = proposals
            .iter()
            .zip(candidates)
            .filter_map(|(proposal, faces)| Some((proposal.as_ref()?, faces)))
            .flat_map(|(proposal, faces)| {
                proposal
                    .good_faces
                    .iter()
                    .map(|&face| faces[face].face_id.clone())
            })
            .collect();
        if queries.is_empty() {
            return Ok(vec![None; candidates.len()]);
        }
        let anchors: Vec<String> = self
            .targets
            .anchors()
            .iter()
            .map(|&anchor| self.known_ids[anchor].clone())
            .collect();
        let found = store.face_neighbours_among(&queries, &anchors, FACE_GRAPH_WIDTH)?;
        Ok(proposals
            .into_iter()
            .zip(candidates)
            .map(|(proposal, faces)| {
                let proposal = proposal?;
                let links = proposal
                    .good_faces
                    .iter()
                    .filter_map(|&face| found.get(&faces[face].face_id))
                    .flatten()
                    .filter_map(|(face_id, similarity)| {
                        Some((*self.known_positions.get(face_id)?, *similarity))
                    });
                self.targets
                    .confirm(proposal.join, links)
                    .then(|| self.cluster_ids[proposal.join.cluster].clone())
            })
            .collect())
    }

    fn propose(&self, faces: &[&FaceForClustering]) -> Option<JoinProposal> {
        let graph_faces: Vec<GraphFace<'_>> = faces.iter().map(|face| graph_face(face)).collect();
        let rejected_for: HashSet<usize> = faces
            .iter()
            .filter_map(|face| self.rejected_for.get(&face.face_id))
            .flatten()
            .copied()
            .collect();
        self.targets.propose(&JoinCandidate {
            faces: &graph_faces,
            rejected_for: &rejected_for,
        })
    }
}

impl ClusterSum {
    pub(super) fn absorb(&mut self, other: Self) {
        if self.embeddings == 0 {
            self.sum = other.sum;
        } else {
            for (total, value) in self.sum.iter_mut().zip(&other.sum) {
                *total += value;
            }
        }
        self.embeddings += other.embeddings;
        self.faces += other.faces;
    }
}
