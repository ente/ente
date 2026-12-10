use ente_core::Session;
use ente_core::{
    b64,
    crypto::{self, Header, Key, blob},
    http,
};
use serde::Deserialize;

use crate::{
    collections::Visibility,
    source::{self, Documents, MetadataError},
};

pub use ente_collections::client::File as RemoteFile;

#[derive(Debug)]
pub struct File {
    pub id: i64,
    pub owner_id: i64,
    pub updated_at_micros: i64,
    pub name: String,
    pub kind: Kind,
    pub created_at_micros: i64,
    pub modified_at_micros: Option<i64>,
    pub location: Option<Location>,
    pub caption: Option<String>,
    pub edited_name: Option<String>,
    pub edited_time: Option<i64>,
    pub hash: Option<String>,
    pub date_time: Option<String>,
    pub offset_time: Option<String>,
    pub duration_seconds: Option<u64>,
    pub width: Option<u32>,
    pub height: Option<u32>,
    pub size: Option<u64>,
    pub visibility: Option<Visibility>,
    pub key: Key,
    pub header: Header,
}

pub fn can_preview_backup(
    current_user_id: Option<i64>,
    file_owner_id: Option<i64>,
    file_visibility: Option<Visibility>,
    collection_deleted: bool,
    collection_hidden: bool,
    collection_archived: bool,
) -> bool {
    current_user_id.is_some()
        && file_owner_id == current_user_id
        && matches!(file_visibility, Some(Visibility::Visible))
        && !collection_deleted
        && !collection_hidden
        && !collection_archived
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    Image,
    Video,
    LivePhoto,
    Unknown,
}

impl Kind {
    pub fn name(self) -> &'static str {
        match self {
            Self::Image => "image",
            Self::Video => "video",
            Self::LivePhoto => "livephoto",
            Self::Unknown => "unknown",
        }
    }
}

#[derive(Debug)]
pub struct Location {
    pub latitude: f64,
    pub longitude: f64,
}

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error(transparent)]
    Http(#[from] http::Error),
    #[error(
        "HTTP 404 at /files/download/v3/{0}\nFile downloads require the v3 API. Update your Ente server or check its proxy configuration."
    )]
    DownloadApiUnavailable(i64),
    #[error(transparent)]
    Crypto(#[from] crypto::Error),
    #[error(transparent)]
    Base64(#[from] b64::DecodeError),
    #[error(transparent)]
    Io(#[from] std::io::Error),
    #[error(transparent)]
    Collections(#[from] ente_collections::Error),
    #[error(transparent)]
    Metadata(#[from] MetadataError),
}

#[cfg(not(target_arch = "wasm32"))]
pub async fn download<W: std::io::Write>(
    session: &Session,
    id: i64,
    key: &Key,
    header: &Header,
    mut output: impl FnMut() -> std::io::Result<W>,
) -> Result<W, Error> {
    use ente_core::crypto::stream::DecryptingWriter;
    use futures_util::StreamExt;

    http::retry_if(
        http::RetryProfile::Background,
        || {
            let output = output();
            async move {
                let output = output?;
                let response = session
                    .api
                    .get(&format!("/files/download/v3/{id}"))
                    .send()
                    .await?;
                if response.status() == 404 {
                    return Err(Error::DownloadApiUnavailable(id));
                }
                let signed: DownloadUrl = response.error_for_code().await?.json().await?;
                let response = session
                    .api
                    .http()
                    .get(&signed.url)
                    .send()
                    .await?
                    .error_for_status()?;
                let mut body = std::pin::pin!(response.bytes_stream());
                let mut decryptor = DecryptingWriter::new(header, key, output);
                while let Some(chunk) = body.next().await {
                    decryptor.write(&chunk?)?;
                }
                Ok(decryptor.finish()?)
            }
        },
        |error| matches!(error, Error::Http(error) if error.is_retryable()),
    )
    .await
}

#[cfg(not(target_arch = "wasm32"))]
#[derive(Deserialize)]
struct DownloadUrl {
    url: String,
}

pub fn decrypt(remote: &RemoteFile, collection_key: &Key) -> Result<(Key, Documents), Error> {
    let key = remote.open_key(collection_key)?;
    let documents = Documents {
        original: blob::decrypt(
            &b64::decode(remote.metadata.encrypted_data.as_deref().unwrap_or(""))?,
            &Header::try_from_slice(&b64::decode(&remote.metadata.decryption_header)?)?,
            &key,
        )?,
        public: remote
            .pub_magic_metadata
            .as_ref()
            .map(|m| m.decrypt(&key))
            .transpose()?,
        private: remote
            .magic_metadata
            .as_ref()
            .map(|m| m.decrypt(&key))
            .transpose()?,
        shared: None,
    };
    Ok((key, documents))
}

pub struct PendingFile {
    pub remote: RemoteFile,
    pub key: Key,
    pub documents: Documents,
    pub metadata: serde_json::Value,
    pub private_metadata: Option<serde_json::Value>,
    pub public_metadata: Option<serde_json::Value>,
}

pub struct PendingFiles {
    pub files: Vec<PendingFile>,
    pub unreadable: Vec<i64>,
}

pub async fn pending(
    session: &Session,
    collection_id: i64,
    collection_key: &Key,
) -> Result<PendingFiles, Error> {
    let remotes = ente_collections::client::pending_files(session, collection_id).await?;
    let mut pending = PendingFiles {
        files: Vec::with_capacity(remotes.len()),
        unreadable: Vec::new(),
    };
    for remote in remotes {
        let id = remote.id;
        match open_pending(remote, collection_key) {
            Ok(file) => pending.files.push(file),
            Err(_) => pending.unreadable.push(id),
        }
    }
    Ok(pending)
}

fn open_pending(remote: RemoteFile, collection_key: &Key) -> Result<PendingFile, Error> {
    let (key, documents) = decrypt(&remote, collection_key)?;
    Ok(PendingFile {
        metadata: source::parse(&documents.original, "invalid original file metadata")?,
        private_metadata: documents
            .private
            .as_deref()
            .map(|bytes| source::parse(bytes, "invalid private file metadata"))
            .transpose()?,
        public_metadata: documents
            .public
            .as_deref()
            .map(|bytes| source::parse(bytes, "invalid public file metadata"))
            .transpose()?,
        remote,
        key,
        documents,
    })
}

pub fn interpret(
    remote: &RemoteFile,
    key: &Key,
    documents: &Documents,
    user_id: i64,
) -> Result<File, Error> {
    let metadata: Metadata = source::parse(&documents.original, "invalid original file metadata")?;
    let public: PublicMetadata =
        source::optional(documents.public.as_deref(), "invalid public file metadata")?;
    let private: PrivateMetadata = source::optional(
        documents.private.as_deref(),
        "invalid private file metadata",
    )?;
    let kind = match metadata.file_type {
        Some(0) => Kind::Image,
        Some(1) => Kind::Video,
        Some(2) => Kind::LivePhoto,
        _ => Kind::Unknown,
    };
    let hash = metadata.hash.filter(|hash| !hash.is_empty()).or_else(|| {
        if kind == Kind::LivePhoto {
            metadata
                .image_hash
                .zip(metadata.video_hash)
                .map(|(image, video)| format!("{image}:{video}"))
        } else {
            None
        }
    });
    let location = public
        .lat
        .zip(public.long)
        .or(metadata.latitude.zip(metadata.longitude))
        .filter(|&(lat, long)| lat != 0.0 || long != 0.0)
        .map(|(latitude, longitude)| Location {
            latitude,
            longitude,
        });
    Ok(File {
        id: remote.id,
        owner_id: remote.owner_id,
        updated_at_micros: remote.updation_time,
        name: public.edited_name.clone().unwrap_or(metadata.title),
        edited_name: public.edited_name,
        edited_time: public.edited_time,
        kind,
        created_at_micros: public.edited_time.unwrap_or(metadata.creation_time),
        modified_at_micros: metadata.modification_time,
        location,
        caption: public.caption.map(|caption| match caption {
            Caption::Text(text) => text,
            Caption::Number(number) => number.to_string(),
        }),
        hash,
        date_time: public.date_time,
        offset_time: public.offset_time,
        duration_seconds: metadata.duration,
        width: public.w,
        height: public.h,
        size: remote
            .extra
            .get("info")
            .and_then(|info| info.get("fileSize"))
            .and_then(serde_json::Value::as_u64),
        visibility: if remote.owner_id == user_id {
            Some(Visibility::from_value(private.visibility)?)
        } else {
            None
        },
        key: Key::from_bytes(*key.as_bytes()),
        header: Header::try_from_slice(&b64::decode(&remote.file.decryption_header)?)?,
    })
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Metadata {
    title: String,
    file_type: Option<i32>,
    creation_time: i64,
    modification_time: Option<i64>,
    latitude: Option<f64>,
    longitude: Option<f64>,
    hash: Option<String>,
    image_hash: Option<String>,
    video_hash: Option<String>,
    duration: Option<u64>,
}

#[derive(Default, Deserialize)]
#[serde(rename_all = "camelCase")]
struct PublicMetadata {
    edited_name: Option<String>,
    edited_time: Option<i64>,
    date_time: Option<String>,
    offset_time: Option<String>,
    caption: Option<Caption>,
    lat: Option<f64>,
    long: Option<f64>,
    w: Option<u32>,
    h: Option<u32>,
}

#[derive(Deserialize)]
#[serde(untagged)]
enum Caption {
    Text(String),
    Number(serde_json::Number),
}

#[derive(Default, Deserialize)]
struct PrivateMetadata {
    visibility: Option<u8>,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn backup_preview_requires_an_owned_visible_file_in_a_visible_collection() {
        let user = Some(1);
        let visible = Some(Visibility::Visible);
        let eligible = |owner, visibility, deleted, hidden, archived| {
            can_preview_backup(user, owner, visibility, deleted, hidden, archived)
        };
        assert!(eligible(user, visible, false, false, false));
        for owner in [None, Some(2)] {
            assert!(!eligible(owner, visible, false, false, false));
        }
        for visibility in [None, Some(Visibility::Archived), Some(Visibility::Hidden)] {
            assert!(!eligible(user, visibility, false, false, false));
        }
        for (deleted, hidden, archived) in [
            (true, false, false),
            (false, true, false),
            (false, false, true),
        ] {
            assert!(!eligible(user, visible, deleted, hidden, archived));
        }
        assert!(!can_preview_backup(
            None, None, visible, false, false, false
        ));
    }
}
