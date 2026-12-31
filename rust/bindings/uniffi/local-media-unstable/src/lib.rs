uniffi::setup_scaffolding!("local_media_unstable");

use ente_local_media_store_unstable::{
    self as store, AndroidIdentity, AndroidLiveIdentity, AssetAvailability, AssetLocator,
    BatchApplyReport, CaptureTimeSource, ChangedAlbum, ChangedScope, ChangedSource, ChangesBatch,
    DeviceAlbumSummary, DisplayTimeSource, IosAlbumEvent, IosIncrementalBatch, LazyMetadataUpdate,
    LocalGalleryStore, LocalStoreIdentity, MediaType, PlaybackStyle, ScanCompleteReport,
    ScanCompletionOutcome, ScanKind, ScanTicket, ScannedAlbum, ScannedAsset, ScopeState,
    SourceKind, TimelineCursor, UnseenPolicy, VisibleAsset, VisiblePage,
};

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum LocalStoreError {
    #[error("Storage error")]
    Storage,
    #[error("Local store lock poisoned")]
    LockPoisoned,
    #[error("Local store schema reset required")]
    SchemaResetRequired,
    #[error("Stale scan or visibility epoch")]
    StaleScan,
    #[error("Invalid scan asset locator")]
    InvalidLocator,
    #[error("Invalid argument")]
    InvalidArgument,
    #[error("Local store identity mismatch")]
    StoreIdMismatch,
    #[error("Local store cursor ahead of store")]
    CursorAheadOfStore,
}

impl From<store::Error> for LocalStoreError {
    fn from(err: store::Error) -> Self {
        match err {
            store::Error::Sqlite(_) | store::Error::Io(_) => Self::Storage,
            store::Error::LockPoisoned => Self::LockPoisoned,
            store::Error::SchemaResetRequired { .. } => Self::SchemaResetRequired,
            store::Error::StaleScan { .. } => Self::StaleScan,
            store::Error::InvalidLocator(_) => Self::InvalidLocator,
            store::Error::InvalidArgument(_) => Self::InvalidArgument,
            store::Error::StoreIdMismatch { .. } => Self::StoreIdMismatch,
            store::Error::CursorAheadOfStore { .. } => Self::CursorAheadOfStore,
        }
    }
}

#[uniffi::remote(Enum)]
pub enum SourceKind {
    PhotoKit,
    MediaStore,
}

#[uniffi::remote(Enum)]
pub enum MediaType {
    Other,
    Image,
    Video,
    LivePhoto,
}

#[uniffi::remote(Enum)]
pub enum PlaybackStyle {
    Unknown,
    Image,
    ImageAnimated,
    LivePhoto,
    Video,
    VideoLooping,
    Unsupported,
}

#[uniffi::remote(Enum)]
pub enum AssetAvailability {
    Available,
    LimitedUnseen,
    DeletedOrHidden,
    TrashedOnDevice,
    PendingOnDevice,
    VolumeOffline,
}

#[uniffi::remote(Enum)]
pub enum CaptureTimeSource {
    OsCapture,
    ExifDto,
    None,
}

#[uniffi::remote(Enum)]
pub enum DisplayTimeSource {
    Capture,
    Modified,
    Added,
    FirstSeen,
}

#[uniffi::remote(Enum)]
pub enum ScanKind {
    Full,
    Incremental,
    IdentitySweep,
}

#[uniffi::remote(Enum)]
pub enum UnseenPolicy {
    MarkDeletedOrHidden,
    MarkAccessLost,
}

#[uniffi::remote(Record)]
pub struct LocalStoreIdentity {
    pub store_id: String,
    pub schema_version: i64,
}

#[uniffi::remote(Record)]
pub struct ScopeState {
    pub scope_key: String,
    pub source_kind: SourceKind,
    pub library_epoch: i64,
    pub visibility_epoch: i64,
    pub media_store_version: Option<String>,
    pub checkpoint_blob: Option<Vec<u8>>,
    pub active_scan_id: Option<String>,
    pub last_full_reconcile_at: Option<i64>,
}

#[uniffi::remote(Record)]
pub struct ScanTicket {
    pub scope_key: String,
    pub source_kind: SourceKind,
    pub scan_id: String,
    pub scan_seq: i64,
    pub kind: ScanKind,
    pub library_epoch: i64,
    pub visibility_epoch: i64,
    pub media_store_version_changed: bool,
}

#[uniffi::remote(Record)]
pub struct AndroidIdentity {
    pub volume_name: String,
    pub media_store_id: i64,
    pub generation_added: i64,
}

#[uniffi::remote(Enum)]
pub enum AssetLocator {
    PhotoKit { local_id: String },
    MediaStore { identity: AndroidIdentity },
}

#[uniffi::remote(Record)]
pub struct AndroidLiveIdentity {
    pub media_store_id: i64,
    pub generation_added: i64,
}

#[uniffi::remote(Record)]
pub struct ScannedAsset {
    pub locator: AssetLocator,
    pub media_type: MediaType,
    pub subtypes_mask: i64,
    pub playback_style: PlaybackStyle,
    pub source_type: i64,
    pub is_icloud_shared: bool,
    pub is_hidden: bool,
    pub is_favorite: bool,
    pub is_drm: bool,
    pub capture_time_us: Option<i64>,
    pub modified_at_us: Option<i64>,
    pub added_at_us: Option<i64>,
    pub pixel_w: Option<i32>,
    pub pixel_h: Option<i32>,
    pub orientation: Option<i32>,
    pub duration_ms: Option<i64>,
    pub capture_fps_milli: Option<i32>,
    pub relative_path: Option<String>,
    pub mime_type: Option<String>,
    pub document_id: Option<String>,
    pub original_document_id: Option<String>,
    pub instance_id: Option<String>,
    pub revision_stamp: Option<String>,
    pub generation_modified: Option<i64>,
    pub burst_id: Option<String>,
    pub represents_burst: bool,
    pub has_adjustments: bool,
    pub display_name: Option<String>,
    pub size_bytes: Option<i64>,
    pub cloud_id: Option<String>,
    pub availability: AssetAvailability,
}

#[uniffi::remote(Record)]
pub struct ScannedAlbum {
    pub album_key: String,
    pub source_kind: SourceKind,
    pub title: String,
    pub album_kind: String,
    pub relative_path: Option<String>,
    pub bucket_id: Option<String>,
    pub is_cloud_shared: bool,
}

#[uniffi::remote(Enum)]
pub enum IosAlbumEvent {
    AlbumBegin {
        album: ScannedAlbum,
    },
    AlbumMembersChunk {
        album_key: String,
        ios_local_ids: Vec<String>,
    },
    AlbumEnd {
        album_key: String,
    },
}

#[uniffi::remote(Record)]
pub struct IosIncrementalBatch {
    pub upserted_assets: Vec<ScannedAsset>,
    pub deleted_asset_ids: Vec<String>,
    pub unavailable_asset_ids: Vec<String>,
    pub album_events: Vec<IosAlbumEvent>,
    pub deleted_album_keys: Vec<String>,
}

#[uniffi::remote(Enum)]
pub enum ScanCompletionOutcome {
    FullCompleted {
        checkpoint_blob: Vec<u8>,
        unseen_policy: UnseenPolicy,
        media_store_version: Option<String>,
        android_albums: Vec<ScannedAlbum>,
        completed_at_us: i64,
    },
    IncrementalApplied {
        checkpoint_blob: Vec<u8>,
        media_store_version: Option<String>,
        completed_at_us: i64,
    },
    AccessLost {
        completed_at_us: i64,
    },
    InvalidatedPermissionOrVisibility {
        completed_at_us: i64,
    },
    InvalidatedTransient {
        volume_offline: bool,
        completed_at_us: i64,
    },
}

#[uniffi::remote(Record)]
pub struct BatchApplyReport {
    pub upserted: u64,
    pub revived: u64,
    pub deleted: u64,
    pub marked_unavailable: u64,
}

#[uniffi::remote(Record)]
pub struct ScanCompleteReport {
    pub unseen_marked: u64,
    pub visibility_epoch: i64,
    pub evict_previews: bool,
    pub checkpoint_advanced: bool,
}

#[uniffi::remote(Record)]
pub struct TimelineCursor {
    pub display_time_us: i64,
    pub source_id: i64,
}

#[uniffi::remote(Record)]
pub struct VisibleAsset {
    pub source_id: i64,
    pub scope_key: String,
    pub library_epoch: i64,
    pub visibility_epoch: i64,
    pub locator: AssetLocator,
    pub media_type: MediaType,
    pub subtypes_mask: i64,
    pub playback_style: PlaybackStyle,
    pub is_favorite: bool,
    pub is_drm: bool,
    pub capture_time_us: Option<i64>,
    pub capture_time_source: CaptureTimeSource,
    pub display_time_us: i64,
    pub display_time_source: DisplayTimeSource,
    pub pixel_w: Option<i32>,
    pub pixel_h: Option<i32>,
    pub duration_ms: Option<i64>,
    pub capture_fps_milli: Option<i32>,
    pub display_name: Option<String>,
    pub relative_path: Option<String>,
    pub mime_type: Option<String>,
    pub revision_stamp: Option<String>,
    pub burst_id: Option<String>,
    pub represents_burst: bool,
    pub has_adjustments: bool,
    pub original_document_id: Option<String>,
}

#[uniffi::remote(Record)]
pub struct VisiblePage {
    pub items: Vec<VisibleAsset>,
    pub next_cursor: Option<TimelineCursor>,
}

#[uniffi::remote(Record)]
pub struct DeviceAlbumSummary {
    pub album_key: String,
    pub scope_key: String,
    pub source_kind: SourceKind,
    pub title: String,
    pub album_kind: String,
    pub relative_path: Option<String>,
    pub visible_count: u64,
    pub cover_source_id: Option<i64>,
}

#[uniffi::remote(Record)]
pub struct ChangedSource {
    pub source_id: i64,
    pub change_seq: i64,
    pub scope_key: String,
    pub library_epoch: i64,
    pub verified_visibility_epoch: i64,
    pub locator: AssetLocator,
    pub media_type: MediaType,
    pub subtypes_mask: i64,
    pub playback_style: PlaybackStyle,
    pub is_favorite: bool,
    pub is_drm: bool,
    pub capture_time_us: Option<i64>,
    pub capture_time_source: CaptureTimeSource,
    pub display_time_us: i64,
    pub display_time_source: DisplayTimeSource,
    pub availability: AssetAvailability,
    pub observation_gen: i64,
    pub hash_obs_gen: Option<i64>,
    pub has_adjustments: bool,
    pub burst_id: Option<String>,
    pub represents_burst: bool,
    pub mime_type: Option<String>,
    pub capture_fps_milli: Option<i32>,
    pub document_id: Option<String>,
    pub original_document_id: Option<String>,
    pub instance_id: Option<String>,
    pub revision_stamp: Option<String>,
    pub cloud_id: Option<String>,
    pub adjustment_hash: Option<String>,
    pub content_hash: Option<String>,
    pub image_hash: Option<String>,
    pub video_hash: Option<String>,
}

#[uniffi::remote(Record)]
pub struct ChangedAlbum {
    pub album_key: String,
    pub change_seq: i64,
    pub scope_key: String,
    pub title: String,
    pub relative_path: Option<String>,
    pub is_deleted: bool,
}

#[uniffi::remote(Record)]
pub struct ChangedScope {
    pub scope_key: String,
    pub change_seq: i64,
    pub source_kind: SourceKind,
    pub library_epoch: i64,
    pub visibility_epoch: i64,
    pub is_visible: bool,
}

#[uniffi::remote(Record)]
pub struct ChangesBatch {
    pub store_id: String,
    pub max_change_seq: i64,
    pub next_change_seq: i64,
    pub has_more: bool,
    pub sources: Vec<ChangedSource>,
    pub albums: Vec<ChangedAlbum>,
    pub scopes: Vec<ChangedScope>,
}

#[uniffi::remote(Record)]
pub struct LazyMetadataUpdate {
    pub display_name: Option<String>,
    pub size_bytes: Option<i64>,
    pub cloud_id: Option<String>,
    pub adjustment_hash: Option<String>,
    pub content_hash: Option<String>,
    pub image_hash: Option<String>,
    pub video_hash: Option<String>,
}

#[derive(uniffi::Object)]
pub struct RustLocalGalleryStore(LocalGalleryStore);

#[uniffi::export]
impl RustLocalGalleryStore {
    #[uniffi::constructor]
    pub fn open_or_reset(path: String) -> Result<Self, LocalStoreError> {
        Ok(Self(LocalGalleryStore::open_or_reset(path)?))
    }

    pub fn identity(&self) -> LocalStoreIdentity {
        self.0.identity()
    }

    pub fn scope_state(&self, scope_key: String) -> Result<Option<ScopeState>, LocalStoreError> {
        Ok(self.0.scope_state(&scope_key)?)
    }

    pub fn list_scopes(&self) -> Result<Vec<ScopeState>, LocalStoreError> {
        Ok(self.0.list_scopes()?)
    }

    pub fn notify_permission_narrowed(
        &self,
        scope_key: String,
        source_kind: SourceKind,
        now_us: i64,
    ) -> Result<i64, LocalStoreError> {
        Ok(self
            .0
            .notify_permission_narrowed(&scope_key, source_kind, now_us)?)
    }

    pub fn begin_scan(
        &self,
        scope_key: String,
        source_kind: SourceKind,
        scan_id: String,
        kind: ScanKind,
        media_store_version: Option<String>,
        now_us: i64,
    ) -> Result<ScanTicket, LocalStoreError> {
        Ok(self.0.begin_scan(
            &scope_key,
            source_kind,
            &scan_id,
            kind,
            media_store_version.as_deref(),
            now_us,
        )?)
    }

    pub fn apply_asset_batch(
        &self,
        ticket: ScanTicket,
        assets: Vec<ScannedAsset>,
    ) -> Result<BatchApplyReport, LocalStoreError> {
        Ok(self.0.apply_asset_batch(&ticket, &assets)?)
    }

    pub fn apply_ios_album_event(
        &self,
        ticket: ScanTicket,
        event: IosAlbumEvent,
    ) -> Result<(), LocalStoreError> {
        Ok(self.0.apply_ios_album_event(&ticket, &event)?)
    }

    pub fn apply_ios_incremental_batch(
        &self,
        ticket: ScanTicket,
        batch: IosIncrementalBatch,
    ) -> Result<BatchApplyReport, LocalStoreError> {
        Ok(self.0.apply_ios_incremental_batch(&ticket, &batch)?)
    }

    pub fn apply_android_identity_sweep_page(
        &self,
        ticket: ScanTicket,
        min_id_exclusive: i64,
        max_id_inclusive: Option<i64>,
        live_identities: Vec<AndroidLiveIdentity>,
    ) -> Result<u64, LocalStoreError> {
        Ok(self.0.apply_android_identity_sweep_page(
            &ticket,
            min_id_exclusive,
            max_id_inclusive,
            &live_identities,
        )?)
    }

    pub fn complete_scan(
        &self,
        ticket: ScanTicket,
        outcome: ScanCompletionOutcome,
    ) -> Result<ScanCompleteReport, LocalStoreError> {
        Ok(self.0.complete_scan(&ticket, &outcome)?)
    }

    pub fn query_visible_page(
        &self,
        scope_key: Option<String>,
        cursor: Option<TimelineCursor>,
        limit: u32,
    ) -> Result<VisiblePage, LocalStoreError> {
        Ok(self
            .0
            .query_visible_page(scope_key.as_deref(), cursor, limit)?)
    }

    pub fn check_asset_visible(
        &self,
        source_id: i64,
        expected_visibility_epoch: i64,
    ) -> Result<bool, LocalStoreError> {
        Ok(self
            .0
            .check_asset_visible(source_id, expected_visibility_epoch)?)
    }

    pub fn list_albums(
        &self,
        scope_key: Option<String>,
    ) -> Result<Vec<DeviceAlbumSummary>, LocalStoreError> {
        Ok(self.0.list_albums(scope_key.as_deref())?)
    }

    pub fn changes_since(
        &self,
        expected_store_id: String,
        after_change_seq: i64,
        limit: u32,
    ) -> Result<ChangesBatch, LocalStoreError> {
        Ok(self
            .0
            .changes_since(&expected_store_id, after_change_seq, limit)?)
    }

    pub fn update_lazy_metadata(
        &self,
        source_id: i64,
        expected_observation_gen: Option<i64>,
        update: LazyMetadataUpdate,
    ) -> Result<bool, LocalStoreError> {
        Ok(self
            .0
            .update_lazy_metadata(source_id, expected_observation_gen, &update)?)
    }

    pub fn update_exif_capture_time(
        &self,
        source_id: i64,
        capture_time_us: i64,
    ) -> Result<bool, LocalStoreError> {
        Ok(self
            .0
            .update_exif_capture_time(source_id, capture_time_us)?)
    }
}
