// This device index can be rebuilt from the OS. Keep durable user data elsewhere.

mod local;
mod schema;
mod types;

pub use local::LocalGalleryStore;
pub use schema::SCHEMA_VERSION;
pub use types::{
    AndroidIdentity, AndroidLiveIdentity, AssetAvailability, AssetLocator, BatchApplyReport,
    CaptureTimeSource, ChangedAlbum, ChangedScope, ChangedSource, ChangesBatch, DeviceAlbumSummary,
    DisplayTimeSource, IosAlbumEvent, IosIncrementalBatch, LazyMetadataUpdate, LocalStoreIdentity,
    MediaType, PlaybackStyle, ScanCompleteReport, ScanCompletionOutcome, ScanKind, ScanTicket,
    ScannedAlbum, ScannedAsset, ScopeState, SourceKind, TimelineCursor, UnseenPolicy, VisibleAsset,
    VisiblePage,
};

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("sqlite error: {0}")]
    Sqlite(#[from] rusqlite::Error),
    #[error("local store lock poisoned")]
    LockPoisoned,
    #[error("local store schema mismatch: {reason}")]
    SchemaResetRequired { reason: String },
    #[error("stale scan or visibility epoch for scope {scope_key}")]
    StaleScan { scope_key: String },
    #[error("invalid scan asset locator: {0}")]
    InvalidLocator(&'static str),
    #[error("invalid argument: {0}")]
    InvalidArgument(&'static str),
    #[error("local store identity mismatch: expected {expected}, actual {actual}")]
    StoreIdMismatch { expected: String, actual: String },
    #[error("local store cursor {cursor} is ahead of store sequence {store_max}")]
    CursorAheadOfStore { cursor: i64, store_max: i64 },
    #[error("filesystem error: {0}")]
    Io(#[from] std::io::Error),
}

pub type Result<T> = std::result::Result<T, Error>;
