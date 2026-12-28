use std::path::Path;

pub use ente_collections::client::DecryptedPendingShare;
use ente_collections::client::{self, ShareDecision};
use ente_frb_lib::session::{Session, SessionError};
use flutter_rust_bridge::frb;

#[frb(mirror(DecryptedPendingShare))]
pub struct _DecryptedPendingShare {
    pub collection_id: i64,
    pub album_name: String,
    pub is_favorites: bool,
    pub owner_id: i64,
    pub owner_email: Option<String>,
    pub inviter_id: i64,
    pub inviter_email: String,
}

#[frb(sync)]
pub fn decrypt_pending_share(
    session: &Session,
    share_json: String,
) -> Result<DecryptedPendingShare, SessionError> {
    Ok(client::decrypt_pending_share(
        session.as_ref(),
        serde_json::from_str(&share_json)?,
    )?)
}

pub async fn respond_to_collection_share_request(
    session: &Session,
    inviter_user_id: i64,
    collection_id: i64,
    accept: bool,
    auto_accept_future: bool,
) -> Result<(), SessionError> {
    let decision = if accept {
        ShareDecision::Accept { auto_accept_future }
    } else {
        ShareDecision::Decline
    };
    Ok(client::respond_to_collection_share_request(
        session.as_ref(),
        inviter_user_id,
        collection_id,
        decision,
    )
    .await?)
}

pub fn prepare_photo_without_metadata(
    input_path: String,
    output_dir: String,
    stem: String,
) -> Result<String, String> {
    ente_image::image_compression::prepare_photo_without_metadata(
        Path::new(&input_path),
        Path::new(&output_dir),
        &stem,
    )
    .map(|path| path.to_string_lossy().into_owned())
    .map_err(|e| e.to_string())
}

pub fn detect_video_container_extension(
    input_path: String,
    title: Option<String>,
) -> Result<Option<String>, String> {
    ente_photos::share::detect_video_container_extension(Path::new(&input_path), title.as_deref())
        .map(|ext| ext.map(str::to_owned))
        .map_err(|e| e.to_string())
}

pub fn video_strip_ffmpeg_args(input_path: String, output_path: String) -> Vec<String> {
    ente_photos::share::video_strip_ffmpeg_args(Path::new(&input_path), Path::new(&output_path))
}

pub fn video_metadata_violations(probe_json: String) -> Vec<String> {
    ente_photos::share::video_metadata_violations(&probe_json)
}
