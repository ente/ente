use std::collections::{HashMap, HashSet};

use ente_vecdb::VecDb;

use super::fill::decode_centroid;
use super::index::FACE_INDEX_MINIMUM_SCORE;
use super::{Error, FillState, Index, IndexResult, MlStore, Result, state};
use crate::ml_data::MlData;
use crate::ml_db::{
    self, ClipEmbedding, ClusterSummary, ClusteringWrite, FaceRow, FdStatus,
    try_file_id_from_face_id,
};
use crate::people::PersonLinks;

#[derive(Default)]
struct IndexBatch {
    keys: Vec<String>,
    vectors: Vec<Vec<f32>>,
    rejected_keys: Vec<String>,
}

impl FromIterator<(String, Option<Vec<f32>>)> for IndexBatch {
    fn from_iter<I: IntoIterator<Item = (String, Option<Vec<f32>>)>>(entries: I) -> Self {
        let mut batch = Self::default();
        for (key, vector) in entries {
            match vector {
                Some(vector) => {
                    batch.keys.push(key);
                    batch.vectors.push(vector);
                }
                None => batch.rejected_keys.push(key),
            }
        }
        let accepted: HashSet<&str> = batch.keys.iter().map(String::as_str).collect();
        batch
            .rejected_keys
            .retain(|key| !accepted.contains(key.as_str()));
        batch
    }
}

impl MlStore {
    pub fn put_ml_data(&self, data: &[MlData]) -> Result<()> {
        check_ml_data(data)?;
        let with_faces: Vec<i64> = data
            .iter()
            .filter(|file| file.faces.is_some())
            .map(|file| file.file_id)
            .collect();
        let faces: Vec<FaceRow> = data
            .iter()
            .filter_map(|file| file.faces.as_deref())
            .flatten()
            .cloned()
            .collect();
        let clips: Vec<ClipEmbedding> = data.iter().filter_map(|file| file.clip.clone()).collect();
        let _mutations = self.lock_mutations();
        if !with_faces.is_empty() {
            let result = self.replace_faces(&with_faces, &faces);
            self.bump_cluster_mutation_epoch();
            result?;
        }
        self.write_clip(&clips)
    }

    fn replace_faces(&self, file_ids: &[i64], faces: &[FaceRow]) -> Result<()> {
        let write_rows = || self.db.replace_faces_for_files(file_ids, faces);
        if self.index_is_stale(Index::Face)? {
            return write_rows().map_err(Into::into);
        }
        let replaced = self.db.get_face_ids_for_file_ids(file_ids)?;
        self.upsert_faces(&face_batch(faces, replaced), write_rows)
    }

    fn upsert_faces(
        &self,
        batch: &IndexBatch,
        write_rows: impl FnOnce() -> ml_db::Result<()>,
    ) -> Result<()> {
        let outcome = tolerate_face_index_failure(self.upsert(Index::Face, batch, write_rows));
        if outcome.is_err() {
            self.invalidate(Index::Face)?;
        }
        outcome
    }

    fn delete_faces(
        &self,
        file_ids: &[i64],
        delete_rows: impl FnOnce() -> ml_db::Result<()>,
    ) -> Result<()> {
        if self.index_is_stale(Index::Face)? {
            return delete_rows().map_err(Into::into);
        }
        let stored = self.db.get_face_ids_for_file_ids(file_ids)?;
        delete_rows()?;
        let removed = self.remove_deleted_face_vectors(file_ids, stored);
        if removed.is_err() {
            self.invalidate(Index::Face)?;
        }
        removed
    }

    fn remove_deleted_face_vectors(&self, file_ids: &[i64], stored: Vec<String>) -> Result<()> {
        let kept: HashSet<String> = self
            .db
            .get_face_ids_for_file_ids(file_ids)?
            .into_iter()
            .collect();
        let deleted: Vec<String> = stored
            .into_iter()
            .filter(|face_id| !kept.contains(face_id))
            .collect();
        tolerate_face_index_failure(
            self.index_write(Index::Face, |vecdb| vecdb.bulk_remove(&deleted)),
        )
    }

    pub(super) fn mutate_clusters<T>(&self, write: impl FnOnce() -> Result<T>) -> Result<T> {
        let _mutations = self.lock_mutations();
        let result = write();
        self.bump_cluster_mutation_epoch();
        result
    }

    pub fn replace_person_links(&self, links: &PersonLinks) -> Result<()> {
        self.mutate_clusters(|| {
            self.db
                .replace_person_links(&links.face_clusters, &links.cluster_people)?;
            Ok(())
        })
    }

    pub fn put_clip(&self, embeddings: &[ClipEmbedding]) -> Result<()> {
        if embeddings.is_empty() {
            return Ok(());
        }
        let _mutations = self.lock_mutations();
        self.write_clip(embeddings)
    }

    fn write_clip(&self, embeddings: &[ClipEmbedding]) -> Result<()> {
        if embeddings.is_empty() {
            return Ok(());
        }
        self.upsert(Index::Clip, &clip_batch(embeddings), || {
            self.db.insert_clip_rows(embeddings)
        })
    }

    pub fn delete_clip(&self, file_ids: &[i64]) -> Result<()> {
        if file_ids.is_empty() {
            return Ok(());
        }
        let _mutations = self.lock_mutations();
        self.db.delete_clip_rows(file_ids)?;
        if self.index_is_stale(Index::Clip)? {
            return Ok(());
        }
        let keys: Vec<String> = file_ids.iter().map(ToString::to_string).collect();
        self.index_write(Index::Clip, |vecdb| vecdb.bulk_remove(&keys))
    }

    pub fn delete_all_clip(&self) -> Result<()> {
        let _mutations = self.lock_mutations();
        self.db.delete_all_clip_rows()?;
        self.reset_index(Index::Clip)
    }

    pub fn cluster_summary_update(&self, summary: &HashMap<String, ClusterSummary>) -> Result<()> {
        if summary.is_empty() {
            return Ok(());
        }
        self.mutate_clusters(|| {
            self.upsert(Index::ClusterCentroid, &centroid_batch(summary), || {
                self.db.upsert_cluster_summary_rows(summary)
            })
        })
    }

    pub(super) fn cluster_summary_update_if_epoch_matches(
        &self,
        expected_epoch: u64,
        summary: &HashMap<String, ClusterSummary>,
    ) -> Result<bool> {
        let _mutations = self.lock_mutations();
        if self.cluster_mutation_epoch() != expected_epoch {
            return Ok(false);
        }
        if summary.is_empty() {
            return Ok(true);
        }
        let result = self.upsert(Index::ClusterCentroid, &centroid_batch(summary), || {
            self.db.upsert_cluster_summary_rows(summary)
        });
        self.bump_cluster_mutation_epoch();
        result.map(|()| true)
    }

    fn write_face_clusters_locked(
        &self,
        face_id_to_cluster_id: &HashMap<String, String>,
        summary: &HashMap<String, ClusterSummary>,
    ) -> Result<()> {
        self.upsert(Index::ClusterCentroid, &centroid_batch(summary), || {
            self.db
                .update_face_clusters_and_summaries(face_id_to_cluster_id, summary)
        })
    }

    pub(super) fn assign_face_clusters(
        &self,
        face_id_to_cluster_id: &HashMap<String, String>,
        summary: &HashMap<String, ClusterSummary>,
    ) -> Result<()> {
        if face_id_to_cluster_id.is_empty() {
            return Ok(());
        }
        self.mutate_clusters(|| self.write_face_clusters_locked(face_id_to_cluster_id, summary))
    }

    pub(super) fn assign_face_clusters_if_epoch_matches(
        &self,
        run_epoch: &mut u64,
        face_id_to_cluster_id: &HashMap<String, String>,
        summary: &HashMap<String, ClusterSummary>,
    ) -> Result<()> {
        let _mutations = self.lock_mutations();
        if self.cluster_mutation_epoch() != *run_epoch {
            return Err(Error::StaleClusteringRun);
        }
        if face_id_to_cluster_id.is_empty() {
            return Ok(());
        }
        let result = self.write_face_clusters_locked(face_id_to_cluster_id, summary);
        let next_epoch = self.bump_cluster_mutation_epoch();
        if result.is_ok() || matches!(result, Err(Error::Index(_))) {
            *run_epoch = next_epoch;
        }
        result
    }

    pub(super) fn write_clustering_if_epoch_matches(
        &self,
        expected_epoch: u64,
        mut write: ClusteringWrite,
    ) -> Result<()> {
        let _mutations = self.lock_mutations();
        if self.cluster_mutation_epoch() != expected_epoch {
            return Err(Error::StaleClusteringRun);
        }
        let changes_centroids = !write.summaries.is_empty() || !write.removed_summaries.is_empty();
        let centroids = state::read(&self.db, Index::ClusterCentroid)?;
        if changes_centroids && centroids != FillState::Stale {
            write.meta.push(state::stale_entry(Index::ClusterCentroid));
        }
        let result = self
            .db
            .write_clustering(&write)
            .map_err(Error::from)
            .and_then(|()| match centroids {
                FillState::Filled if changes_centroids => self
                    .rewrite_centroids(&write)
                    .and_then(|()| state::clear_stale_entry(&self.db, Index::ClusterCentroid)),
                FillState::Filled | FillState::Filling | FillState::Stale => Ok(()),
            });
        self.bump_cluster_mutation_epoch();
        match result {
            Err(Error::Index(error)) => {
                log::warn!("cluster centroid index write failed while clustering faces: {error}");
                Ok(())
            }
            result => result,
        }
    }

    fn rewrite_centroids(&self, write: &ClusteringWrite) -> Result<()> {
        let batch = centroid_batch(&write.summaries);
        self.index_write(Index::ClusterCentroid, |vecdb| {
            vecdb.bulk_add(&batch.keys, &batch.vectors)
        })?;
        let removed: Vec<String> = batch
            .rejected_keys
            .iter()
            .chain(&write.removed_summaries)
            .cloned()
            .collect();
        self.index_write(Index::ClusterCentroid, |vecdb| vecdb.bulk_remove(&removed))
    }

    pub fn bulk_insert_faces(&self, faces: &[FaceRow]) -> Result<()> {
        if faces.is_empty() {
            return Ok(());
        }
        self.mutate_clusters(|| {
            self.upsert_faces(&face_batch(faces, Vec::new()), || {
                self.db.bulk_insert_faces(faces)
            })
        })
    }

    pub fn prune_resolved_face_error_results(&self, file_ids: &[i64]) -> Result<()> {
        let _mutations = self.lock_mutations();
        self.db.prune_resolved_face_error_results(file_ids)?;
        Ok(())
    }

    pub fn put_face_id_cached_for_person_or_cluster(
        &self,
        person_or_cluster_id: &str,
        face_id: &str,
    ) -> Result<()> {
        let _mutations = self.lock_mutations();
        self.db
            .put_face_id_cached_for_person_or_cluster(person_or_cluster_id, face_id)?;
        Ok(())
    }

    pub fn remove_face_id_cached_for_person_or_cluster(
        &self,
        person_or_cluster_id: &str,
    ) -> Result<()> {
        let _mutations = self.lock_mutations();
        self.db
            .remove_face_id_cached_for_person_or_cluster(person_or_cluster_id)?;
        Ok(())
    }

    pub fn put_fd_status(&self, fd_status_list: &[FdStatus]) -> Result<()> {
        let _mutations = self.lock_mutations();
        self.db.put_fd_status(fd_status_list)?;
        Ok(())
    }

    pub(super) fn delete_unclustered_faces_if_epoch_matches(
        &self,
        expected_epoch: u64,
        file_ids: &[i64],
    ) -> Result<()> {
        let _mutations = self.lock_mutations();
        if self.cluster_mutation_epoch() != expected_epoch {
            return Err(Error::StaleClusteringRun);
        }
        if file_ids.is_empty() {
            return Ok(());
        }
        self.delete_faces(file_ids, || {
            self.db.delete_unclustered_face_index_for_files(file_ids)
        })
    }

    pub fn update_face_id_to_cluster_id(
        &self,
        face_id_to_cluster_id: &HashMap<String, String>,
    ) -> Result<()> {
        if face_id_to_cluster_id.is_empty() {
            return Ok(());
        }
        self.mutate_clusters(|| {
            self.db
                .update_face_id_to_cluster_id(face_id_to_cluster_id)?;
            Ok(())
        })
    }

    pub fn force_update_cluster_ids(
        &self,
        face_id_to_cluster_id: &HashMap<String, String>,
    ) -> Result<()> {
        if face_id_to_cluster_id.is_empty() {
            return Ok(());
        }
        self.mutate_clusters(|| {
            self.db.force_update_cluster_ids(face_id_to_cluster_id)?;
            Ok(())
        })
    }

    pub fn remove_face_id_to_cluster_id(
        &self,
        face_id_to_cluster_id: &HashMap<String, String>,
    ) -> Result<()> {
        if face_id_to_cluster_id.is_empty() {
            return Ok(());
        }
        self.mutate_clusters(|| {
            self.db
                .remove_face_id_to_cluster_id(face_id_to_cluster_id)?;
            Ok(())
        })
    }

    pub fn assign_cluster_to_person(&self, person_id: &str, cluster_id: &str) -> Result<()> {
        self.mutate_clusters(|| {
            self.db.assign_cluster_to_person(person_id, cluster_id)?;
            Ok(())
        })
    }

    pub fn bulk_assign_cluster_to_person_id(
        &self,
        cluster_to_person_id: &HashMap<String, String>,
    ) -> Result<()> {
        if cluster_to_person_id.is_empty() {
            return Ok(());
        }
        self.mutate_clusters(|| {
            self.db
                .bulk_assign_cluster_to_person_id(cluster_to_person_id)?;
            Ok(())
        })
    }

    pub fn capture_not_person_feedback(&self, person_id: &str, cluster_id: &str) -> Result<()> {
        self.mutate_clusters(|| {
            self.db.capture_not_person_feedback(person_id, cluster_id)?;
            Ok(())
        })
    }

    pub fn bulk_capture_not_person_feedback(
        &self,
        cluster_to_person_id: &HashMap<String, String>,
    ) -> Result<()> {
        if cluster_to_person_id.is_empty() {
            return Ok(());
        }
        self.mutate_clusters(|| {
            self.db
                .bulk_capture_not_person_feedback(cluster_to_person_id)?;
            Ok(())
        })
    }

    pub fn remove_person(&self, person_id: &str) -> Result<()> {
        self.mutate_clusters(|| {
            self.db.remove_person(person_id)?;
            Ok(())
        })
    }

    pub fn ungroup_person(&self, person_id: &str) -> Result<()> {
        self.mutate_clusters(|| {
            let cluster_ids = self.db.ungroup_person(person_id)?;
            if cluster_ids.is_empty() || self.index_is_stale(Index::ClusterCentroid)? {
                return Ok(());
            }
            self.index_write(Index::ClusterCentroid, |vecdb| {
                vecdb.bulk_remove(&cluster_ids)
            })
        })
    }

    pub fn delete_face_index_for_files(&self, file_ids: &[i64]) -> Result<()> {
        if file_ids.is_empty() {
            return Ok(());
        }
        self.mutate_clusters(|| {
            self.delete_faces(file_ids, || self.db.delete_face_index_for_files(file_ids))
        })
    }

    pub fn remove_cluster_to_person(&self, person_id: &str, cluster_id: &str) -> Result<()> {
        self.mutate_clusters(|| {
            self.db.remove_cluster_to_person(person_id, cluster_id)?;
            Ok(())
        })
    }

    pub fn remove_not_person_feedback(&self, person_id: &str, cluster_id: &str) -> Result<()> {
        self.mutate_clusters(|| {
            self.db.remove_not_person_feedback(person_id, cluster_id)?;
            Ok(())
        })
    }

    pub fn drop_faces_feedback_tables(&self) -> Result<()> {
        self.mutate_clusters(|| {
            self.db.drop_faces_feedback_tables()?;
            Ok(())
        })
    }

    pub fn delete_cluster_summary(&self, cluster_id: &str) -> Result<()> {
        self.mutate_clusters(|| {
            self.db.delete_cluster_summary_row(cluster_id)?;
            if self.index_is_stale(Index::ClusterCentroid)? {
                return Ok(());
            }
            self.index_write(Index::ClusterCentroid, |vecdb| vecdb.remove(cluster_id))
        })
    }

    pub fn drop_clusters_and_person_table(&self, faces: bool) -> Result<()> {
        self.mutate_clusters(|| {
            self.forget_graph_clustering()?;
            if faces {
                state::mark_stale(&self.db, Index::Face)?;
            }
            self.db.reset_cluster_tables(faces)?;
            let centroid_reset = self.reset_index(Index::ClusterCentroid);
            if faces {
                tolerate_face_index_failure(self.reset_index(Index::Face))?;
            }
            centroid_reset
        })
    }

    pub fn clear_all(&self) -> Result<()> {
        self.mutate_clusters(|| {
            self.db.clear_all_tables()?;
            let mut outcome = Ok(());
            for slot in &self.indexes {
                outcome = outcome.and(slot.purge());
            }
            outcome
        })
    }

    fn index_is_stale(&self, index: Index) -> Result<bool> {
        Ok(state::read(&self.db, index)? == FillState::Stale)
    }

    fn upsert(
        &self,
        index: Index,
        batch: &IndexBatch,
        write_rows: impl FnOnce() -> ml_db::Result<()>,
    ) -> Result<()> {
        if self.index_is_stale(index)? {
            return write_rows().map_err(Into::into);
        }
        match self.index_write(index, |vecdb| vecdb.bulk_add(&batch.keys, &batch.vectors)) {
            Ok(()) => {
                write_rows()?;
                self.index_write(index, |vecdb| vecdb.bulk_remove(&batch.rejected_keys))
            }
            Err(Error::Index(error)) => {
                write_rows()?;
                Err(Error::Index(error))
            }
            Err(error) => Err(error),
        }
    }

    pub(super) fn index_write<T>(
        &self,
        index: Index,
        operation: impl Fn(&VecDb) -> IndexResult<T>,
    ) -> Result<()> {
        let outcome = self.with_index(index, operation);
        if let Err(Error::Index(_)) = &outcome {
            self.invalidate(index)?;
        }
        outcome.map(drop)
    }

    fn invalidate(&self, index: Index) -> Result<()> {
        state::mark_stale(&self.db, index)?;
        if let Err(error) = self.indexes[index.position()].purge() {
            log::warn!("could not purge the stale {} index: {error}", index.name());
        }
        Ok(())
    }

    fn reset_index(&self, index: Index) -> Result<()> {
        self.index_write(index, VecDb::reset)?;
        state::mark_filled(&self.db, index)
    }
}

fn check_ml_data(data: &[MlData]) -> Result<()> {
    let mut seen = HashSet::new();
    for file in data {
        let file_id = file.file_id;
        if !seen.insert(file_id) {
            return Err(Error::InvalidArgument(format!(
                "ML data for file {file_id} is given more than once"
            )));
        }
        let own_rows = file.faces.iter().flatten().all(|face| {
            face.file_id == file_id && try_file_id_from_face_id(&face.face_id) == Some(file_id)
        }) && file
            .clip
            .as_ref()
            .is_none_or(|clip| clip.file_id == file_id);
        if !own_rows {
            return Err(Error::InvalidArgument(format!(
                "ML data for file {file_id} holds rows of another file"
            )));
        }
    }
    Ok(())
}

fn clip_batch(embeddings: &[ClipEmbedding]) -> IndexBatch {
    embeddings
        .iter()
        .map(|embedding| {
            let key = embedding.file_id.to_string();
            let vector: Vec<f32> = embedding
                .embedding
                .iter()
                .map(|value| *value as f32)
                .collect();
            let accepted = Index::Clip.accepts(&key, &vector).then_some(vector);
            (key, accepted)
        })
        .collect()
}

fn face_batch(faces: &[FaceRow], replaced: Vec<String>) -> IndexBatch {
    let last_positions: HashMap<&str, usize> = faces
        .iter()
        .enumerate()
        .map(|(position, face)| (face.face_id.as_str(), position))
        .collect();
    faces
        .iter()
        .enumerate()
        .filter(|(position, face)| last_positions[face.face_id.as_str()] == *position)
        .map(|(_, face)| (face.face_id.clone(), face_vector(face)))
        .chain(replaced.into_iter().map(|face_id| (face_id, None)))
        .collect()
}

fn tolerate_face_index_failure(outcome: Result<()>) -> Result<()> {
    match outcome {
        Err(Error::Index(error)) => {
            log::warn!("face index write failed, it stays stale until refilled: {error}");
            Ok(())
        }
        outcome => outcome,
    }
}

fn face_vector(face: &FaceRow) -> Option<Vec<f32>> {
    if face.score < FACE_INDEX_MINIMUM_SCORE {
        return None;
    }
    let vector: Vec<f32> = face.embedding.iter().map(|value| *value as f32).collect();
    Index::Face
        .accepts(&face.face_id, &vector)
        .then_some(vector)
}

fn centroid_batch(summary: &HashMap<String, ClusterSummary>) -> IndexBatch {
    summary
        .iter()
        .map(|(cluster_id, summary)| {
            (
                cluster_id.clone(),
                decode_centroid(cluster_id, &summary.avg),
            )
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use std::collections::{HashMap, HashSet};
    use std::sync::mpsc;
    use std::thread;
    use std::time::Duration;

    use ente_vecdb::{SearchParams, VecDbError};

    use crate::db::Connection;
    use crate::ml_data::MlData;
    use crate::ml_db::FaceRow;
    use crate::ml_db::tests::deny_cluster_summary_inserts_after;
    use crate::ml_db::vector_encoding::encode_evector;
    use crate::ml_db::{CLIP_EMBEDDING_DIMENSIONS, ClusterSummary};
    use crate::ml_store::tests::{
        DB_FILE, centroid, clip, clips, empty, face, hot_position, index_path, live_count, meta,
        nearest, one_hot, open, open_with_unusable_clip_index,
    };
    #[cfg(unix)]
    use crate::ml_store::tests::{degrade_clip_index_through_a_failed_compaction, open_in};
    use crate::ml_store::{Error, FaceClusteringRequest, FillOutcome, FillState, Index, MlStore};

    fn named(file_id: i64, name: &str) -> FaceRow {
        FaceRow {
            face_id: format!("{file_id}_{name}"),
            ..face(file_id, 0.0)
        }
    }

    fn face_ids(store: &MlStore, file_id: i64) -> Vec<String> {
        let mut ids: Vec<String> = store
            .db()
            .get_faces_for_given_file_id(file_id)
            .unwrap()
            .into_iter()
            .map(|face| face.face_id)
            .collect();
        ids.sort();
        ids
    }

    #[test]
    fn put_ml_data_replaces_the_faces_it_carries_and_stores_clip() {
        let (_directory, store) = open();
        store.fill_clip_index(false).unwrap();
        store.put_ml_data(&[]).unwrap();
        store
            .put_ml_data(&[
                MlData {
                    file_id: 1,
                    faces: Some(vec![named(1, "a"), named(1, "b")]),
                    clip: Some(clip(1)),
                },
                MlData {
                    file_id: 2,
                    faces: Some(vec![named(2, "a")]),
                    clip: None,
                },
            ])
            .unwrap();
        assert_eq!(face_ids(&store, 1), ["1_a", "1_b"]);
        assert_eq!(face_ids(&store, 2), ["2_a"]);

        store
            .put_ml_data(&[
                MlData {
                    file_id: 1,
                    faces: Some(vec![named(1, "c")]),
                    clip: None,
                },
                MlData {
                    file_id: 2,
                    faces: None,
                    clip: Some(clip(2)),
                },
            ])
            .unwrap();
        assert_eq!(face_ids(&store, 1), ["1_c"]);
        assert_eq!(face_ids(&store, 2), ["2_a"]);
        assert_eq!(store.db().count_clip_rows().unwrap(), 2);
        assert_eq!(live_count(&store, Index::Clip), 2);
        assert!(store.contains(Index::Clip, "1").unwrap());
        assert!(store.contains(Index::Clip, "2").unwrap());
    }

    #[test]
    fn an_empty_put_clip_returns_without_waiting_for_the_mutation_lock() {
        let (_directory, store) = open();
        let store = &store;
        let (done, finished) = mpsc::channel();
        thread::scope(|scope| {
            let mutations = store.lock_mutations();
            scope.spawn(move || done.send(store.put_clip(&[]).is_ok()));
            let returned = finished.recv_timeout(Duration::from_secs(10));
            drop(mutations);
            assert_eq!(returned, Ok(true));
        });
    }

    #[test]
    fn put_ml_data_drops_the_cluster_links_of_the_faces_it_replaces() {
        let (_directory, store) = open();
        store
            .put_ml_data(&[
                MlData {
                    file_id: 1,
                    faces: Some(vec![named(1, "a"), named(1, "b")]),
                    clip: None,
                },
                MlData {
                    file_id: 2,
                    faces: Some(vec![named(2, "a")]),
                    clip: None,
                },
            ])
            .unwrap();
        let assignments = [("1_a", "c1"), ("1_b", "c1"), ("2_a", "c2")]
            .map(|(face_id, cluster_id)| (face_id.to_owned(), cluster_id.to_owned()));
        store
            .db()
            .update_face_id_to_cluster_id(&HashMap::from(assignments))
            .unwrap();

        store
            .put_ml_data(&[MlData {
                file_id: 1,
                faces: Some(vec![named(1, "b"), named(1, "c")]),
                clip: None,
            }])
            .unwrap();
        let clusters = store
            .db()
            .get_cluster_to_face_ids(&HashSet::from(["c1".to_owned(), "c2".to_owned()]))
            .unwrap();
        assert_eq!(
            clusters,
            HashMap::from([
                ("c1".to_owned(), vec!["1_b".to_owned()]),
                ("c2".to_owned(), vec!["2_a".to_owned()]),
            ])
        );
    }

    #[test]
    fn put_ml_data_refuses_repeated_or_foreign_rows_before_writing() {
        let (_directory, store) = open();
        store
            .put_ml_data(&[MlData {
                file_id: 1,
                faces: Some(vec![face(1, 0.0)]),
                clip: None,
            }])
            .unwrap();
        let replacing = |file_id: i64| MlData {
            file_id,
            faces: Some(Vec::new()),
            clip: Some(clip(file_id)),
        };
        let rejected = [
            vec![replacing(1), replacing(1)],
            vec![
                replacing(1),
                MlData {
                    faces: Some(vec![face(2, 0.0)]),
                    ..replacing(3)
                },
            ],
            vec![
                replacing(1),
                MlData {
                    faces: Some(vec![FaceRow {
                        face_id: "2_a".to_owned(),
                        ..face(3, 0.0)
                    }]),
                    ..replacing(3)
                },
            ],
            vec![
                replacing(1),
                MlData {
                    clip: Some(clip(2)),
                    ..replacing(3)
                },
            ],
        ];
        for data in rejected {
            assert!(matches!(
                store.put_ml_data(&data),
                Err(Error::InvalidArgument(_))
            ));
            assert_eq!(face_ids(&store, 1), ["1_0"]);
            assert_eq!(store.db().count_clip_rows().unwrap(), 0);
        }
    }

    #[test]
    fn put_clip_round_trips_through_sql_and_index() {
        let (_directory, store) = open();
        assert_eq!(
            store.fill_clip_index(false).unwrap(),
            empty(FillOutcome::Completed)
        );
        assert_eq!(store.fill_state(Index::Clip).unwrap(), FillState::Filled);
        store.put_clip(&[]).unwrap();
        store.put_clip(&clips([1, 2, 3])).unwrap();
        assert_eq!(store.db().count_clip_rows().unwrap(), 3);
        assert_eq!(live_count(&store, Index::Clip), 3);
        assert!(store.contains(Index::Clip, "2").unwrap());
        assert!(!store.contains(Index::Clip, "4").unwrap());
        let stored = store.get_vector(Index::Clip, "2").unwrap().unwrap();
        assert_eq!(stored.len(), CLIP_EMBEDDING_DIMENSIONS);
        assert_eq!(hot_position(&stored), Some(2));
        assert_eq!(store.get_vector(Index::Clip, "4").unwrap(), None);
        assert_eq!(
            nearest(&store, Index::Clip, &one_hot(CLIP_EMBEDDING_DIMENSIONS, 3)),
            "3"
        );

        let params = SearchParams {
            limit: Some(1),
            ..SearchParams::default()
        };
        let queries = [
            one_hot(CLIP_EMBEDDING_DIMENSIONS, 1),
            one_hot(CLIP_EMBEDDING_DIMENSIONS, 2),
        ];
        let found = store.bulk_search(Index::Clip, &queries, &params).unwrap();
        assert_eq!(found[0][0].key, "1");
        assert_eq!(found[1][0].key, "2");
        let stored_matches = store
            .bulk_search_stored(
                Index::Clip,
                &["1".to_string(), "9".to_string()],
                2,
                None,
                true,
                false,
            )
            .unwrap();
        assert_eq!(stored_matches.len(), 1);
        assert_eq!(stored_matches[0].key, "1");
        let neighbours: Vec<&str> = stored_matches[0]
            .matches
            .iter()
            .map(|found| found.key.as_str())
            .collect();
        assert_eq!(neighbours.len(), 2);
        assert!(neighbours.contains(&"2") && neighbours.contains(&"3"));
        assert!(matches!(
            store.search(Index::Clip, &[1.0; 3], &params),
            Err(Error::Index(VecDbError::DimensionMismatch { .. }))
        ));
    }

    #[test]
    fn delete_clip_removes_sql_rows_and_vectors() {
        let (_directory, store) = open();
        store.fill_clip_index(false).unwrap();
        store.put_clip(&clips([1, 2, 3])).unwrap();
        store.delete_clip(&[]).unwrap();
        store.delete_clip(&[1, 3, 9]).unwrap();
        assert_eq!(
            store.db().clip_indexed_file_with_version().unwrap(),
            HashMap::from([(2, 1)])
        );
        assert!(!store.contains(Index::Clip, "1").unwrap());
        assert!(store.contains(Index::Clip, "2").unwrap());
        assert_eq!(live_count(&store, Index::Clip), 1);
    }

    #[test]
    fn non_finite_clip_vectors_stay_out_of_the_index() {
        let (_directory, store) = open();
        store.fill_clip_index(false).unwrap();
        let mut rows = clips([1, 2]);
        rows[0].embedding[0] = f64::NAN;
        rows[1].embedding[0] = f64::MAX;
        store.put_clip(&rows).unwrap();
        assert_eq!(store.db().count_clip_rows().unwrap(), 2);
        assert!(!store.contains(Index::Clip, "1").unwrap());
        assert!(!store.contains(Index::Clip, "2").unwrap());
        assert_eq!(live_count(&store, Index::Clip), 0);
        assert_eq!(store.fill_state(Index::Clip).unwrap(), FillState::Filled);
    }

    #[test]
    fn empty_clip_markers_are_stored_in_sql_and_kept_out_of_the_index() {
        let (_directory, store) = open();
        store.fill_clip_index(false).unwrap();
        store.put_clip(&clips([1])).unwrap();
        let mut marker = clips([2]);
        marker[0].embedding = vec![];
        store.put_clip(&marker).unwrap();

        assert_eq!(
            store.db().clip_indexed_file_with_version().unwrap(),
            HashMap::from([(1, 1), (2, 1)])
        );
        assert!(store.contains(Index::Clip, "1").unwrap());
        assert!(!store.contains(Index::Clip, "2").unwrap());
        assert_eq!(live_count(&store, Index::Clip), 1);
        assert_eq!(store.fill_state(Index::Clip).unwrap(), FillState::Filled);
    }

    #[test]
    fn rejected_clip_embeddings_evict_previously_indexed_vectors() {
        let (_directory, store) = open();
        store.fill_clip_index(false).unwrap();
        store.put_clip(&clips([1, 2, 3, 4])).unwrap();
        let mut replacements = clips([1, 2, 3]);
        replacements[0].embedding = vec![];
        replacements[1].embedding = vec![1.0, 2.0];
        replacements[2].embedding[0] = f64::NAN;
        store.put_clip(&replacements).unwrap();

        assert_eq!(store.db().count_clip_rows().unwrap(), 4);
        for file_id in ["1", "2", "3"] {
            assert!(!store.contains(Index::Clip, file_id).unwrap(), "{file_id}");
        }
        assert!(store.contains(Index::Clip, "4").unwrap());
        assert_eq!(live_count(&store, Index::Clip), 1);
        assert_eq!(store.fill_state(Index::Clip).unwrap(), FillState::Filled);
        let refill = store.fill_clip_index(true).unwrap();
        assert_eq!((refill.indexed, refill.skipped), (1, 3));
    }

    #[test]
    fn rejected_centroids_evict_previously_indexed_vectors() {
        let (_directory, store) = open();
        store.fill_cluster_centroid_index(false).unwrap();
        store
            .cluster_summary_update(&HashMap::from([centroid("c1", 1), centroid("c2", 2)]))
            .unwrap();
        let malformed = ClusterSummary {
            avg: encode_evector(&[1.0, 2.0]),
            count: 1,
        };
        store
            .cluster_summary_update(&HashMap::from([("c1".to_string(), malformed)]))
            .unwrap();

        assert_eq!(store.db().count_cluster_summaries().unwrap(), 2);
        assert!(!store.contains(Index::ClusterCentroid, "c1").unwrap());
        assert!(store.contains(Index::ClusterCentroid, "c2").unwrap());
        assert_eq!(live_count(&store, Index::ClusterCentroid), 1);
        assert_eq!(
            store.fill_state(Index::ClusterCentroid).unwrap(),
            FillState::Filled
        );
    }

    #[test]
    fn stale_indexes_are_skipped_by_writes() {
        let (_directory, store) = open();
        store.put_clip(&clips([1, 2])).unwrap();
        store.delete_clip(&[2]).unwrap();
        store
            .cluster_summary_update(&HashMap::from([centroid("c1", 1), centroid("c2", 2)]))
            .unwrap();
        store.delete_cluster_summary("c2").unwrap();
        assert_eq!(store.db().count_clip_rows().unwrap(), 1);
        assert_eq!(store.db().count_cluster_summaries().unwrap(), 1);
        assert!(!store.contains(Index::Clip, "1").unwrap());
        assert!(!store.contains(Index::ClusterCentroid, "c1").unwrap());
        assert_eq!(live_count(&store, Index::Clip), 0);
        assert_eq!(live_count(&store, Index::ClusterCentroid), 0);
        assert_eq!(store.fill_state(Index::Clip).unwrap(), FillState::Stale);
        assert_eq!(
            store.fill_state(Index::ClusterCentroid).unwrap(),
            FillState::Stale
        );
    }

    #[test]
    fn cluster_summary_writes_go_through_while_filling() {
        let (_directory, store) = open();
        store.fill_cluster_centroid_index(false).unwrap();
        store
            .db()
            .set_meta("cluster_centroid.fill", "filling")
            .unwrap();
        let mut summaries = HashMap::from([centroid("c1", 1)]);
        summaries.insert(
            "short".to_string(),
            ClusterSummary {
                avg: encode_evector(&[1.0, 2.0]),
                count: 1,
            },
        );
        store.cluster_summary_update(&summaries).unwrap();
        store.cluster_summary_update(&HashMap::new()).unwrap();
        assert_eq!(store.db().count_cluster_summaries().unwrap(), 2);
        assert!(store.contains(Index::ClusterCentroid, "c1").unwrap());
        assert!(!store.contains(Index::ClusterCentroid, "short").unwrap());
        assert_eq!(
            store.fill_state(Index::ClusterCentroid).unwrap(),
            FillState::Filling
        );

        store.delete_cluster_summary("c1").unwrap();
        assert_eq!(store.db().count_cluster_summaries().unwrap(), 1);
        assert!(!store.contains(Index::ClusterCentroid, "c1").unwrap());
        assert_eq!(
            store.fill_state(Index::ClusterCentroid).unwrap(),
            FillState::Filling
        );
    }

    #[test]
    fn failed_cluster_summary_upserts_leave_sql_untouched_and_the_index_ahead() {
        let (directory, store) = open();
        store.fill_cluster_centroid_index(false).unwrap();
        let summaries: HashMap<String, ClusterSummary> = (0..=400)
            .map(|hot| centroid(&format!("c{hot:04}"), hot))
            .collect();
        deny_cluster_summary_inserts_after(&directory.path().join(DB_FILE), 400);

        assert!(matches!(
            store.cluster_summary_update(&summaries),
            Err(Error::Database(_))
        ));
        assert_eq!(store.db().count_cluster_summaries().unwrap(), 0);
        assert_eq!(live_count(&store, Index::ClusterCentroid), 401);
        assert_eq!(
            store.fill_state(Index::ClusterCentroid).unwrap(),
            FillState::Filled
        );
    }

    #[test]
    fn failed_upserts_keep_vectors_of_rejected_keys() {
        let (directory, store) = open();
        store.fill_cluster_centroid_index(false).unwrap();
        store
            .cluster_summary_update(&HashMap::from([centroid("c1", 1)]))
            .unwrap();
        deny_cluster_summary_inserts_after(&directory.path().join(DB_FILE), 1);
        let malformed = ClusterSummary {
            avg: encode_evector(&[1.0, 2.0]),
            count: 1,
        };

        assert!(matches!(
            store.cluster_summary_update(&HashMap::from([
                ("c1".to_string(), malformed),
                centroid("c2", 2)
            ])),
            Err(Error::Database(_))
        ));
        assert_eq!(store.db().count_cluster_summaries().unwrap(), 1);
        assert!(store.contains(Index::ClusterCentroid, "c1").unwrap());
        assert!(store.contains(Index::ClusterCentroid, "c2").unwrap());
        assert_eq!(
            store.fill_state(Index::ClusterCentroid).unwrap(),
            FillState::Filled
        );
    }

    #[test]
    fn accepted_embeddings_win_over_rejected_duplicates_in_one_batch() {
        let (_directory, store) = open();
        store.fill_clip_index(false).unwrap();
        for accepted_first in [true, false] {
            let mut marker = clips([1]);
            marker[0].embedding = vec![];
            let mut batch = clips([1]);
            if accepted_first {
                batch.extend(marker);
            } else {
                batch.splice(0..0, marker);
            }
            store.put_clip(&batch).unwrap();
            assert!(
                store.contains(Index::Clip, "1").unwrap(),
                "accepted_first: {accepted_first}"
            );
        }
    }

    #[test]
    fn delete_all_clip_and_drop_clusters_leave_filled_empty_indexes() {
        let (_directory, store) = open();
        store.put_clip(&clips([1])).unwrap();
        store
            .db()
            .upsert_cluster_summary_rows(&HashMap::from([centroid("c1", 1)]))
            .unwrap();
        store.delete_all_clip().unwrap();
        store.drop_clusters_and_person_table(false).unwrap();
        for index in [Index::Clip, Index::ClusterCentroid] {
            assert_eq!(store.fill_state(index).unwrap(), FillState::Filled);
            assert_eq!(live_count(&store, index), 0);
        }
        assert_eq!(store.db().count_clip_rows().unwrap(), 0);
        assert_eq!(store.db().count_cluster_summaries().unwrap(), 0);

        store.put_clip(&clips([2])).unwrap();
        store
            .cluster_summary_update(&HashMap::from([centroid("c2", 2)]))
            .unwrap();
        assert_eq!(live_count(&store, Index::Clip), 1);
        assert_eq!(live_count(&store, Index::ClusterCentroid), 1);
        store.delete_all_clip().unwrap();
        store.drop_clusters_and_person_table(true).unwrap();
        for index in [Index::Clip, Index::ClusterCentroid] {
            assert_eq!(store.fill_state(index).unwrap(), FillState::Filled);
            assert_eq!(live_count(&store, index), 0);
        }
        assert_eq!(store.db().count_clip_rows().unwrap(), 0);
        assert_eq!(store.db().count_cluster_summaries().unwrap(), 0);
    }

    #[test]
    fn clear_all_removes_rows_meta_and_index_files() {
        let (directory, store) = open();
        store.fill_clip_index(false).unwrap();
        store.fill_cluster_centroid_index(false).unwrap();
        store.put_clip(&clips([1])).unwrap();
        store
            .cluster_summary_update(&HashMap::from([centroid("c1", 1)]))
            .unwrap();

        store.clear_all().unwrap();
        for index in Index::ALL {
            assert!(!index_path(&directory, index).exists(), "{}", index.name());
        }
        assert_eq!(store.fill_state(Index::Clip).unwrap(), FillState::Stale);
        assert_eq!(
            store.fill_state(Index::ClusterCentroid).unwrap(),
            FillState::Stale
        );
        assert_eq!(meta(&store, "clip.fill"), None);
        assert_eq!(meta(&store, "cluster_centroid.fill"), None);
        assert_eq!(store.db().count_clip_rows().unwrap(), 0);
        assert_eq!(store.db().count_cluster_summaries().unwrap(), 0);
        assert!(!store.contains(Index::Clip, "1").unwrap());
        assert_eq!(live_count(&store, Index::Clip), 0);
        assert_eq!(
            store.fill_clip_index(false).unwrap(),
            empty(FillOutcome::Completed)
        );
        assert_eq!(store.fill_state(Index::Clip).unwrap(), FillState::Filled);
    }

    #[test]
    fn clear_all_rolls_back_when_pet_clear_fails() {
        assert_clear_all_rolls_back("pet_face_vector_id_map");
    }

    #[test]
    fn clear_all_rolls_back_when_metadata_clear_fails() {
        assert_clear_all_rolls_back("ml_store_meta");
    }

    fn assert_clear_all_rolls_back(table: &str) {
        let (directory, store) = open();
        let path = directory.path().join(DB_FILE);
        store.put_clip(&clips([1])).unwrap();
        store
            .cluster_summary_update(&HashMap::from([centroid("c1", 1)]))
            .unwrap();
        store.bulk_insert_faces(&[face(1, 0.0)]).unwrap();
        store.fill_clip_index(false).unwrap();
        store.fill_cluster_centroid_index(false).unwrap();
        store.fill_face_index(false).unwrap();
        store
            .db()
            .put_face_id_cached_for_person_or_cluster("p1", "1_0")
            .unwrap();
        let connection = Connection::open(&path).unwrap();
        connection
            .execute_batch(
                "INSERT INTO pet_faces (file_id, pet_face_id, detection, species, score)
             VALUES (1, 'pet_face', '{}', 1, 0.9);
             INSERT INTO pet_bodies (file_id, pet_body_id, detection, species, score)
             VALUES (1, 'pet_body', '{}', 1, 0.9);
             INSERT INTO pet_face_vector_id_map (pet_face_id) VALUES ('pet_face');
             INSERT INTO pet_body_vector_id_map (pet_body_id) VALUES ('pet_body');
             INSERT INTO text_embeddings_cache (text_query, embedding, ml_version, created_at)
             VALUES ('dog', x'00', 1, 1);",
            )
            .unwrap();
        let pet_rows = || {
            connection
                .query_row(
                    "SELECT (SELECT COUNT(*) FROM pet_faces)
                      + (SELECT COUNT(*) FROM pet_bodies)
                      + (SELECT COUNT(*) FROM pet_face_vector_id_map)
                      + (SELECT COUNT(*) FROM pet_body_vector_id_map)",
                    (),
                    |row| Ok(row.get::<_, i64>(0)?),
                )
                .unwrap()
        };
        connection
            .execute_batch(&format!(
                "CREATE TRIGGER fail_clear BEFORE DELETE ON {table}
             BEGIN SELECT RAISE(ABORT, 'injected clear failure'); END;"
            ))
            .unwrap();

        let error = store.clear_all().unwrap_err();
        assert!(matches!(error, Error::Database(_)));
        assert!(error.to_string().contains("injected clear failure"));
        assert_eq!(store.db().count_clip_rows().unwrap(), 1);
        assert_eq!(store.db().count_cluster_summaries().unwrap(), 1);
        assert_eq!(pet_rows(), 4);
        for index in Index::ALL {
            assert_eq!(store.fill_state(index).unwrap(), FillState::Filled);
            assert_eq!(live_count(&store, index), 1);
        }
        drop(store);

        let reopened = MlStore::open(&path).unwrap();
        assert_eq!(reopened.db().count_clip_rows().unwrap(), 1);
        assert_eq!(reopened.db().count_cluster_summaries().unwrap(), 1);
        assert_eq!(
            reopened.fill_clip_index(false).unwrap().outcome,
            FillOutcome::AlreadyFilled
        );
        assert_eq!(
            reopened.fill_cluster_centroid_index(false).unwrap().outcome,
            FillOutcome::AlreadyFilled
        );
        for (index, key) in [(Index::Clip, "1"), (Index::ClusterCentroid, "c1")] {
            assert_eq!(nearest(&reopened, index, &one_hot(index.dims(), 1)), key);
        }

        connection.execute_batch("DROP TRIGGER fail_clear").unwrap();
        reopened.clear_all().unwrap();
        assert_eq!(reopened.db().count_clip_rows().unwrap(), 0);
        assert_eq!(reopened.db().count_cluster_summaries().unwrap(), 0);
        assert_eq!(pet_rows(), 0);
        let text_cache_rows: i64 = connection
            .query_row("SELECT COUNT(*) FROM text_embeddings_cache", (), |row| {
                Ok(row.get(0)?)
            })
            .unwrap();
        assert_eq!(text_cache_rows, 1);
        assert_eq!(
            reopened
                .db()
                .get_face_id_used_for_person_or_cluster("p1")
                .unwrap()
                .as_deref(),
            Some("1_0")
        );
        drop(reopened);

        let cleared = MlStore::open(&path).unwrap();
        for index in Index::ALL {
            assert_eq!(cleared.fill_state(index).unwrap(), FillState::Stale);
            assert_eq!(live_count(&cleared, index), 0);
        }
    }

    #[test]
    fn index_write_failure_marks_the_index_stale() {
        let (_directory, store) = open_with_unusable_clip_index();
        store.db().set_meta("clip.fill", "filled").unwrap();
        assert!(matches!(store.put_clip(&clips([1])), Err(Error::Index(_))));
        assert_eq!(store.db().count_clip_rows().unwrap(), 1);
        assert!(matches!(
            store.fill_state(Index::Clip),
            Err(Error::Index(_))
        ));
        assert_eq!(meta(&store, "clip.fill"), None);
        store.put_clip(&clips([2])).unwrap();
        assert_eq!(store.db().count_clip_rows().unwrap(), 2);
    }

    #[cfg(unix)]
    #[test]
    fn failed_index_writes_leave_no_vectors_of_rows_deleted_while_stale() {
        let (directory, store) = open();
        let other = open_in(&directory);
        store.fill_clip_index(false).unwrap();
        assert_eq!(other.fill_state(Index::Clip).unwrap(), FillState::Filled);
        degrade_clip_index_through_a_failed_compaction(&directory, &store);
        assert!(other.contains(Index::Clip, "66").unwrap());

        assert!(matches!(
            store.delete_clip(&[66]),
            Err(Error::Index(VecDbError::ReadOnly))
        ));
        store.delete_clip(&[67]).unwrap();
        assert_eq!(store.fill_state(Index::Clip).unwrap(), FillState::Stale);
        assert_eq!(store.db().count_clip_rows().unwrap(), 3);
        let query = one_hot(CLIP_EMBEDDING_DIMENSIONS, 66);
        let params = SearchParams {
            max_distance: Some(0.5),
            exact: true,
            ..SearchParams::default()
        };
        for reader in [&store, &other] {
            assert!(!reader.contains(Index::Clip, "66").unwrap());
            assert!(!reader.contains(Index::Clip, "67").unwrap());
            assert!(
                reader
                    .search(Index::Clip, &query, &params)
                    .unwrap()
                    .is_empty()
            );
            assert_eq!(live_count(reader, Index::Clip), 0);
        }

        let refill = store.fill_clip_index(false).unwrap();
        assert_eq!(
            (refill.outcome, refill.indexed),
            (FillOutcome::Completed, 3)
        );
        assert_eq!(other.fill_state(Index::Clip).unwrap(), FillState::Filled);
        assert_eq!(live_count(&other, Index::Clip), 3);
        assert!(other.contains(Index::Clip, "65").unwrap());
        assert!(!other.contains(Index::Clip, "66").unwrap());
    }

    #[cfg(unix)]
    #[test]
    fn failed_fill_resets_leave_no_vectors_of_rows_deleted_while_stale() {
        let (directory, store) = open();
        store.fill_clip_index(false).unwrap();
        degrade_clip_index_through_a_failed_compaction(&directory, &store);

        assert!(matches!(
            store.fill_clip_index(true),
            Err(Error::Index(VecDbError::ReadOnly))
        ));
        assert_eq!(store.fill_state(Index::Clip).unwrap(), FillState::Stale);
        store.delete_clip(&[66]).unwrap();
        assert!(!store.contains(Index::Clip, "66").unwrap());
        assert_eq!(live_count(&store, Index::Clip), 0);

        let refill = store.fill_clip_index(false).unwrap();
        assert_eq!(
            (refill.outcome, refill.indexed),
            (FillOutcome::Completed, 4)
        );
        assert!(store.contains(Index::Clip, "65").unwrap());
        assert!(!store.contains(Index::Clip, "66").unwrap());
    }

    #[test]
    fn face_writes_keep_a_filled_face_index_in_sync() {
        let (_directory, store) = open();
        store.fill_face_index(false).unwrap();
        let indexed = |face_id: &str| store.contains(Index::Face, face_id).unwrap();

        store
            .put_ml_data(&[MlData {
                file_id: 1,
                faces: Some(vec![named(1, "a"), named(1, "b")]),
                clip: None,
            }])
            .unwrap();
        assert!(indexed("1_a") && indexed("1_b"));

        store
            .put_ml_data(&[MlData {
                file_id: 1,
                faces: Some(vec![
                    named(1, "c"),
                    FaceRow {
                        score: 0.49,
                        ..named(1, "b")
                    },
                ]),
                clip: None,
            }])
            .unwrap();
        assert!(!indexed("1_a") && !indexed("1_b") && indexed("1_c"));

        store
            .bulk_insert_faces(&[
                named(2, "a"),
                FaceRow {
                    score: 0.5,
                    ..named(2, "b")
                },
            ])
            .unwrap();
        assert!(indexed("2_a") && indexed("2_b"));
        store
            .bulk_insert_faces(&[FaceRow {
                score: 0.49,
                ..named(2, "a")
            }])
            .unwrap();
        assert!(!indexed("2_a"));
        assert_eq!(live_count(&store, Index::Face), 2);

        store.delete_face_index_for_files(&[1]).unwrap();
        assert!(!indexed("1_c"));
        assert_eq!(live_count(&store, Index::Face), 1);
        assert_eq!(store.fill_state(Index::Face).unwrap(), FillState::Filled);
    }

    #[test]
    fn deleting_unclustered_faces_keeps_clustered_face_vectors() {
        let (_directory, store) = open();
        store.fill_face_index(false).unwrap();
        store
            .bulk_insert_faces(&[named(1, "a"), named(1, "b"), named(2, "a")])
            .unwrap();
        store
            .update_face_id_to_cluster_id(&HashMap::from([("1_a".to_owned(), "c1".to_owned())]))
            .unwrap();

        let epoch = store.current_cluster_mutation_epoch();
        store
            .delete_unclustered_faces_if_epoch_matches(epoch, &[1])
            .unwrap();
        assert!(store.contains(Index::Face, "1_a").unwrap());
        assert!(!store.contains(Index::Face, "1_b").unwrap());
        assert!(store.contains(Index::Face, "2_a").unwrap());
        assert_eq!(live_count(&store, Index::Face), 2);
    }

    #[test]
    fn face_writes_leave_a_stale_face_index_unopened() {
        let (directory, store) = open();
        store
            .put_ml_data(&[MlData {
                file_id: 1,
                faces: Some(vec![named(1, "a")]),
                clip: None,
            }])
            .unwrap();
        store
            .bulk_insert_faces(&[named(2, "a"), named(3, "a")])
            .unwrap();
        store.delete_face_index_for_files(&[3]).unwrap();
        let epoch = store.current_cluster_mutation_epoch();
        store
            .delete_unclustered_faces_if_epoch_matches(epoch, &[2])
            .unwrap();
        assert!(!index_path(&directory, Index::Face).exists());

        assert_eq!(store.fill_state(Index::Face).unwrap(), FillState::Stale);
        assert_eq!(face_ids(&store, 1), ["1_a"]);
        assert_eq!(store.fill_face_index(false).unwrap().indexed, 1);
        assert!(store.contains(Index::Face, "1_a").unwrap());
    }

    #[test]
    fn dropping_faces_leaves_a_filled_empty_face_index() {
        let (_directory, store) = open();
        store.fill_face_index(false).unwrap();
        store.bulk_insert_faces(&[face(1, 0.0)]).unwrap();

        store.drop_clusters_and_person_table(false).unwrap();
        assert!(store.contains(Index::Face, "1_0").unwrap());

        store.drop_clusters_and_person_table(true).unwrap();
        assert_eq!(store.fill_state(Index::Face).unwrap(), FillState::Filled);
        assert_eq!(live_count(&store, Index::Face), 0);
        store.bulk_insert_faces(&[face(2, 0.0)]).unwrap();
        assert!(store.contains(Index::Face, "2_0").unwrap());
    }

    #[test]
    fn repeated_face_ids_are_indexed_by_their_last_row() {
        let (_directory, store) = open();
        store.fill_face_index(false).unwrap();
        let below_threshold = |face: FaceRow| FaceRow {
            score: 0.49,
            ..face
        };

        store
            .bulk_insert_faces(&[named(1, "a"), below_threshold(named(1, "a"))])
            .unwrap();
        store
            .bulk_insert_faces(&[below_threshold(named(2, "a")), named(2, "a")])
            .unwrap();
        assert!(!store.contains(Index::Face, "1_a").unwrap());
        assert!(store.contains(Index::Face, "2_a").unwrap());

        assert_eq!(store.fill_face_index(true).unwrap().indexed, 1);
        assert!(!store.contains(Index::Face, "1_a").unwrap());
        assert!(store.contains(Index::Face, "2_a").unwrap());
    }

    #[test]
    fn rejected_face_rows_leave_the_face_index_stale() {
        let (directory, store) = open();
        store.fill_face_index(false).unwrap();
        Connection::open(directory.path().join(DB_FILE))
            .unwrap()
            .execute_batch(
                "CREATE TRIGGER deny_face_insert BEFORE INSERT ON faces
                 BEGIN SELECT RAISE(FAIL, 'insert denied'); END;",
            )
            .unwrap();

        assert!(matches!(
            store.bulk_insert_faces(&[named(1, "a")]),
            Err(Error::Database(_))
        ));
        assert_eq!(store.fill_state(Index::Face).unwrap(), FillState::Stale);
        assert_eq!(store.fill_face_index(false).unwrap().indexed, 0);
        assert!(!store.contains(Index::Face, "1_a").unwrap());
    }

    #[cfg(unix)]
    fn degrade_through_a_failed_compaction(
        directory: &tempfile::TempDir,
        index: Index,
        remove_most: impl FnOnce(),
    ) {
        let log = index_path(directory, index);
        std::fs::remove_file(&log).unwrap();
        std::fs::create_dir(&log).unwrap();
        remove_most();
        std::fs::remove_dir(&log).unwrap();
    }

    #[cfg(unix)]
    fn degrade_face_index(directory: &tempfile::TempDir, store: &MlStore) {
        store.fill_face_index(false).unwrap();
        let faces: Vec<FaceRow> = (0..70).map(|file_id| face(file_id, 0.0)).collect();
        store.bulk_insert_faces(&faces).unwrap();
        degrade_through_a_failed_compaction(directory, Index::Face, || {
            store
                .delete_face_index_for_files(&(0..65).collect::<Vec<_>>())
                .unwrap();
        });
    }

    #[cfg(unix)]
    #[test]
    fn face_index_failures_keep_face_and_clip_writes() {
        let (directory, store) = open();
        store.fill_clip_index(false).unwrap();
        degrade_face_index(&directory, &store);

        store
            .put_ml_data(&[MlData {
                file_id: 100,
                faces: Some(vec![named(100, "a")]),
                clip: Some(clip(100)),
            }])
            .unwrap();
        assert_eq!(face_ids(&store, 100), ["100_a"]);
        assert!(store.contains(Index::Clip, "100").unwrap());
        assert_eq!(store.fill_state(Index::Face).unwrap(), FillState::Stale);
    }

    #[cfg(unix)]
    #[test]
    fn face_index_failures_keep_face_deletions() {
        let (directory, store) = open();
        degrade_face_index(&directory, &store);

        store.delete_face_index_for_files(&[66]).unwrap();
        assert!(face_ids(&store, 66).is_empty());
        assert_eq!(store.fill_state(Index::Face).unwrap(), FillState::Stale);
    }

    #[cfg(unix)]
    #[test]
    fn a_failed_centroid_reset_still_resets_the_face_index() {
        let (directory, store) = open();
        store.fill_cluster_centroid_index(false).unwrap();
        store.fill_face_index(false).unwrap();
        store.bulk_insert_faces(&[face(1, 0.0)]).unwrap();
        let centroids: HashMap<String, ClusterSummary> = (0..70)
            .map(|hot| centroid(&format!("c{hot}"), hot))
            .collect();
        store.cluster_summary_update(&centroids).unwrap();
        degrade_through_a_failed_compaction(&directory, Index::ClusterCentroid, || {
            let malformed: HashMap<String, ClusterSummary> = (0..65)
                .map(|hot| {
                    let summary = ClusterSummary {
                        avg: encode_evector(&[1.0, 2.0]),
                        count: 1,
                    };
                    (format!("c{hot}"), summary)
                })
                .collect();
            store.cluster_summary_update(&malformed).unwrap();
        });

        assert!(matches!(
            store.drop_clusters_and_person_table(true),
            Err(Error::Index(_))
        ));
        assert_eq!(
            store.fill_state(Index::ClusterCentroid).unwrap(),
            FillState::Stale
        );
        assert_eq!(store.fill_state(Index::Face).unwrap(), FillState::Filled);
        assert_eq!(live_count(&store, Index::Face), 0);
    }

    #[test]
    fn a_failed_read_after_a_face_deletion_leaves_the_face_index_stale() {
        let (directory, store) = open();
        store.fill_face_index(false).unwrap();
        store.bulk_insert_faces(&[face(1, 0.0)]).unwrap();
        let path = directory.path().join(DB_FILE);

        let deleted = store.delete_faces(&[1], || {
            Connection::open(&path)
                .unwrap()
                .execute_batch("DELETE FROM faces; ALTER TABLE faces RENAME TO renamed_faces;")
                .unwrap();
            Ok(())
        });
        assert!(matches!(deleted, Err(Error::Database(_))));
        assert_eq!(store.fill_state(Index::Face).unwrap(), FillState::Stale);
    }

    #[cfg(unix)]
    #[test]
    fn clear_all_purges_the_face_index_when_an_earlier_purge_fails() {
        let (directory, store) = open();
        store.fill_face_index(false).unwrap();
        store.bulk_insert_faces(&[face(1, 0.0)]).unwrap();
        let clip_index = index_path(&directory, Index::Clip);
        std::fs::create_dir(&clip_index).unwrap();
        std::fs::write(clip_index.join("blocker"), b"").unwrap();

        assert!(store.clear_all().is_err());
        assert!(!index_path(&directory, Index::Face).exists());
    }

    #[test]
    fn mutate_clusters_bumps_epoch_when_write_fails() {
        let (_directory, store) = open();
        let before = store.current_cluster_mutation_epoch();

        let result: crate::ml_store::Result<()> =
            store.mutate_clusters(|| Err(Error::InvalidArgument("write failure".into())));
        assert!(result.is_err());
        assert!(store.current_cluster_mutation_epoch() > before);
    }

    #[test]
    fn put_ml_data_with_faces_invalidates_in_flight_clustering() {
        let (_directory, store) = open();
        store
            .bulk_insert_faces(&[face(1, 0.0), face(2, 0.0)])
            .unwrap();
        let mut run = store
            .start_face_clustering(FaceClusteringRequest {
                file_creation_times: HashMap::from([(1, 1), (2, 2), (3, 3)]),
                rejected_cluster_ids: HashMap::new(),
                distance_threshold: 0.65,
                expected_epoch: None,
            })
            .unwrap();

        store
            .put_ml_data(&[MlData {
                file_id: 3,
                faces: Some(vec![face(3, 0.0)]),
                clip: None,
            }])
            .unwrap();

        assert!(matches!(
            store.cluster_next_bucket(&mut run),
            Err(Error::StaleClusteringRun)
        ));
    }

    #[test]
    fn bulk_insert_faces_invalidates_in_flight_clustering() {
        let (_directory, store) = open();
        store
            .bulk_insert_faces(&[face(1, 0.0), face(2, 0.0)])
            .unwrap();
        let mut run = store
            .start_face_clustering(FaceClusteringRequest {
                file_creation_times: HashMap::from([(1, 1), (2, 2), (3, 3)]),
                rejected_cluster_ids: HashMap::new(),
                distance_threshold: 0.65,
                expected_epoch: None,
            })
            .unwrap();

        store.bulk_insert_faces(&[face(3, 0.0)]).unwrap();

        assert!(matches!(
            store.cluster_next_bucket(&mut run),
            Err(Error::StaleClusteringRun)
        ));
    }

    #[test]
    fn assign_face_clusters_if_epoch_matches_rejects_stale_epoch_without_overwriting() {
        let (_directory, store) = open();
        store
            .bulk_insert_faces(&[face(1, 0.0), face(2, 90.0)])
            .unwrap();
        let mut stale_epoch = store.current_cluster_mutation_epoch();
        let initial_epoch = stale_epoch;

        store
            .force_update_cluster_ids(&HashMap::from([("1_0".to_owned(), "manual".to_owned())]))
            .unwrap();
        store
            .db()
            .upsert_cluster_summary_rows(&HashMap::from([(
                "manual".to_owned(),
                ClusterSummary {
                    avg: encode_evector(&[1.0; 1]),
                    count: 1,
                },
            )]))
            .unwrap();

        let result = store.assign_face_clusters_if_epoch_matches(
            &mut stale_epoch,
            &HashMap::from([
                ("1_0".to_owned(), "stale_cluster".to_owned()),
                ("2_0".to_owned(), "stale_cluster".to_owned()),
            ]),
            &HashMap::from([(
                "manual".to_owned(),
                ClusterSummary {
                    avg: encode_evector(&[0.0; 1]),
                    count: 99,
                },
            )]),
        );

        assert!(matches!(result, Err(Error::StaleClusteringRun)));
        assert_eq!(stale_epoch, initial_epoch);
        assert_eq!(
            store
                .db()
                .get_cluster_id_for_face_id("1_0")
                .unwrap()
                .as_deref(),
            Some("manual")
        );
        assert!(
            store
                .db()
                .get_cluster_id_for_face_id("2_0")
                .unwrap()
                .is_none()
        );
        let manual_summary = store
            .db()
            .get_cluster_to_cluster_summary(&["manual".to_owned()])
            .unwrap();
        assert_eq!(manual_summary["manual"].count, 1);
    }
}
