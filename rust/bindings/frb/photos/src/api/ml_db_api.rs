use std::collections::{HashMap, HashSet};
use std::num::NonZeroUsize;

use ente_core::crypto::Key;
use ente_core::http;
use ente_frb_lib::session::Session;
use ente_photos::discover;
pub use ente_photos::discover::DiscoverQuery;
use ente_photos::ml_carry_over;
use ente_photos::ml_commit;
use ente_photos::ml_data;
use ente_photos::ml_db;
pub use ente_photos::ml_db::{
    ClipEmbedding, FaceRow, FaceWithoutEmbedding, FdStatus, PreviewInfo, VectorPrecision,
};
use ente_photos::ml_store;
pub use ente_photos::ml_store::{
    ClipQuery, ClipSimilarity, FaceDistance, FillOutcome, FillState, Index, MeanSuggestion,
    MedianQuery, MedianSuggestion, PersonFaces, RegroupPolicy, RegroupReason, VectorStorage,
};
use ente_photos::similar_images;
pub use ente_photos::similar_images::{Candidate, Extended, Group};
use flutter_rust_bridge::frb;

use super::ml_indexing_api::MlAnalysis;
use super::vecdb_api::{
    VecDbKeyMatches, VecDbMatch, VecDbStats, to_api_key_matches, to_api_matches, to_api_stats,
};

#[frb]
pub enum MlDbError {
    Downgrade { message: String },
    Index { message: String },
    StaleClusteringRun { message: String },
    Forbidden { message: String },
    Network { message: String },
    Other { message: String },
}

impl From<ml_db::Error> for MlDbError {
    fn from(error: ml_db::Error) -> Self {
        let message = ente_core::error::chain(&error);
        match error {
            ml_db::Error::Downgrade { .. } => Self::Downgrade { message },
            _ => Self::Other { message },
        }
    }
}

impl From<ml_store::Error> for MlDbError {
    fn from(error: ml_store::Error) -> Self {
        match error {
            ml_store::Error::Database(error) => Self::from(error),
            ml_store::Error::Index(_) => Self::Index {
                message: ente_core::error::chain(&error),
            },
            ml_store::Error::StaleClusteringRun => Self::StaleClusteringRun {
                message: ente_core::error::chain(&error),
            },
            other => Self::Other {
                message: ente_core::error::chain(&other),
            },
        }
    }
}

impl From<ml_data::HydrateError> for MlDbError {
    fn from(error: ml_data::HydrateError) -> Self {
        match error {
            ml_data::HydrateError::Store(error) => Self::from(error),
            ml_data::HydrateError::Download(ml_data::Error::Http(
                error @ http::Error::Network(_),
            )) => Self::Network {
                message: ente_core::error::chain(&error),
            },
            ml_data::HydrateError::Download(ml_data::Error::Http(error))
                if error.status_code() == Some(403) =>
            {
                Self::Forbidden {
                    message: ente_core::error::chain(&error),
                }
            }
            ml_data::HydrateError::Download(error) => Self::Other {
                message: ente_core::error::chain(&error),
            },
        }
    }
}

impl From<ml_commit::Error> for MlDbError {
    fn from(error: ml_commit::Error) -> Self {
        match error {
            ml_commit::Error::Store(error) => Self::from(error),
            ml_commit::Error::Data(ml_data::Error::Http(error @ http::Error::Network(_))) => {
                Self::Network {
                    message: ente_core::error::chain(&error),
                }
            }
            other => Self::Other {
                message: ente_core::error::chain(&other),
            },
        }
    }
}

pub struct HydrationRequest {
    pub file_id: i64,
    pub key: Option<Vec<u8>>,
    pub faces: bool,
    pub clip: bool,
}

pub enum Hydration {
    Found {
        stored_faces: bool,
        stored_clip: bool,
        json: Option<Vec<u8>>,
    },
    Absent,
    Unavailable,
    Unreadable {
        message: String,
    },
}

impl From<ml_data::Hydrated> for Hydration {
    fn from(hydrated: ml_data::Hydrated) -> Self {
        match hydrated {
            ml_data::Hydrated::Found {
                stored_faces,
                stored_clip,
                json,
            } => Self::Found {
                stored_faces,
                stored_clip,
                json,
            },
            ml_data::Hydrated::Absent => Self::Absent,
            ml_data::Hydrated::Unavailable => Self::Unavailable,
            ml_data::Hydrated::Unreadable(error) => Self::Unreadable {
                message: ente_core::error::chain(&error),
            },
        }
    }
}

pub struct HydratedFile {
    pub file_id: i64,
    pub hydration: Hydration,
}

pub struct StoredParts {
    pub faces: bool,
    pub clip: bool,
}

pub struct LocalGalleryCoverage {
    pub local_id: i64,
    pub faces: bool,
    pub clip: bool,
}

pub struct CarryOverRequest {
    pub local_id: i64,
    pub file_id: i64,
    pub key: Vec<u8>,
    pub faces: bool,
    pub clip: bool,
    pub remote_json: Option<Vec<u8>>,
}

pub enum CarriedOver {
    Stored { faces: bool, clip: bool },
    Incomplete,
    Unusable { message: String },
    Failed { message: String },
}

impl From<ml_carry_over::Carried> for CarriedOver {
    fn from(carried: ml_carry_over::Carried) -> Self {
        match carried {
            ml_carry_over::Carried::Stored { faces, clip } => Self::Stored { faces, clip },
            ml_carry_over::Carried::Incomplete => Self::Incomplete,
            ml_carry_over::Carried::Unusable(error) => Self::Unusable {
                message: ente_core::error::chain(&error),
            },
            ml_carry_over::Carried::Failed(error) => Self::Failed {
                message: ente_core::error::chain(&error),
            },
        }
    }
}

impl From<&MlAnalysis> for StoredParts {
    fn from(analysis: &MlAnalysis) -> Self {
        Self {
            faces: analysis.indexed.faces.is_some(),
            clip: analysis.indexed.clip.is_some(),
        }
    }
}

#[frb(mirror(FaceRow))]
pub struct _FaceRow {
    pub file_id: i64,
    pub face_id: String,
    pub detection_json: String,
    pub embedding: Vec<f64>,
    pub score: f64,
    pub blur: f64,
    pub is_sideways: bool,
    pub image_height: i64,
    pub image_width: i64,
    pub ml_version: i64,
}

#[frb(mirror(FaceWithoutEmbedding))]
pub struct _FaceWithoutEmbedding {
    pub face_id: String,
    pub file_id: i64,
    pub score: f64,
    pub detection_json: String,
    pub blur: f64,
    pub image_height: i64,
    pub image_width: i64,
}

#[frb(mirror(ClipEmbedding))]
pub struct _ClipEmbedding {
    pub file_id: i64,
    pub embedding: Vec<f64>,
    pub version: i64,
}

#[frb(mirror(MeanSuggestion))]
pub struct _MeanSuggestion {
    pub cluster_id: String,
    pub distance: f64,
    pub person_cluster_id: String,
}

#[frb(mirror(MedianQuery))]
pub struct _MedianQuery {
    pub person_cluster_ids: Vec<String>,
    pub candidate_cluster_ids: Vec<String>,
}

#[frb(mirror(MedianSuggestion))]
pub struct _MedianSuggestion {
    pub cluster_id: String,
    pub distance: f64,
}

#[frb(mirror(PersonFaces))]
pub struct _PersonFaces {
    pub person_id: String,
    pub face_ids: Vec<String>,
}

#[frb(mirror(ClipQuery))]
pub struct _ClipQuery {
    pub embedding: Vec<f32>,
    pub minimum_similarity: f64,
}

#[frb(mirror(Candidate))]
pub struct _Candidate {
    pub file_id: i64,
    pub created_at_micros: i64,
}

#[frb(mirror(Group))]
pub struct _Group {
    pub file_ids: Vec<i64>,
    pub furthest_distance: f64,
}

#[frb(mirror(Extended))]
pub struct _Extended {
    pub groups: Vec<Group>,
    pub regrouped: bool,
}

#[frb(mirror(ClipSimilarity))]
pub struct _ClipSimilarity {
    pub file_id: i64,
    pub similarity: f64,
}

#[frb(mirror(DiscoverQuery))]
pub struct _DiscoverQuery {
    pub query: String,
    pub minimum_similarity: f64,
}

#[frb(mirror(FaceDistance))]
pub struct _FaceDistance {
    pub face_id: String,
    pub distance: f64,
}

#[frb(mirror(FdStatus))]
pub struct _FdStatus {
    pub file_id: i64,
    pub user_id: i64,
    pub data_type: String,
    pub size: i64,
    pub object_id: Option<String>,
    pub object_nonce: Option<String>,
    pub updated_at: i64,
}

#[frb(mirror(PreviewInfo))]
pub struct _PreviewInfo {
    pub object_id: String,
    pub object_size: i64,
}

#[frb(mirror(Index))]
pub enum _Index {
    Clip,
    ClusterCentroid,
    Face,
}

#[frb(mirror(VectorPrecision))]
pub enum _VectorPrecision {
    Int8,
    Float32,
}

#[frb(mirror(FillState))]
pub enum _FillState {
    Filled,
    Filling,
    Stale,
}

#[frb(mirror(VectorStorage))]
pub enum _VectorStorage {
    Rewriting,
    AwaitingCompaction,
    CompactionFailed { failed_at: u64 },
    Compacted,
}

#[frb(mirror(RegroupPolicy))]
pub enum _RegroupPolicy {
    Never,
    WhenDue,
    Now,
}

#[frb(mirror(RegroupReason))]
pub enum _RegroupReason {
    FirstRun,
    Requested,
    BacklogDone,
    Growth,
    Age,
}

#[frb(mirror(FillOutcome))]
pub enum _FillOutcome {
    Completed,
    AlreadyFilled,
    Superseded,
}

pub struct FillReport {
    pub outcome: FillOutcome,
    pub rows: u32,
    pub indexed: u32,
    pub skipped: u32,
    pub resumed: bool,
}

impl From<ml_store::FillReport> for FillReport {
    fn from(report: ml_store::FillReport) -> Self {
        Self {
            outcome: report.outcome,
            rows: report.rows as u32,
            indexed: report.indexed as u32,
            skipped: report.skipped as u32,
            resumed: report.resumed,
        }
    }
}

pub struct VectorRewrite {
    pub rewritten: u32,
    pub done: bool,
}

impl From<ml_store::VectorRewrite> for VectorRewrite {
    fn from(rewrite: ml_store::VectorRewrite) -> Self {
        Self {
            rewritten: rewrite.rewritten as u32,
            done: rewrite.done,
        }
    }
}

pub struct FaceClusteringPlan {
    pub faces: u32,
    pub unclustered_faces: u32,
    pub missing_files: u32,
    pub invalid_faces: u32,
}

impl From<ml_store::FaceClusteringPlan> for FaceClusteringPlan {
    fn from(plan: ml_store::FaceClusteringPlan) -> Self {
        Self {
            faces: plan.faces as u32,
            unclustered_faces: plan.unclustered_faces as u32,
            missing_files: plan.missing_files as u32,
            invalid_faces: plan.invalid_faces as u32,
        }
    }
}

pub struct ClusteredBucket {
    pub clustered_faces: u32,
    pub processed_faces: u32,
}

impl From<ml_store::ClusteredBucket> for ClusteredBucket {
    fn from(bucket: ml_store::ClusteredBucket) -> Self {
        Self {
            clustered_faces: bucket.clustered_faces as u32,
            processed_faces: bucket.processed_faces as u32,
        }
    }
}

pub struct ClusteringPreview {
    pub faces: u32,
    pub person_of_face: HashMap<String, String>,
    pub graph_build_ms: u32,
    pub linear: PreviewClusters,
    pub graph: PreviewClusters,
}

impl From<ml_store::ClusteringPreview> for ClusteringPreview {
    fn from(preview: ml_store::ClusteringPreview) -> Self {
        Self {
            faces: preview.faces as u32,
            person_of_face: preview.person_of_face,
            graph_build_ms: preview.graph_build.as_millis() as u32,
            linear: preview.linear.into(),
            graph: preview.graph.into(),
        }
    }
}

pub struct PreviewClusters {
    pub clusters: Vec<Vec<String>>,
    pub elapsed_ms: u32,
}

impl From<ml_store::PreviewClusters> for PreviewClusters {
    fn from(clusters: ml_store::PreviewClusters) -> Self {
        Self {
            clusters: clusters.clusters,
            elapsed_ms: clusters.elapsed.as_millis() as u32,
        }
    }
}

pub enum GraphClustering {
    Deferred,
    UpToDate,
    Updated {
        new_faces: u32,
        joined_existing: u32,
        new_groups: u32,
        lone_faces: u32,
        person_joins: u32,
        person_join_faces: u32,
        elapsed_ms: u32,
    },
    Regrouped {
        reason: RegroupReason,
        faces: u32,
        groups: u32,
        lone_faces: u32,
        kept_ids: u32,
        moved_faces: u32,
        person_joins: u32,
        person_join_faces: u32,
        graph_build_ms: u32,
        elapsed_ms: u32,
    },
}

impl From<ml_store::GraphClustering> for GraphClustering {
    fn from(clustering: ml_store::GraphClustering) -> Self {
        match clustering {
            ml_store::GraphClustering::Deferred => Self::Deferred,
            ml_store::GraphClustering::UpToDate => Self::UpToDate,
            ml_store::GraphClustering::Updated(update) => Self::Updated {
                new_faces: update.new_faces as u32,
                joined_existing: update.joined_existing as u32,
                new_groups: update.new_groups as u32,
                lone_faces: update.lone_faces as u32,
                person_joins: update.person_joins as u32,
                person_join_faces: update.person_join_faces as u32,
                elapsed_ms: update.elapsed.as_millis() as u32,
            },
            ml_store::GraphClustering::Regrouped(regroup) => Self::Regrouped {
                reason: regroup.reason,
                faces: regroup.faces as u32,
                groups: regroup.groups as u32,
                lone_faces: regroup.lone_faces as u32,
                kept_ids: regroup.kept_ids as u32,
                moved_faces: regroup.moved_faces as u32,
                person_joins: regroup.person_joins as u32,
                person_join_faces: regroup.person_join_faces as u32,
                graph_build_ms: regroup.graph_build.as_millis() as u32,
                elapsed_ms: regroup.elapsed.as_millis() as u32,
            },
        }
    }
}

#[frb(opaque)]
pub struct FaceClusteringRun {
    inner: ml_store::FaceClusteringRun,
}

impl FaceClusteringRun {
    #[frb(sync)]
    pub fn plan(&self) -> FaceClusteringPlan {
        self.inner.plan().into()
    }
}

fn search_params(
    limit: Option<u32>,
    max_distance: Option<f32>,
    exact: bool,
    allowed_keys: Option<Vec<String>>,
) -> ml_store::SearchParams {
    ml_store::SearchParams {
        limit: limit.map(|value| value as usize),
        max_distance,
        exact,
        allowed_keys,
    }
}

#[frb(opaque)]
pub struct MlStore {
    pub(crate) inner: ml_store::MlStore,
}

impl MlStore {
    pub fn open(path: String, precision: VectorPrecision) -> Result<MlStore, MlDbError> {
        Ok(Self {
            inner: ml_store::MlStore::open_with_precision(path, precision)?,
        })
    }

    pub fn rewrite_vectors(&self, max_rows: u32) -> Result<VectorRewrite, MlDbError> {
        let max_rows = NonZeroUsize::new(max_rows as usize).unwrap_or(NonZeroUsize::MIN);
        Ok(self.inner.rewrite_vectors(max_rows)?.into())
    }

    pub fn compact_rewritten_vectors(&self) -> Result<bool, MlDbError> {
        Ok(self.inner.compact_rewritten_vectors()?)
    }

    pub fn vector_storage(&self) -> Result<VectorStorage, MlDbError> {
        Ok(self.inner.vector_storage()?)
    }

    pub fn release(&self) -> Result<(), MlDbError> {
        Ok(self.inner.release()?)
    }

    pub fn build_pending_graphs(&self, max_vectors: u32) -> Result<u32, MlDbError> {
        Ok(self.inner.build_pending_graphs(max_vectors as usize)? as u32)
    }

    pub fn fill_state(&self, index: Index) -> Result<FillState, MlDbError> {
        Ok(self.inner.fill_state(index)?)
    }

    pub fn fill_clip_index(&self, force: bool) -> Result<FillReport, MlDbError> {
        Ok(self.inner.fill_clip_index(force)?.into())
    }

    pub fn fill_cluster_centroid_index(&self, force: bool) -> Result<FillReport, MlDbError> {
        Ok(self.inner.fill_cluster_centroid_index(force)?.into())
    }

    pub fn fill_face_index(&self, force: bool) -> Result<FillReport, MlDbError> {
        Ok(self.inner.fill_face_index(force)?.into())
    }

    pub fn put_clip(&self, embeddings: Vec<ClipEmbedding>) -> Result<(), MlDbError> {
        Ok(self.inner.put_clip(&embeddings)?)
    }

    pub async fn hydrate(
        &self,
        session: &Session,
        files: Vec<HydrationRequest>,
    ) -> Result<Vec<HydratedFile>, MlDbError> {
        let keys = files
            .iter()
            .map(|file| file.key.as_deref().map(Key::try_from_slice).transpose())
            .collect::<Result<Vec<_>, _>>()
            .map_err(|error| MlDbError::Other {
                message: ente_core::error::chain(&error),
            })?;
        let wanted: Vec<ml_data::Wanted> = files
            .iter()
            .zip(&keys)
            .map(|(file, key)| ml_data::Wanted {
                file_id: file.file_id,
                key: key.as_ref(),
                faces: file.faces,
                clip: file.clip,
            })
            .collect();
        Ok(ml_data::hydrate(session.as_ref(), &self.inner, &wanted)
            .await?
            .into_iter()
            .map(|(file_id, hydrated)| HydratedFile {
                file_id,
                hydration: hydrated.into(),
            })
            .collect())
    }

    pub async fn commit_analysis(
        &self,
        session: &Session,
        analysis: &MlAnalysis,
        key: Vec<u8>,
        remote_json: Option<Vec<u8>>,
        client: String,
        flags: i64,
    ) -> Result<StoredParts, MlDbError> {
        let key = Key::try_from_slice(&key).map_err(|error| MlDbError::Other {
            message: ente_core::error::chain(&error),
        })?;
        let upload = ml_commit::Upload {
            key: &key,
            existing: remote_json.as_deref(),
            client: &client,
            flags,
        };
        ml_commit::commit(session.as_ref(), &self.inner, &analysis.indexed, &upload).await?;
        Ok(analysis.into())
    }

    pub fn store_analysis(&self, analysis: &MlAnalysis) -> Result<StoredParts, MlDbError> {
        ml_commit::store_locally(&self.inner, &analysis.indexed)?;
        Ok(analysis.into())
    }

    pub fn local_gallery_coverage(
        &self,
        local_ids: Vec<i64>,
    ) -> Result<Vec<LocalGalleryCoverage>, MlDbError> {
        Ok(ml_carry_over::coverage(&self.inner, &local_ids)?
            .into_iter()
            .map(|covered| LocalGalleryCoverage {
                local_id: covered.local_id,
                faces: covered.faces,
                clip: covered.clip,
            })
            .collect())
    }

    pub async fn carry_over_local_gallery(
        &self,
        session: &Session,
        local_gallery: &MlStore,
        file: CarryOverRequest,
        client: String,
    ) -> Result<CarriedOver, MlDbError> {
        let key = Key::try_from_slice(&file.key).map_err(|error| MlDbError::Other {
            message: ente_core::error::chain(&error),
        })?;
        let request = ml_carry_over::CarryOver {
            local_id: file.local_id,
            file_id: file.file_id,
            key: &key,
            faces: file.faces,
            clip: file.clip,
            existing: file.remote_json.as_deref(),
        };
        Ok(ml_carry_over::carry_over(
            session.as_ref(),
            &self.inner,
            &local_gallery.inner,
            &request,
            &client,
        )
        .await?
        .into())
    }

    pub fn delete_clip(&self, file_ids: Vec<i64>) -> Result<(), MlDbError> {
        Ok(self.inner.delete_clip(&file_ids)?)
    }

    pub fn delete_all_clip(&self) -> Result<(), MlDbError> {
        Ok(self.inner.delete_all_clip()?)
    }

    pub fn delete_cluster_summary(&self, cluster_id: String) -> Result<(), MlDbError> {
        Ok(self.inner.delete_cluster_summary(&cluster_id)?)
    }

    pub fn drop_clusters_and_person_table(&self, faces: bool) -> Result<(), MlDbError> {
        Ok(self.inner.drop_clusters_and_person_table(faces)?)
    }

    pub fn cluster_mutation_epoch(&self) -> Result<u64, MlDbError> {
        Ok(self.inner.current_cluster_mutation_epoch())
    }

    pub fn start_face_clustering(
        &self,
        file_creation_times: HashMap<i64, i64>,
        rejected_cluster_ids: HashMap<String, Vec<String>>,
        distance_threshold: f64,
        expected_epoch: Option<u64>,
    ) -> Result<FaceClusteringRun, MlDbError> {
        let request = ml_store::FaceClusteringRequest {
            file_creation_times,
            rejected_cluster_ids: rejected_cluster_ids
                .into_iter()
                .map(|(face_id, cluster_ids)| (face_id, cluster_ids.into_iter().collect()))
                .collect(),
            distance_threshold,
            expected_epoch,
        };
        Ok(FaceClusteringRun {
            inner: self.inner.start_face_clustering(request)?,
        })
    }

    pub fn cluster_next_bucket(
        &self,
        run: &mut FaceClusteringRun,
    ) -> Result<Option<ClusteredBucket>, MlDbError> {
        Ok(self
            .inner
            .cluster_next_bucket(&mut run.inner)?
            .map(Into::into))
    }

    pub fn cluster_faces_by_graph(
        &self,
        file_ids: Vec<i64>,
        regroup: RegroupPolicy,
        caught_up: Option<bool>,
        expected_epoch: Option<u64>,
        rejected_faces: HashMap<String, Vec<String>>,
    ) -> Result<GraphClustering, MlDbError> {
        let request = ml_store::GraphClusteringRequest {
            file_ids: file_ids.into_iter().collect(),
            regroup,
            caught_up,
            expected_epoch,
            rejected_faces,
        };
        Ok(self.inner.cluster_faces_by_graph(&request)?.into())
    }

    pub fn preview_face_clustering(
        &self,
        file_creation_times: HashMap<i64, i64>,
        keep_persons: bool,
        distance_threshold: f64,
    ) -> Result<ClusteringPreview, MlDbError> {
        let request = ml_store::ClusteringPreviewRequest {
            file_creation_times,
            keep_persons,
            distance_threshold,
        };
        Ok(self.inner.preview_face_clustering(&request)?.into())
    }

    pub fn recluster_faces(
        &self,
        face_ids: Vec<String>,
        file_creation_times: HashMap<i64, i64>,
        distance_threshold: f64,
    ) -> Result<HashMap<String, String>, MlDbError> {
        Ok(self
            .inner
            .recluster_faces(&face_ids, &file_creation_times, distance_threshold)?)
    }

    pub fn refresh_cluster_averages(
        &self,
        cluster_face_counts: HashMap<String, i64>,
        ignored_cluster_ids: Vec<String>,
        min_cluster_size: i64,
    ) -> Result<HashSet<String>, MlDbError> {
        let ignored_cluster_ids = ignored_cluster_ids.into_iter().collect();
        Ok(self.inner.refresh_cluster_averages(
            &cluster_face_counts,
            &ignored_cluster_ids,
            min_cluster_size,
        )?)
    }

    pub fn search_cluster_centroids(
        &self,
        cluster_ids: Vec<String>,
        allowed_cluster_ids: Vec<String>,
        limit: u32,
        max_distance: f32,
    ) -> Result<Vec<Vec<VecDbMatch>>, MlDbError> {
        Ok(self
            .inner
            .search_cluster_centroids(
                &cluster_ids,
                allowed_cluster_ids,
                limit as usize,
                max_distance,
            )?
            .into_iter()
            .map(to_api_matches)
            .collect())
    }

    pub fn suggest_clusters_by_mean(
        &self,
        person_cluster_ids: Vec<String>,
        candidate_cluster_ids: Vec<String>,
        max_distance: f64,
        ignored_by_person_cluster: HashMap<String, Vec<String>>,
    ) -> Result<Vec<MeanSuggestion>, MlDbError> {
        let ignored_by_person_cluster = ignored_by_person_cluster
            .into_iter()
            .map(|(person_cluster_id, cluster_ids)| {
                (person_cluster_id, cluster_ids.into_iter().collect())
            })
            .collect();
        Ok(self.inner.suggest_clusters_by_mean(
            &person_cluster_ids,
            &candidate_cluster_ids,
            max_distance,
            &ignored_by_person_cluster,
        )?)
    }

    pub fn suggest_clusters_by_median(
        &self,
        queries: Vec<MedianQuery>,
        sample_size: u32,
        max_distance: f64,
        good_distance: f64,
    ) -> Result<Vec<Vec<MedianSuggestion>>, MlDbError> {
        Ok(self.inner.suggest_clusters_by_median(
            &queries,
            sample_size as usize,
            max_distance,
            good_distance,
        )?)
    }

    pub fn distances_to_person_averages(
        &self,
        requests: Vec<PersonFaces>,
    ) -> Result<Vec<Option<Vec<FaceDistance>>>, MlDbError> {
        Ok(self.inner.distances_to_person_averages(&requests)?)
    }

    pub fn max_similarities_to_persons(
        &self,
        cluster_id: String,
        person_ids: Vec<String>,
    ) -> Result<HashMap<String, f64>, MlDbError> {
        Ok(self
            .inner
            .max_similarities_to_persons(&cluster_id, &person_ids.into_iter().collect())?)
    }

    pub fn scan_clip_similarities(
        &self,
        queries: Vec<ClipQuery>,
    ) -> Result<Vec<Vec<ClipSimilarity>>, MlDbError> {
        Ok(self.inner.scan_clip_similarities(&queries)?)
    }

    pub fn discover_matches(
        &self,
        queries: Vec<DiscoverQuery>,
    ) -> Result<Vec<Vec<i64>>, MlDbError> {
        Ok(discover::matches(&self.inner, &queries)?)
    }

    pub fn clear_all(&self) -> Result<(), MlDbError> {
        Ok(self.inner.clear_all()?)
    }

    pub fn search(
        &self,
        index: Index,
        query: Vec<f32>,
        limit: Option<u32>,
        max_distance: Option<f32>,
        exact: bool,
        allowed_keys: Option<Vec<String>>,
    ) -> Result<Vec<VecDbMatch>, MlDbError> {
        let params = search_params(limit, max_distance, exact, allowed_keys);
        Ok(to_api_matches(self.inner.search(index, &query, &params)?))
    }

    pub fn bulk_search_stored(
        &self,
        index: Index,
        keys: Vec<String>,
        count: u32,
        max_distance: Option<f32>,
        exact: bool,
        restrict_to_input: bool,
    ) -> Result<Vec<VecDbKeyMatches>, MlDbError> {
        Ok(self
            .inner
            .bulk_search_stored(
                index,
                &keys,
                count as usize,
                max_distance,
                exact,
                restrict_to_input,
            )?
            .into_iter()
            .map(to_api_key_matches)
            .collect())
    }

    pub fn stats(&self, index: Index) -> Result<VecDbStats, MlDbError> {
        Ok(to_api_stats(self.inner.stats(index)?))
    }

    pub fn similar_groups(
        &self,
        candidates: Vec<Candidate>,
        max_distance: f64,
        exact: bool,
    ) -> Result<Vec<Group>, MlDbError> {
        Ok(similar_images::library_groups(
            &self.inner,
            &candidates,
            max_distance,
            exact,
        )?)
    }

    pub fn extend_similar_groups(
        &self,
        candidates: Vec<Candidate>,
        groups: Vec<Group>,
        checked_file_ids: Vec<i64>,
        max_distance: f64,
        exact: bool,
    ) -> Result<Extended, MlDbError> {
        Ok(similar_images::extend_library_groups(
            &self.inner,
            &candidates,
            groups,
            &checked_file_ids.into_iter().collect(),
            max_distance,
            exact,
        )?)
    }

    pub fn bulk_insert_faces(&self, faces: Vec<FaceRow>) -> Result<(), MlDbError> {
        Ok(self.inner.bulk_insert_faces(&faces)?)
    }

    pub fn face_indexed_file_ids(
        &self,
        minimum_ml_version: i64,
    ) -> Result<HashMap<i64, i64>, MlDbError> {
        Ok(self.inner.db().face_indexed_file_ids(minimum_ml_version)?)
    }

    pub fn get_cover_face_for_person(
        &self,
        recent_file_id: i64,
        person_id: Option<String>,
        avatar_face_id: Option<String>,
        cluster_id: Option<String>,
    ) -> Result<Option<FaceWithoutEmbedding>, MlDbError> {
        Ok(self.inner.db().get_cover_face_for_person(
            recent_file_id,
            person_id.as_deref(),
            avatar_face_id.as_deref(),
            cluster_id.as_deref(),
        )?)
    }

    pub fn get_faces_for_given_file_id(
        &self,
        file_upload_id: i64,
    ) -> Result<Vec<FaceWithoutEmbedding>, MlDbError> {
        Ok(self
            .inner
            .db()
            .get_faces_for_given_file_id(file_upload_id)?)
    }

    pub fn get_errored_file_ids(&self) -> Result<Vec<i64>, MlDbError> {
        Ok(self
            .inner
            .db()
            .get_errored_file_ids()?
            .into_iter()
            .collect())
    }

    pub fn prune_resolved_face_error_results(&self, file_ids: Vec<i64>) -> Result<(), MlDbError> {
        Ok(self.inner.prune_resolved_face_error_results(&file_ids)?)
    }

    pub fn get_file_ids_with_error_results(
        &self,
        file_ids: Vec<i64>,
    ) -> Result<Vec<i64>, MlDbError> {
        Ok(self
            .inner
            .db()
            .get_file_ids_with_error_results(&file_ids)?
            .into_iter()
            .collect())
    }

    pub fn delete_face_index_for_files(&self, file_ids: Vec<i64>) -> Result<(), MlDbError> {
        Ok(self.inner.delete_face_index_for_files(&file_ids)?)
    }

    pub fn get_unclustered_face_count(&self) -> Result<i64, MlDbError> {
        Ok(self.inner.db().get_unclustered_face_count()?)
    }

    pub fn get_all_file_ids_of_face_ids_not_in_any_cluster(&self) -> Result<Vec<i64>, MlDbError> {
        Ok(self
            .inner
            .db()
            .get_all_file_ids_of_face_ids_not_in_any_cluster()?
            .into_iter()
            .collect())
    }

    pub fn get_all_files_associated_with_all_clusters(
        &self,
        except_clusters: Option<Vec<String>>,
    ) -> Result<Vec<i64>, MlDbError> {
        Ok(self
            .inner
            .db()
            .get_all_files_associated_with_all_clusters(except_clusters.as_deref())?
            .into_iter()
            .collect())
    }

    pub fn get_fully_indexed_file_ids(&self, include_pets: bool) -> Result<Vec<i64>, MlDbError> {
        Ok(self
            .inner
            .db()
            .get_fully_indexed_file_ids(include_pets)?
            .into_iter()
            .collect())
    }

    pub fn update_face_id_to_cluster_id(
        &self,
        face_id_to_cluster_id: HashMap<String, String>,
    ) -> Result<(), MlDbError> {
        Ok(self
            .inner
            .update_face_id_to_cluster_id(&face_id_to_cluster_id)?)
    }

    pub fn cluster_id_to_face_count(&self) -> Result<HashMap<String, i64>, MlDbError> {
        Ok(self.inner.db().cluster_id_to_face_count()?)
    }

    pub fn get_bad_face_singleton_cluster_ids(&self) -> Result<HashSet<String>, MlDbError> {
        Ok(self.inner.db().get_bad_face_singleton_cluster_ids()?)
    }

    pub fn get_cluster_to_face_ids(
        &self,
        cluster_ids: HashSet<String>,
    ) -> Result<HashMap<String, Vec<String>>, MlDbError> {
        Ok(self.inner.db().get_cluster_to_face_ids(&cluster_ids)?)
    }

    pub fn get_cluster_id_for_face_id(&self, face_id: String) -> Result<Option<String>, MlDbError> {
        Ok(self.inner.db().get_cluster_id_for_face_id(&face_id)?)
    }

    pub fn get_face_ids_for_cluster(&self, cluster_id: String) -> Result<Vec<String>, MlDbError> {
        Ok(self.inner.db().get_face_ids_for_cluster(&cluster_id)?)
    }

    pub fn get_face_ids_for_cluster_ordered_by_score(
        &self,
        cluster_id: String,
        limit: i64,
    ) -> Result<Vec<String>, MlDbError> {
        Ok(self
            .inner
            .db()
            .get_face_ids_for_cluster_ordered_by_score(&cluster_id, limit)?)
    }

    pub fn get_face_ids_to_cluster_ids(
        &self,
        face_ids: Vec<String>,
    ) -> Result<HashMap<String, Option<String>>, MlDbError> {
        Ok(self.inner.db().get_face_ids_to_cluster_ids(&face_ids)?)
    }

    pub fn get_file_id_to_cluster_ids(&self) -> Result<HashMap<i64, HashSet<String>>, MlDbError> {
        Ok(self.inner.db().get_file_id_to_cluster_ids()?)
    }

    pub fn force_update_cluster_ids(
        &self,
        face_id_to_cluster_id: HashMap<String, String>,
    ) -> Result<(), MlDbError> {
        Ok(self
            .inner
            .force_update_cluster_ids(&face_id_to_cluster_id)?)
    }

    pub fn remove_face_id_to_cluster_id(
        &self,
        face_id_to_cluster_id: HashMap<String, String>,
    ) -> Result<(), MlDbError> {
        Ok(self
            .inner
            .remove_face_id_to_cluster_id(&face_id_to_cluster_id)?)
    }

    pub fn get_file_id_to_cluster_id_set_for_cluster(
        &self,
        cluster_ids: HashSet<String>,
    ) -> Result<HashMap<i64, HashSet<String>>, MlDbError> {
        Ok(self
            .inner
            .db()
            .get_file_id_to_cluster_id_set_for_cluster(&cluster_ids)?)
    }

    pub fn get_file_ids_of_cluster_id(&self, cluster_id: String) -> Result<Vec<i64>, MlDbError> {
        Ok(self.inner.db().get_file_ids_of_cluster_id(&cluster_id)?)
    }

    pub fn get_clusters_for_memory_lane(
        &self,
        assigned: HashSet<String>,
    ) -> Result<HashSet<String>, MlDbError> {
        Ok(self.inner.db().get_clusters_for_memory_lane(&assigned)?)
    }

    pub fn get_clusters_with_three_or_more_not_person_feedback(
        &self,
    ) -> Result<HashSet<String>, MlDbError> {
        Ok(self
            .inner
            .db()
            .get_clusters_with_three_or_more_not_person_feedback()?)
    }

    pub fn get_person_ignored_clusters(
        &self,
        person_id: String,
    ) -> Result<HashSet<String>, MlDbError> {
        Ok(self.inner.db().get_person_ignored_clusters(&person_id)?)
    }

    pub fn get_person_to_rejected_suggestions(
        &self,
    ) -> Result<HashMap<String, HashSet<String>>, MlDbError> {
        Ok(self.inner.db().get_person_to_rejected_suggestions()?)
    }

    pub fn get_person_cluster_ids(&self, person_id: String) -> Result<HashSet<String>, MlDbError> {
        Ok(self.inner.db().get_person_cluster_ids(&person_id)?)
    }

    pub fn get_persons_cluster_ids(
        &self,
        person_ids: Vec<String>,
    ) -> Result<HashSet<String>, MlDbError> {
        Ok(self.inner.db().get_persons_cluster_ids(&person_ids)?)
    }

    pub fn get_person_to_cluster_id_to_face_ids(
        &self,
    ) -> Result<HashMap<String, HashMap<String, HashSet<String>>>, MlDbError> {
        Ok(self.inner.db().get_person_to_cluster_id_to_face_ids()?)
    }

    pub fn get_person_to_cluster_ids(&self) -> Result<HashMap<String, HashSet<String>>, MlDbError> {
        Ok(self.inner.db().get_person_to_cluster_ids()?)
    }

    pub fn get_face_ids_for_person(&self, person_id: String) -> Result<HashSet<String>, MlDbError> {
        Ok(self.inner.db().get_face_ids_for_person(&person_id)?)
    }

    pub fn get_face_ids_for_person_ordered_by_score(
        &self,
        person_id: String,
        limit: i64,
    ) -> Result<Vec<String>, MlDbError> {
        Ok(self
            .inner
            .db()
            .get_face_ids_for_person_ordered_by_score(&person_id, limit)?)
    }

    pub fn remove_person(&self, person_id: String) -> Result<(), MlDbError> {
        Ok(self.inner.remove_person(&person_id)?)
    }

    pub fn ungroup_person(&self, person_id: String) -> Result<(), MlDbError> {
        Ok(self.inner.ungroup_person(&person_id)?)
    }

    pub fn assign_cluster_to_person(
        &self,
        person_id: String,
        cluster_id: String,
    ) -> Result<(), MlDbError> {
        Ok(self
            .inner
            .assign_cluster_to_person(&person_id, &cluster_id)?)
    }

    pub fn bulk_assign_cluster_to_person_id(
        &self,
        cluster_to_person_id: HashMap<String, String>,
    ) -> Result<(), MlDbError> {
        Ok(self
            .inner
            .bulk_assign_cluster_to_person_id(&cluster_to_person_id)?)
    }

    pub fn capture_not_person_feedback(
        &self,
        person_id: String,
        cluster_id: String,
    ) -> Result<(), MlDbError> {
        Ok(self
            .inner
            .capture_not_person_feedback(&person_id, &cluster_id)?)
    }

    pub fn bulk_capture_not_person_feedback(
        &self,
        cluster_to_person_id: HashMap<String, String>,
    ) -> Result<(), MlDbError> {
        Ok(self
            .inner
            .bulk_capture_not_person_feedback(&cluster_to_person_id)?)
    }

    pub fn remove_not_person_feedback(
        &self,
        person_id: String,
        cluster_id: String,
    ) -> Result<(), MlDbError> {
        Ok(self
            .inner
            .remove_not_person_feedback(&person_id, &cluster_id)?)
    }

    pub fn remove_cluster_to_person(
        &self,
        person_id: String,
        cluster_id: String,
    ) -> Result<(), MlDbError> {
        Ok(self
            .inner
            .remove_cluster_to_person(&person_id, &cluster_id)?)
    }

    pub fn get_file_id_to_cluster_id_set(
        &self,
        person_id: String,
    ) -> Result<HashMap<i64, HashSet<String>>, MlDbError> {
        Ok(self.inner.db().get_file_id_to_cluster_id_set(&person_id)?)
    }

    pub fn get_cluster_id_to_person_id(&self) -> Result<HashMap<String, String>, MlDbError> {
        Ok(self.inner.db().get_cluster_id_to_person_id()?)
    }

    pub fn drop_faces_feedback_tables(&self) -> Result<(), MlDbError> {
        Ok(self.inner.drop_faces_feedback_tables()?)
    }

    pub fn get_file_ids_of_person_id(&self, person_id: String) -> Result<Vec<i64>, MlDbError> {
        Ok(self.inner.db().get_file_ids_of_person_id(&person_id)?)
    }

    pub fn clip_indexed_file_with_version(&self) -> Result<HashMap<i64, i64>, MlDbError> {
        Ok(self.inner.db().clip_indexed_file_with_version()?)
    }

    pub fn get_clip_indexed_file_count(&self, minimum_ml_version: i64) -> Result<i64, MlDbError> {
        Ok(self
            .inner
            .db()
            .get_clip_indexed_file_count(minimum_ml_version)?)
    }

    pub fn pet_indexed_file_ids(
        &self,
        minimum_ml_version: i64,
    ) -> Result<HashMap<i64, i64>, MlDbError> {
        Ok(self.inner.db().pet_indexed_file_ids(minimum_ml_version)?)
    }

    pub fn put_face_id_cached_for_person_or_cluster(
        &self,
        person_or_cluster_id: String,
        face_id: String,
    ) -> Result<(), MlDbError> {
        Ok(self
            .inner
            .put_face_id_cached_for_person_or_cluster(&person_or_cluster_id, &face_id)?)
    }

    pub fn get_face_id_used_for_person_or_cluster(
        &self,
        person_or_cluster_id: String,
    ) -> Result<Option<String>, MlDbError> {
        Ok(self
            .inner
            .db()
            .get_face_id_used_for_person_or_cluster(&person_or_cluster_id)?)
    }

    pub fn remove_face_id_cached_for_person_or_cluster(
        &self,
        person_or_cluster_id: String,
    ) -> Result<(), MlDbError> {
        Ok(self
            .inner
            .remove_face_id_cached_for_person_or_cluster(&person_or_cluster_id)?)
    }

    pub fn put_fd_status(&self, fd_status_list: Vec<FdStatus>) -> Result<(), MlDbError> {
        Ok(self.inner.put_fd_status(&fd_status_list)?)
    }

    pub fn get_file_ids_vid_preview(&self) -> Result<HashMap<i64, PreviewInfo>, MlDbError> {
        Ok(self.inner.db().get_file_ids_vid_preview()?)
    }

    pub fn get_file_ids_with_fd_data(
        &self,
        data_type: Option<String>,
    ) -> Result<Vec<i64>, MlDbError> {
        Ok(self
            .inner
            .db()
            .get_file_ids_with_fd_data(data_type.as_deref())?
            .into_iter()
            .collect())
    }
}

#[cfg(test)]
mod tests {
    use std::net::TcpListener;

    use ente_core::http;
    use ente_vecdb::VecDbError;

    use super::{FillOutcome, FillReport, MlDbError, ml_commit, ml_data, ml_db, ml_store};

    fn closed_port_network_error() -> http::Error {
        let listener = TcpListener::bind("127.0.0.1:0").expect("bind ephemeral port");
        let port = listener.local_addr().unwrap().port();
        drop(listener);
        let api = http::Api::new(
            http::Http::new().unwrap(),
            http::ApiConfig::new(format!("http://127.0.0.1:{port}")),
        );
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        let error = rt.block_on(api.ping()).unwrap_err();
        assert!(
            matches!(error, http::Error::Network(_)),
            "unexpected {error}"
        );
        error
    }

    #[test]
    fn downgrade_errors_keep_the_bridge_variant_and_message() {
        let error = MlDbError::from(ml_db::Error::Downgrade {
            current: 16,
            target: 15,
        });
        assert!(matches!(
            error,
            MlDbError::Downgrade { message }
                if message == "currentVersion(16) cannot be greater than toVersion(15)"
        ));
    }

    #[test]
    fn other_errors_keep_the_bridge_variant_and_message() {
        let error = MlDbError::from(ml_db::Error::Invalid("invalid value".into()));
        assert!(matches!(
            error,
            MlDbError::Other { message } if message == "invalid value"
        ));
    }

    #[test]
    fn store_errors_wrapping_a_downgrade_keep_the_downgrade_variant() {
        let error = MlDbError::from(ml_store::Error::Database(ml_db::Error::Downgrade {
            current: 16,
            target: 15,
        }));
        assert!(matches!(
            error,
            MlDbError::Downgrade { message }
                if message == "currentVersion(16) cannot be greater than toVersion(15)"
        ));
    }

    #[test]
    fn store_index_errors_map_to_the_index_variant() {
        let error = MlDbError::from(ml_store::Error::Index(VecDbError::Closed));
        assert!(matches!(
            error,
            MlDbError::Index { message } if message == "vector db was deleted"
        ));
    }

    #[test]
    fn store_stale_clustering_errors_map_to_the_stale_variant() {
        let error = MlDbError::from(ml_store::Error::StaleClusteringRun);
        assert!(matches!(
            error,
            MlDbError::StaleClusteringRun { message }
                if message == "face clustering run is stale due to concurrent cluster changes"
        ));
    }

    #[test]
    fn other_store_errors_map_to_the_other_variant() {
        let error = MlDbError::from(ml_store::Error::InvalidArgument("bad path".into()));
        assert!(matches!(
            error,
            MlDbError::Other { message } if message == "bad path"
        ));
    }

    #[test]
    fn a_forbidden_ml_data_fetch_maps_to_the_forbidden_variant() {
        let refused = |status| {
            MlDbError::from(ml_data::HydrateError::Download(ml_data::Error::Http(
                http::Error::Http {
                    status,
                    path: "/files/data/fetch".into(),
                },
            )))
        };
        assert!(matches!(
            refused(403),
            MlDbError::Forbidden { message } if message == "HTTP 403 at /files/data/fetch"
        ));
        assert!(matches!(
            refused(500),
            MlDbError::Other { message } if message == "HTTP 500 at /files/data/fetch"
        ));
        assert!(matches!(
            MlDbError::from(ml_data::HydrateError::Store(ml_store::Error::Index(
                ente_vecdb::VecDbError::Closed
            ))),
            MlDbError::Index { .. }
        ));
    }

    #[test]
    fn http_network_errors_map_to_the_network_variant() {
        let hydrate = MlDbError::from(ml_data::HydrateError::Download(ml_data::Error::Http(
            closed_port_network_error(),
        )));
        assert!(matches!(hydrate, MlDbError::Network { .. }));

        let commit = MlDbError::from(ml_commit::Error::Data(ml_data::Error::Http(
            closed_port_network_error(),
        )));
        assert!(matches!(commit, MlDbError::Network { .. }));

        let commit_http_500 = MlDbError::from(ml_commit::Error::Data(ml_data::Error::Http(
            http::Error::Http {
                status: 500,
                path: "/files/data".into(),
            },
        )));
        assert!(matches!(
            commit_http_500,
            MlDbError::Other { message } if message == "HTTP 500 at /files/data"
        ));
    }

    #[test]
    fn fill_reports_keep_their_outcome_and_counts() {
        let report = FillReport::from(ml_store::FillReport {
            outcome: FillOutcome::Superseded,
            rows: 3,
            indexed: 2,
            skipped: 1,
            resumed: true,
        });
        assert_eq!(report.outcome, FillOutcome::Superseded);
        assert_eq!((report.rows, report.indexed, report.skipped), (3, 2, 1));
        assert!(report.resumed);
    }

    #[test]
    fn frb_clustering_run_reports_stale_error_after_concurrent_mutation() {
        use std::collections::HashMap;

        use tempfile::tempdir;

        use super::{FaceRow, MlStore, VectorPrecision};

        fn expect_ok<T>(result: Result<T, MlDbError>) -> T {
            match result {
                Ok(value) => value,
                Err(error) => {
                    let message = match error {
                        MlDbError::Downgrade { message }
                        | MlDbError::Index { message }
                        | MlDbError::StaleClusteringRun { message }
                        | MlDbError::Forbidden { message }
                        | MlDbError::Network { message }
                        | MlDbError::Other { message } => message,
                    };
                    panic!("unexpected MlDbError: {message}");
                }
            }
        }

        let directory = tempdir().unwrap();
        let path = directory.path().join("ente.ml.db");
        let store = expect_ok(MlStore::open(
            path.to_string_lossy().into_owned(),
            VectorPrecision::Int8,
        ));

        let mut embedding = vec![0.0_f64; ml_store::CLUSTER_CENTROID_DIMENSIONS];
        embedding[0] = 1.0;
        let face = |file_id: i64| FaceRow {
            file_id,
            face_id: format!("{file_id}_0"),
            detection_json: "{}".to_owned(),
            embedding: embedding.clone(),
            score: 0.9,
            blur: 300.0,
            is_sideways: false,
            image_height: 100,
            image_width: 100,
            ml_version: 1,
        };
        expect_ok(store.bulk_insert_faces(vec![face(1), face(2)]));

        let captured_epoch = expect_ok(store.cluster_mutation_epoch());
        let mut run = expect_ok(store.start_face_clustering(
            HashMap::from([(1, 1), (2, 2)]),
            HashMap::new(),
            0.65,
            Some(captured_epoch),
        ));

        expect_ok(
            store
                .force_update_cluster_ids(HashMap::from([("1_0".to_owned(), "manual".to_owned())])),
        );

        assert!(matches!(
            store.cluster_next_bucket(&mut run),
            Err(MlDbError::StaleClusteringRun { .. })
        ));
        assert!(matches!(
            store.start_face_clustering(
                HashMap::from([(1, 1), (2, 2)]),
                HashMap::new(),
                0.65,
                Some(captured_epoch),
            ),
            Err(MlDbError::StaleClusteringRun { .. })
        ));
    }
}
