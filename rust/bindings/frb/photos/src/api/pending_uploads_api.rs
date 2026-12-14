use ente_collections::client;
pub use ente_collections::client::Review;
use ente_core::crypto::Key;
use ente_frb_lib::session::{Session, SessionError};
use ente_photos::files;

use crate::frb_generated::StreamSink;

pub struct PendingUploads {
    pub files: Vec<PendingUploadFile>,
    pub unreadable_ids: Vec<i64>,
}

pub struct PendingUploadFile {
    pub id: i64,
    pub owner_id: i64,
    pub added_at: Option<i64>,
    pub encrypted_key: String,
    pub key_decryption_nonce: String,
    pub file_header: String,
    pub thumbnail_header: Option<String>,
    pub metadata_header: String,
    pub file_size: Option<i64>,
    pub metadata: Vec<u8>,
    pub public_metadata: Option<Vec<u8>>,
    pub public_metadata_version: Option<i64>,
}

pub async fn pending_uploads(
    session: &Session,
    collection_id: i64,
    collection_key: Vec<u8>,
) -> Result<PendingUploads, SessionError> {
    let key = Key::try_from_slice(&collection_key)?;
    let pending =
        files::pending_without_private_metadata(session.as_ref(), collection_id, &key).await?;
    Ok(PendingUploads {
        files: pending
            .files
            .into_iter()
            .map(PendingUploadFile::from)
            .collect(),
        unreadable_ids: pending.unreadable,
    })
}

impl From<files::PendingFile> for PendingUploadFile {
    fn from(file: files::PendingFile) -> Self {
        let remote = file.remote;
        Self {
            id: remote.id,
            owner_id: remote.owner_id,
            added_at: remote.collection_added_at(),
            encrypted_key: remote.encrypted_key,
            key_decryption_nonce: remote.key_decryption_nonce,
            file_header: remote.file.decryption_header,
            thumbnail_header: remote
                .extra
                .get("thumbnail")
                .and_then(|t| t["decryptionHeader"].as_str())
                .map(str::to_owned),
            metadata_header: remote.metadata.decryption_header,
            file_size: remote
                .extra
                .get("info")
                .and_then(|i| i["fileSize"].as_i64()),
            metadata: file.documents.original,
            public_metadata: file.documents.public,
            public_metadata_version: remote
                .pub_magic_metadata
                .and_then(|m| m.extra.get("version")?.as_i64()),
        }
    }
}

#[flutter_rust_bridge::frb(mirror(Review))]
pub enum _Review {
    Approve,
    Reject,
}

pub enum ReviewEvent {
    Reviewed { ids: Vec<i64> },
    Failed { error: SessionError },
}

pub async fn review_pending_uploads(
    session: &Session,
    collection_id: i64,
    review: Review,
    file_ids: Vec<i64>,
    events: StreamSink<ReviewEvent>,
) {
    let result = client::review_pending_files_with_progress(
        session.as_ref(),
        collection_id,
        review,
        &file_ids,
        |batch| {
            let _ = events.add(ReviewEvent::Reviewed {
                ids: batch.to_vec(),
            });
        },
    )
    .await;
    if let Err(error) = result {
        let _ = events.add(ReviewEvent::Failed {
            error: error.into(),
        });
    }
}
