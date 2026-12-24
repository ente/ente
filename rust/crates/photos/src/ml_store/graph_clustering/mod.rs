mod cluster_ids;
mod joins;
mod schedule;
mod suggestions;
#[cfg(test)]
mod tests;

use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use joins::JoinGroup;
pub use schedule::RegroupReason;
pub use suggestions::{GraphSuggestion, GraphSuggestionRequest};

use super::clustering::{clusterable_embedding, is_clusterable, summaries};
use super::face_graph::FACE_GRAPH_WIDTH;
use super::{Error, FillState, Index, MlStore, Result};
use crate::face_clustering::graph::{
    GraphFace, Membership, Neighbours, Placement, Quality, UpdateFace, regroup, update,
};
use crate::face_clustering::{ClusterMean, new_cluster_id, normalized_mean_from_sum};
use crate::ml_db::{ClusteringWrite, FaceForClustering, try_file_id_from_face_id};
use cluster_ids::{Carryover, GroupId, group_ids};
use schedule::{Schedule, after_regroup};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum RegroupPolicy {
    Never,
    WhenDue,
    Now,
}

#[derive(Clone, Debug)]
pub struct GraphClusteringRequest {
    pub file_ids: HashSet<i64>,
    pub regroup: RegroupPolicy,
    pub caught_up: Option<bool>,
    pub expected_epoch: Option<u64>,
    pub rejected_faces: HashMap<String, Vec<String>>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum GraphClustering {
    Deferred,
    UpToDate,
    Updated(GraphUpdate),
    Regrouped(GraphRegroup),
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct GraphUpdate {
    pub new_faces: usize,
    pub joined_existing: usize,
    pub new_groups: usize,
    pub lone_faces: usize,
    pub person_joins: usize,
    pub person_join_faces: usize,
    pub elapsed: Duration,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct GraphRegroup {
    pub reason: RegroupReason,
    pub faces: usize,
    pub groups: usize,
    pub lone_faces: usize,
    pub kept_ids: usize,
    pub moved_faces: usize,
    pub person_joins: usize,
    pub person_join_faces: usize,
    pub graph_build: Duration,
    pub elapsed: Duration,
}

impl MlStore {
    pub fn cluster_faces_by_graph(
        &self,
        request: &GraphClusteringRequest,
    ) -> Result<GraphClustering> {
        self.cluster_faces_by_graph_at(request, SystemTime::now())
    }

    pub(super) fn forget_graph_clustering(&self) -> Result<()> {
        schedule::forget(&self.db)
    }

    fn cluster_faces_by_graph_at(
        &self,
        request: &GraphClusteringRequest,
        now: SystemTime,
    ) -> Result<GraphClustering> {
        let now_ms = now.duration_since(UNIX_EPOCH).map_or(0, |elapsed| {
            i64::try_from(elapsed.as_millis()).unwrap_or(i64::MAX)
        });
        let outcome = self.cluster_by_graph(request, now_ms);
        let released = self.release_index(Index::Face);
        let outcome = outcome?;
        released?;
        Ok(outcome)
    }

    fn cluster_by_graph(
        &self,
        request: &GraphClusteringRequest,
        now_ms: i64,
    ) -> Result<GraphClustering> {
        let epoch = self.current_cluster_mutation_epoch();
        if request
            .expected_epoch
            .is_some_and(|expected| expected != epoch)
        {
            return Err(Error::StaleClusteringRun);
        }
        let Some(schedule) = Schedule::load(&self.db)? else {
            return match request.regroup {
                RegroupPolicy::Never => Ok(GraphClustering::Deferred),
                RegroupPolicy::WhenDue | RegroupPolicy::Now => {
                    let caught_up = request.caught_up.unwrap_or(false);
                    self.regroup_faces(request, RegroupReason::FirstRun, caught_up, now_ms, epoch)
                        .map(GraphClustering::Regrouped)
                }
            };
        };
        let caught_up = request
            .caught_up
            .unwrap_or_else(|| schedule.regrouped_caught_up());
        if request.regroup == RegroupPolicy::Now {
            return self
                .regroup_faces(request, RegroupReason::Requested, caught_up, now_ms, epoch)
                .map(GraphClustering::Regrouped);
        }
        let unclustered = self.db.get_unclustered_faces_for_clustering()?;
        let new_faces = self.known_faces(unclustered, &request.file_ids, epoch)?;
        let due = match request.regroup {
            RegroupPolicy::WhenDue => {
                schedule.due(new_faces.len(), request.caught_up == Some(true), now_ms)
            }
            RegroupPolicy::Never | RegroupPolicy::Now => None,
        };
        match due {
            Some(reason) => self
                .regroup_faces(request, reason, caught_up, now_ms, epoch)
                .map(GraphClustering::Regrouped),
            None => self.update_faces(request, schedule, new_faces, epoch),
        }
    }

    fn regroup_faces(
        &self,
        request: &GraphClusteringRequest,
        reason: RegroupReason,
        caught_up: bool,
        now_ms: i64,
        epoch: u64,
    ) -> Result<GraphRegroup> {
        let started = Instant::now();
        self.fill_face_index(false)?;
        let mut person_faces = HashSet::new();
        self.db.for_each_person_face_id(|_, face_id| {
            person_faces.insert(face_id);
        })?;
        let unnamed = self
            .db
            .get_faces_for_clustering()?
            .into_iter()
            .filter(|face| !person_faces.contains(&face.face_id));
        let mut faces = self.known_faces(unnamed, &request.file_ids, epoch)?;
        faces.sort_by(|a, b| a.face_id.cmp(&b.face_id));
        let stored_sizes: HashMap<String, usize> = self
            .db
            .cluster_id_to_face_count()?
            .into_iter()
            .filter_map(|(cluster_id, faces)| Some((cluster_id, usize::try_from(faces).ok()?)))
            .collect();

        let graph_started = Instant::now();
        let face_ids = faces.iter().map(|face| face.face_id.clone()).collect();
        let graph = self.face_graph(face_ids, FACE_GRAPH_WIDTH)?;
        let graph_build = graph_started.elapsed();
        if graph.epoch != epoch {
            return Err(Error::StaleClusteringRun);
        }
        let labels = regroup(&graph_faces(&faces), &graph);
        drop(graph);

        let mut groups = Vec::new();
        let mut joined = Vec::new();
        let candidates: Vec<Vec<usize>> = groups_of(&labels);
        let join_groups: Vec<JoinGroup<'_>> = candidates
            .iter()
            .map(|faces| JoinGroup {
                faces,
                moves_cluster: None,
            })
            .collect();
        let targets = self.person_targets(request, &faces, &join_groups)?;
        for (group, target) in candidates.into_iter().zip(targets) {
            match target {
                Some(cluster_id) => joined.push((group, cluster_id)),
                None => groups.push(group),
            }
        }
        let old_ids: Vec<Option<&str>> = faces
            .iter()
            .map(|face| face.cluster_id.as_deref())
            .collect();
        let carryover = if reason == RegroupReason::FirstRun {
            Carryover::SameFacesOnly
        } else {
            Carryover::MostFaces
        };
        let ids = group_ids(&groups, &old_ids, &stored_sizes, carryover);
        let residuals = self.residual_members(&faces, &stored_sizes)?;
        let mut write = regroup_write(&faces, &groups, &ids, &stored_sizes, &residuals);
        self.fold_into_persons(&mut write, &faces, &joined)?;
        let moved_faces = write.assignments.len();
        write.meta = after_regroup(faces.len(), now_ms, caught_up);
        self.write_clustering_if_epoch_matches(epoch, write)?;
        Ok(GraphRegroup {
            reason,
            faces: faces.len(),
            groups: groups.iter().filter(|faces| faces.len() > 1).count(),
            lone_faces: groups.iter().filter(|faces| faces.len() == 1).count(),
            kept_ids: ids.iter().filter(|id| id.kept).count(),
            moved_faces,
            person_joins: joined.len(),
            person_join_faces: joined.iter().map(|(group, _)| group.len()).sum(),
            graph_build,
            elapsed: started.elapsed(),
        })
    }

    fn update_faces(
        &self,
        request: &GraphClusteringRequest,
        schedule: Schedule,
        new_faces: Vec<FaceForClustering>,
        epoch: u64,
    ) -> Result<GraphClustering> {
        let started = Instant::now();
        if new_faces.is_empty() {
            return Ok(GraphClustering::UpToDate);
        }
        if self.fill_state(Index::Face)? != FillState::Filled {
            if request.regroup == RegroupPolicy::Never {
                return Ok(GraphClustering::Deferred);
            }
            self.fill_face_index(false)?;
        }

        let mut cluster_of: HashMap<String, Option<String>> = HashMap::new();
        let mut members: HashMap<String, Vec<String>> = HashMap::new();
        self.db
            .for_each_unnamed_clusterable_face(|face_id, cluster_id| {
                if !try_file_id_from_face_id(&face_id)
                    .is_some_and(|file_id| request.file_ids.contains(&file_id))
                {
                    return;
                }
                if let Some(cluster_id) = &cluster_id {
                    members
                        .entry(cluster_id.clone())
                        .or_default()
                        .push(face_id.clone());
                }
                cluster_of.insert(face_id, cluster_id);
            })?;
        let new_ids: Vec<String> = new_faces.iter().map(|face| face.face_id.clone()).collect();
        let candidates: Vec<String> = cluster_of.keys().cloned().collect();
        let found = self.face_neighbours_among(&new_ids, &candidates, FACE_GRAPH_WIDTH)?;

        let touched_clusters: BTreeSet<&str> = found
            .values()
            .flatten()
            .filter_map(|(neighbour, _)| cluster_of.get(neighbour)?.as_deref())
            .collect();
        let existing_ids: Vec<String> = touched_clusters
            .into_iter()
            .flat_map(|cluster_id| members[cluster_id].iter().cloned())
            .collect();
        let existing = self.db.get_faces_for_clustering_by_ids(&existing_ids)?;
        let mut faces: Vec<FaceForClustering> = existing
            .into_iter()
            .filter(|face| face.embedding.as_deref().is_some_and(is_clusterable))
            .chain(new_faces)
            .collect();
        faces.sort_by(|a, b| a.face_id.cmp(&b.face_id));

        let positions: HashMap<&str, usize> = faces
            .iter()
            .enumerate()
            .map(|(position, face)| (face.face_id.as_str(), position))
            .collect();
        let mut cluster_ids: Vec<&str> = Vec::new();
        let mut keys: HashMap<&str, usize> = HashMap::new();
        let membership: Vec<Membership> = faces
            .iter()
            .map(|face| match face.cluster_id.as_deref() {
                Some(cluster_id) => {
                    Membership::Grouped(*keys.entry(cluster_id).or_insert_with(|| {
                        cluster_ids.push(cluster_id);
                        cluster_ids.len() - 1
                    }))
                }
                None => Membership::New,
            })
            .collect();
        let rows = Rows(
            faces
                .iter()
                .map(|face| {
                    found
                        .get(&face.face_id)
                        .into_iter()
                        .flatten()
                        .filter_map(|(neighbour, similarity)| {
                            Some((*positions.get(neighbour.as_str())?, *similarity))
                        })
                        .collect()
                })
                .collect(),
        );
        let graph_faces = graph_faces(&faces);
        let input: Vec<UpdateFace<'_>> = graph_faces
            .iter()
            .zip(&membership)
            .map(|(&face, &membership)| UpdateFace { face, membership })
            .collect();
        let placements = update(&input, &rows);

        let mut placed: HashMap<String, String> = HashMap::new();
        let mut fresh: HashMap<usize, String> = HashMap::new();
        let mut joined_existing = 0;
        for (face, placement) in faces.iter().zip(&placements) {
            if face.cluster_id.is_some() {
                continue;
            }
            let cluster_id = match placement {
                Some(Placement::Existing(key)) => {
                    joined_existing += 1;
                    cluster_ids[*key].to_owned()
                }
                Some(Placement::New(group)) => {
                    fresh.entry(*group).or_insert_with(new_cluster_id).clone()
                }
                None => new_cluster_id(),
            };
            placed.insert(face.face_id.clone(), cluster_id);
        }
        let mut new_group_sizes: HashMap<&str, usize> = HashMap::new();
        for cluster_id in placed.values() {
            if !keys.contains_key(cluster_id.as_str()) {
                *new_group_sizes.entry(cluster_id.as_str()).or_default() += 1;
            }
        }
        let new_groups = new_group_sizes.values().filter(|&&size| size > 1).count();
        let lone_faces = new_group_sizes.len() - new_groups;
        let gained: BTreeSet<&str> = placed.values().map(String::as_str).collect();
        let mut members: BTreeMap<&str, Vec<usize>> = BTreeMap::new();
        for (position, face) in faces.iter().enumerate() {
            let cluster_id = face
                .cluster_id
                .as_deref()
                .or_else(|| placed.get(&face.face_id).map(String::as_str))
                .filter(|cluster_id| gained.contains(cluster_id));
            if let Some(cluster_id) = cluster_id {
                members.entry(cluster_id).or_default().push(position);
            }
        }
        let groups: Vec<JoinGroup<'_>> = members
            .iter()
            .map(|(cluster_id, positions)| JoinGroup {
                faces: positions,
                moves_cluster: keys.contains_key(cluster_id).then_some(*cluster_id),
            })
            .collect();
        let targets = self.person_targets(request, &faces, &groups)?;
        let folded: BTreeMap<String, String> = members
            .keys()
            .zip(targets)
            .filter_map(|(cluster_id, target)| Some(((*cluster_id).to_owned(), target?)))
            .collect();
        let stored: Vec<String> = gained
            .iter()
            .filter(|cluster_id| keys.contains_key(*cluster_id))
            .map(|cluster_id| (*cluster_id).to_owned())
            .chain(folded.values().cloned())
            .collect();
        let mut sums = self.stored_members(&stored, &HashSet::new())?;
        for face in faces.iter().filter(|face| face.cluster_id.is_none()) {
            if let Some(cluster_id) = placed.get(&face.face_id) {
                sums.entry(cluster_id.clone())
                    .or_default()
                    .add(face.embedding.as_deref().unwrap_or_default());
            }
        }
        let new_faces = placed.len();
        let mut assignments = placed;
        let mut emptied = Vec::new();
        for (source, target) in &folded {
            if let Some(sum) = sums.remove(source) {
                sums.entry(target.clone()).or_default().absorb(sum);
            }
            if keys.contains_key(source.as_str()) {
                for face_id in self.db.get_face_ids_for_cluster(source)? {
                    assignments.insert(face_id, target.clone());
                }
                emptied.push(source.clone());
            }
        }
        for cluster_id in assignments.values_mut() {
            if let Some(target) = folded.get(cluster_id) {
                cluster_id.clone_from(target);
            }
        }
        let person_clusters: HashSet<&String> = folded.values().collect();
        let person_join_faces = assignments
            .values()
            .filter(|cluster_id| person_clusters.contains(cluster_id))
            .count();
        let write = ClusteringWrite {
            assignments,
            summaries: summaries(&means(sums)),
            removed_summaries: emptied.clone(),
            stale_covers: emptied,
            meta: schedule.after_update(new_faces),
        };
        self.write_clustering_if_epoch_matches(epoch, write)?;
        Ok(GraphClustering::Updated(GraphUpdate {
            new_faces,
            joined_existing,
            new_groups,
            lone_faces,
            person_joins: folded.len(),
            person_join_faces,
            elapsed: started.elapsed(),
        }))
    }

    fn known_faces(
        &self,
        faces: impl IntoIterator<Item = FaceForClustering>,
        file_ids: &HashSet<i64>,
        epoch: u64,
    ) -> Result<Vec<FaceForClustering>> {
        let mut known = Vec::new();
        let mut missing_files = BTreeSet::new();
        for face in faces {
            if !file_ids.contains(&face.file_id) {
                if face.cluster_id.is_none() {
                    missing_files.insert(face.file_id);
                }
            } else if face.embedding.as_deref().is_some_and(is_clusterable) {
                known.push(face);
            }
        }
        let missing_files: Vec<i64> = missing_files.into_iter().collect();
        self.delete_unclustered_faces_if_epoch_matches(epoch, &missing_files)?;
        Ok(known)
    }

    fn residual_members(
        &self,
        faces: &[FaceForClustering],
        stored_sizes: &HashMap<String, usize>,
    ) -> Result<HashMap<String, ClusterSum>> {
        let mut in_run: HashMap<&str, usize> = HashMap::new();
        for cluster_id in faces.iter().filter_map(|face| face.cluster_id.as_deref()) {
            *in_run.entry(cluster_id).or_default() += 1;
        }
        let partial: Vec<String> = in_run
            .into_iter()
            .filter(|&(cluster_id, faces)| {
                stored_sizes
                    .get(cluster_id)
                    .is_some_and(|&stored| stored > faces)
            })
            .map(|(cluster_id, _)| cluster_id.to_owned())
            .collect();
        let run_faces: HashSet<&str> = faces.iter().map(|face| face.face_id.as_str()).collect();
        self.stored_members(&partial, &run_faces)
    }

    fn stored_members(
        &self,
        cluster_ids: &[String],
        except: &HashSet<&str>,
    ) -> Result<HashMap<String, ClusterSum>> {
        let mut sums: HashMap<String, ClusterSum> = HashMap::new();
        self.db.for_each_face_embedding_for_clusters(
            cluster_ids,
            |cluster_id, face_id, embedding| {
                if !except.contains(face_id.as_str()) {
                    sums.entry(cluster_id).or_default().add_stored(&embedding);
                }
            },
        )?;
        Ok(sums)
    }
}

struct Rows(Vec<Vec<(usize, f32)>>);

impl Neighbours for Rows {
    fn similar_to(&self, face: usize) -> impl Iterator<Item = (usize, f32)> {
        self.0[face].iter().copied()
    }
}

#[derive(Clone, Default)]
struct ClusterSum {
    sum: Vec<f32>,
    embeddings: usize,
    faces: usize,
}

impl ClusterSum {
    fn add(&mut self, embedding: &[f32]) {
        if self.embeddings == 0 {
            self.sum = embedding.to_vec();
        } else {
            for (total, value) in self.sum.iter_mut().zip(embedding) {
                *total += value;
            }
        }
        self.embeddings += 1;
        self.faces += 1;
    }

    fn add_stored(&mut self, embedding: &[u8]) {
        match clusterable_embedding(embedding) {
            Some(embedding) => self.add(&embedding),
            None => self.faces += 1,
        }
    }
}

fn means(sums: HashMap<String, ClusterSum>) -> HashMap<String, ClusterMean> {
    sums.into_iter()
        .filter(|(_, sum)| sum.embeddings > 0)
        .filter_map(|(cluster_id, sum)| {
            let mean = normalized_mean_from_sum(sum.sum, sum.embeddings);
            is_clusterable(&mean).then_some((
                cluster_id,
                ClusterMean {
                    mean,
                    count: sum.faces,
                },
            ))
        })
        .collect()
}

fn graph_faces(faces: &[FaceForClustering]) -> Vec<GraphFace<'_>> {
    faces.iter().map(graph_face).collect()
}

fn graph_face(face: &FaceForClustering) -> GraphFace<'_> {
    GraphFace {
        file_id: face.file_id,
        embedding: face.embedding.as_deref().unwrap_or_default(),
        quality: if face.bad {
            Quality::Weak
        } else {
            Quality::Good
        },
        ml_version: face.ml_version,
    }
}

fn groups_of(labels: &[Option<usize>]) -> Vec<Vec<usize>> {
    let mut groups: Vec<Vec<usize>> = Vec::new();
    let mut positions: HashMap<usize, usize> = HashMap::new();
    for (face, label) in labels.iter().enumerate() {
        match label {
            Some(label) => {
                let position = *positions.entry(*label).or_insert_with(|| {
                    groups.push(Vec::new());
                    groups.len() - 1
                });
                groups[position].push(face);
            }
            None => groups.push(vec![face]),
        }
    }
    groups
}

fn regroup_write(
    faces: &[FaceForClustering],
    groups: &[Vec<usize>],
    ids: &[GroupId],
    stored_sizes: &HashMap<String, usize>,
    residuals: &HashMap<String, ClusterSum>,
) -> ClusteringWrite {
    let mut write = ClusteringWrite::default();
    let mut sums: HashMap<String, ClusterSum> = HashMap::new();
    for (group, GroupId { id, kept }) in groups.iter().zip(ids) {
        let unchanged = *kept
            && stored_sizes.get(id) == Some(&group.len())
            && group
                .iter()
                .all(|&face| faces[face].cluster_id.as_deref() == Some(id.as_str()));
        if unchanged {
            continue;
        }
        if *kept {
            write.stale_covers.push(id.clone());
        }
        let mut sum = residuals
            .get(id)
            .filter(|_| *kept)
            .cloned()
            .unwrap_or_default();
        for &face in group {
            sum.add(faces[face].embedding.as_deref().unwrap_or_default());
            if faces[face].cluster_id.as_deref() != Some(id.as_str()) {
                write
                    .assignments
                    .insert(faces[face].face_id.clone(), id.clone());
            }
        }
        sums.insert(id.clone(), sum);
    }
    let kept: HashSet<&str> = ids
        .iter()
        .filter(|id| id.kept)
        .map(|id| id.id.as_str())
        .collect();
    let left: BTreeSet<&str> = faces
        .iter()
        .filter_map(|face| face.cluster_id.as_deref())
        .filter(|id| !kept.contains(id))
        .collect();
    for id in left {
        write.stale_covers.push(id.to_owned());
        match residuals.get(id) {
            Some(residual) => {
                sums.insert(id.to_owned(), residual.clone());
            }
            None => write.removed_summaries.push(id.to_owned()),
        }
    }
    write.summaries = summaries(&means(sums));
    write
}
