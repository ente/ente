use std::collections::{BTreeMap, HashMap, HashSet};

use super::{ClusterSum, GraphClusteringRequest, graph_face, means};
use crate::face_clustering::graph::{
    GraphFace, Join, JoinCandidate, JoinProposal, JoinTargets, KnownFace,
};
use crate::ml_db::{ClusteringWrite, FaceForClustering, try_file_id_from_face_id};
use crate::ml_store::clustering::{is_clusterable, summaries};
use crate::ml_store::face_graph::FACE_GRAPH_WIDTH;
use crate::ml_store::{MlStore, Result};

pub(super) struct JoinGroup<'a> {
    pub(super) faces: &'a [usize],
    pub(super) moves_cluster: Option<&'a str>,
}

struct Candidate<'a> {
    faces: Vec<&'a FaceForClustering>,
    rejected_for: HashSet<usize>,
    photos: Vec<i64>,
}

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
        let mut owners: HashMap<&str, usize> = HashMap::new();
        for cluster_id in persons.values().flat_map(BTreeMap::keys) {
            *owners.entry(cluster_id).or_default() += 1;
        }
        let mut person_index: HashMap<&str, usize> = HashMap::new();
        let mut cluster_ids = Vec::new();
        let mut member_of: HashMap<&str, Join> = HashMap::new();
        for (person, (person_id, clusters)) in persons.iter().enumerate() {
            person_index.insert(person_id, person);
            for (cluster_id, faces) in clusters {
                if owners[cluster_id.as_str()] > 1 {
                    continue;
                }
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
        for (person, clusters) in persons.values().enumerate() {
            for face_id in clusters.values().flatten() {
                if let Some(file_id) = try_file_id_from_face_id(face_id) {
                    targets.add_photo(person, file_id);
                }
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
        groups: &[JoinGroup<'_>],
    ) -> Result<Vec<Option<String>>> {
        let Some(mut joins) = self.person_joins(&request.rejected_faces)? else {
            return Ok(vec![None; groups.len()]);
        };
        let mut moving_ids = Vec::with_capacity(groups.len());
        let mut outside_run = Vec::with_capacity(groups.len());
        for group in groups {
            let mut moving: Vec<String> = group
                .faces
                .iter()
                .map(|&face| faces[face].face_id.clone())
                .collect();
            let mut outside = Vec::new();
            if let Some(cluster_id) = group.moves_cluster {
                let in_run: HashSet<&str> = moving.iter().map(String::as_str).collect();
                let stored = self.db.get_face_ids_for_cluster(cluster_id)?;
                let outside_ids: Vec<String> = stored
                    .iter()
                    .filter(|face_id| !in_run.contains(face_id.as_str()))
                    .cloned()
                    .collect();
                outside = self
                    .db
                    .get_faces_for_clustering_by_ids(&outside_ids)?
                    .into_iter()
                    .filter(|face| face.embedding.as_deref().is_some_and(is_clusterable))
                    .collect();
                moving.extend(stored);
            }
            moving.sort();
            moving.dedup();
            moving_ids.push(moving);
            outside_run.push(outside);
        }
        let candidates: Vec<Candidate<'_>> = groups
            .iter()
            .zip(&moving_ids)
            .zip(&outside_run)
            .map(|((group, moving), outside)| {
                let group_faces = group
                    .faces
                    .iter()
                    .map(|&face| &faces[face])
                    .chain(outside)
                    .collect();
                joins.candidate(group_faces, moving)
            })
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
    fn candidate<'a>(&self, faces: Vec<&'a FaceForClustering>, moving: &[String]) -> Candidate<'a> {
        Candidate {
            faces,
            rejected_for: moving
                .iter()
                .filter_map(|face_id| self.rejected_for.get(face_id))
                .flatten()
                .copied()
                .collect(),
            photos: moving
                .iter()
                .filter_map(|face_id| try_file_id_from_face_id(face_id))
                .collect(),
        }
    }

    fn decide(
        &mut self,
        store: &MlStore,
        candidates: &[Candidate<'_>],
    ) -> Result<Vec<Option<String>>> {
        let proposals: Vec<Option<JoinProposal>> = candidates
            .iter()
            .map(|candidate| self.propose(candidate))
            .collect();
        let queries: Vec<String> = proposals
            .iter()
            .zip(candidates)
            .filter_map(|(proposal, candidate)| Some((proposal.as_ref()?, candidate)))
            .flat_map(|(proposal, candidate)| {
                proposal
                    .good_faces
                    .iter()
                    .map(|&face| candidate.faces[face].face_id.clone())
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
        let mut ranked: Vec<(&JoinProposal, usize)> = proposals
            .iter()
            .enumerate()
            .filter_map(|(index, proposal)| Some((proposal.as_ref()?, index)))
            .collect();
        ranked.sort_by(|(a, _), (b, _)| b.margin.total_cmp(&a.margin));
        let mut targets = vec![None; candidates.len()];
        for (proposal, index) in ranked {
            let candidate = &candidates[index];
            let links = proposal
                .good_faces
                .iter()
                .filter_map(|&face| found.get(&candidate.faces[face].face_id))
                .flatten()
                .filter_map(|(face_id, similarity)| {
                    Some((*self.known_positions.get(face_id)?, *similarity))
                });
            if !self
                .targets
                .photos_allow(proposal.join.person, &candidate.photos)
                || !self.targets.confirm(proposal.join, links)
            {
                continue;
            }
            for &photo in &candidate.photos {
                self.targets.add_photo(proposal.join.person, photo);
            }
            targets[index] = Some(self.cluster_ids[proposal.join.cluster].clone());
        }
        Ok(targets)
    }

    fn propose(&self, candidate: &Candidate<'_>) -> Option<JoinProposal> {
        let graph_faces: Vec<GraphFace<'_>> = candidate
            .faces
            .iter()
            .map(|face| graph_face(face))
            .collect();
        self.targets.propose(&JoinCandidate {
            faces: &graph_faces,
            rejected_for: &candidate.rejected_for,
            photos: &candidate.photos,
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
