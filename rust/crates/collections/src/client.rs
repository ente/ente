use ente_core::{
    Session, b64,
    crypto::{Header, Key, Nonce, blob, secretbox},
    http,
};
use serde::{Deserialize, Serialize};
use serde_json::value::RawValue;

use crate::{CollectionFileRef, Error, Result, StoredCollectionKey, open_collection_key};

pub struct CollectionPage {
    pub collections: Vec<Collection>,
    pub cursor: i64,
}

pub async fn diff(session: &Session, since: i64) -> Result<CollectionPage> {
    Ok(collections_diff(session, since, false).await?.0)
}

pub struct PendingShares {
    pub invitations: Vec<DecryptedPendingShare>,
    pub unreadable: usize,
}

impl PendingShares {
    pub fn excluding_active<E>(
        self,
        mut is_active: impl FnMut(i64) -> std::result::Result<bool, E>,
    ) -> std::result::Result<Self, E> {
        let mut invitations = Vec::with_capacity(self.invitations.len());
        for invitation in self.invitations {
            if !is_active(invitation.collection_id)? {
                invitations.push(invitation);
            }
        }
        Ok(Self {
            invitations,
            ..self
        })
    }
}

pub async fn diff_with_pending_shares(
    session: &Session,
    since: i64,
) -> Result<(CollectionPage, PendingShares)> {
    let (page, shares) = collections_diff(session, since, true).await?;
    let invitations: Vec<_> = shares
        .iter()
        .filter_map(|json| json.get().parse().ok())
        .filter_map(|share| decrypt_pending_share(session, share).ok())
        .collect();
    let pending = PendingShares {
        unreadable: shares.len() - invitations.len(),
        invitations,
    };
    Ok((page, pending))
}

async fn collections_diff(
    session: &Session,
    since: i64,
    include_pending_shares: bool,
) -> Result<(CollectionPage, Vec<Box<RawValue>>)> {
    #[derive(Deserialize)]
    struct Response {
        collections: Vec<Collection>,
        #[serde(default, rename = "pendingShares")]
        pending_shares: Vec<Box<RawValue>>,
    }
    let response: Response = http::retry(|| async {
        let request = session
            .api
            .get("/collections/v2")
            .query(&[("sinceTime", since)])
            .query(session.pq_marker());
        let request = if include_pending_shares {
            request.query(&[("includePendingShares", true)])
        } else {
            request
        };
        request.send().await?.error_for_code().await?.json().await
    })
    .await?;
    if response
        .collections
        .iter()
        .any(|c| c.id <= 0 || c.owner.id <= 0 || c.updation_time < since)
    {
        return Err(Error::InvalidPage(
            "invalid collection identity or timestamp",
        ));
    }
    let cursor = response
        .collections
        .iter()
        .map(|c| c.updation_time)
        .max()
        .unwrap_or(since);
    let page = CollectionPage {
        collections: response.collections,
        cursor,
    };
    Ok((page, response.pending_shares))
}

pub struct FilePage {
    pub files: Vec<File>,
    pub cursor: i64,
    pub has_more: bool,
}

pub async fn files_diff(session: &Session, collection_id: i64, since: i64) -> Result<FilePage> {
    files_diff_page(session, collection_id, since, false).await
}

async fn files_diff_page(
    session: &Session,
    collection_id: i64,
    since: i64,
    include_pending: bool,
) -> Result<FilePage> {
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct Response {
        diff: Vec<File>,
        has_more: bool,
    }
    let response: Response = http::retry(|| async {
        let request = session
            .api
            .get("/collections/v2/diff")
            .query(&[("collectionID", collection_id), ("sinceTime", since)]);
        let request = if include_pending {
            request.query(&[("includePending", true)])
        } else {
            request
        };
        request.send().await?.error_for_code().await?.json().await
    })
    .await?;
    if response.diff.iter().any(|f| {
        f.id <= 0 || f.owner_id <= 0 || f.collection_id != collection_id || f.updation_time < since
    }) {
        return Err(Error::InvalidPage("invalid file identity or timestamp"));
    }
    let cursor = response
        .diff
        .iter()
        .map(|f| f.updation_time)
        .max()
        .unwrap_or(since);
    if response.has_more && cursor <= since {
        return Err(Error::CursorDidNotAdvance(collection_id));
    }
    Ok(FilePage {
        files: response.diff,
        cursor,
        has_more: response.has_more,
    })
}

pub struct FilePages<'a> {
    session: &'a Session,
    collection_id: i64,
    cursor: i64,
    done: bool,
}

pub fn file_pages(session: &Session, collection_id: i64, since: i64) -> FilePages<'_> {
    FilePages {
        session,
        collection_id,
        cursor: since,
        done: false,
    }
}

impl FilePages<'_> {
    pub async fn next(&mut self) -> Result<Option<FilePage>> {
        if self.done {
            return Ok(None);
        }
        let page = files_diff(self.session, self.collection_id, self.cursor).await?;
        self.cursor = page.cursor;
        self.done = !page.has_more;
        Ok(Some(page))
    }
}

const PENDING: &str = "PENDING";
const REVIEW_BATCH_SIZE: usize = 1000;

pub async fn pending_files(session: &Session, collection_id: i64) -> Result<Vec<File>> {
    let mut pending = std::collections::BTreeMap::new();
    let mut cursor = 0;
    loop {
        let page = files_diff_page(session, collection_id, cursor, true).await?;
        for file in page.files {
            if !file.is_deleted() && file.moderation_status() == Some(PENDING) {
                pending.insert(file.id, file);
            } else {
                pending.remove(&file.id);
            }
        }
        cursor = page.cursor;
        if !page.has_more {
            break;
        }
    }
    let mut files: Vec<File> = pending.into_values().collect();
    files.sort_by_key(|file| std::cmp::Reverse(file.collection_added_at()));
    Ok(files)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Review {
    Approve,
    Reject,
}

pub async fn review_pending_files(
    session: &Session,
    collection_id: i64,
    review: Review,
    file_ids: &[i64],
) -> Result<()> {
    review_pending_files_with_progress(session, collection_id, review, file_ids, |_| {}).await
}

pub async fn review_pending_files_with_progress(
    session: &Session,
    collection_id: i64,
    review: Review,
    file_ids: &[i64],
    mut on_reviewed: impl FnMut(&[i64]),
) -> Result<()> {
    #[derive(Serialize)]
    struct Request<'a> {
        #[serde(rename = "collectionID")]
        collection_id: i64,
        #[serde(rename = "fileIDs")]
        file_ids: &'a [i64],
    }
    let path = match review {
        Review::Approve => "/collections/pending-files/approve",
        Review::Reject => "/collections/pending-files/reject",
    };
    for batch in file_ids.chunks(REVIEW_BATCH_SIZE) {
        session
            .api
            .post(path)
            .json(&Request {
                collection_id,
                file_ids: batch,
            })
            .send()
            .await?
            .error_for_code()
            .await?;
        on_reviewed(batch);
    }
    Ok(())
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PendingShare {
    id: i64,
    owner: ShareUser,
    invited_by: ShareUser,
    #[serde(rename = "type")]
    kind: String,
    name: Option<String>,
    encrypted_name: Option<String>,
    name_decryption_nonce: Option<String>,
    encrypted_key: Option<String>,
    pq_encrypted_key: Option<String>,
    pq_wrapped_encrypted_key: Option<String>,
    #[serde(default)]
    is_deleted: bool,
}

#[derive(Deserialize)]
struct ShareUser {
    id: i64,
    email: Option<String>,
}

impl std::str::FromStr for PendingShare {
    type Err = serde_json::Error;

    fn from_str(json: &str) -> std::result::Result<Self, Self::Err> {
        serde_json::from_str(json)
    }
}

pub struct DecryptedPendingShare {
    pub collection_id: i64,
    pub album_name: String,
    pub is_favorites: bool,
    pub owner_id: i64,
    pub owner_email: Option<String>,
    pub inviter_id: i64,
    pub inviter_email: String,
}

pub fn decrypt_pending_share(
    session: &Session,
    share: PendingShare,
) -> Result<DecryptedPendingShare> {
    let invalid = |reason| Error::InvalidCollection {
        id: share.id,
        reason,
    };
    if share.is_deleted
        || share.id <= 0
        || share.owner.id <= 0
        || share.invited_by.id <= 0
        || share.owner.id == session.user_id
        || share.invited_by.id == session.user_id
    {
        return Err(invalid("invalid invitation"));
    }
    let inviter_email = share
        .invited_by
        .email
        .filter(|email| !email.trim().is_empty())
        .ok_or_else(|| invalid("missing inviter email"))?;

    let key = open_collection_key(
        session,
        StoredCollectionKey {
            collection_id: share.id,
            owner_id: share.owner.id,
            encrypted_key: share.encrypted_key.as_deref(),
            pq_encrypted_key: share.pq_encrypted_key.as_deref(),
            pq_wrapped_encrypted_key: share.pq_wrapped_encrypted_key.as_deref(),
            ..Default::default()
        },
    )?;
    let album_name = String::from_utf8(open_name_bytes(
        share.id,
        share.name.as_deref(),
        share.encrypted_name.as_deref(),
        share.name_decryption_nonce.as_deref(),
        &key,
    )?)
    .map_err(|_| invalid("invalid album name"))?;
    Ok(DecryptedPendingShare {
        collection_id: share.id,
        album_name,
        is_favorites: share.kind == "favorites",
        owner_id: share.owner.id,
        owner_email: share.owner.email,
        inviter_id: share.invited_by.id,
        inviter_email,
    })
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ShareDecision {
    Accept { auto_accept_future: bool },
    Decline,
}

pub async fn respond_to_collection_share_request(
    session: &Session,
    inviter_user_id: i64,
    collection_id: i64,
    decision: ShareDecision,
) -> Result<()> {
    #[derive(Serialize)]
    struct Request {
        #[serde(rename = "inviterUserID")]
        inviter_user_id: i64,
        #[serde(rename = "collectionIDs")]
        collection_ids: [i64; 1],
        #[serde(rename = "autoAcceptFuture", skip_serializing_if = "Option::is_none")]
        auto_accept_future: Option<bool>,
    }
    let (path, auto_accept_future) = match decision {
        ShareDecision::Accept { auto_accept_future } => (
            "/collections/share-requests/accept",
            Some(auto_accept_future),
        ),
        ShareDecision::Decline => ("/collections/share-requests/decline", None),
    };
    session
        .api
        .post(path)
        .json(&Request {
            inviter_user_id,
            collection_ids: [collection_id],
            auto_accept_future,
        })
        .send()
        .await?
        .error_for_code()
        .await?;
    Ok(())
}

pub struct TrashPage {
    pub entries: Vec<TrashEntry>,
    pub cursor: i64,
    pub has_more: bool,
}

pub async fn trash_diff(session: &Session, since: i64) -> Result<TrashPage> {
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct Response {
        diff: Vec<TrashEntry>,
        has_more: bool,
    }
    let response: Response = http::retry(|| async {
        session
            .api
            .get("/trash/v2/diff")
            .query(&[("sinceTime", since)])
            .send()
            .await?
            .error_for_code()
            .await?
            .json()
            .await
    })
    .await?;
    if response
        .diff
        .iter()
        .any(|e| e.file.id <= 0 || e.file.collection_id <= 0 || e.updated_at < since)
    {
        return Err(Error::InvalidPage("invalid trash identity or timestamp"));
    }
    let cursor = response
        .diff
        .iter()
        .map(|e| e.updated_at)
        .max()
        .unwrap_or(since);
    if response.has_more && cursor <= since {
        return Err(Error::TrashCursorDidNotAdvance);
    }
    Ok(TrashPage {
        entries: response.diff,
        cursor,
        has_more: response.has_more,
    })
}

#[derive(Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Collection {
    pub id: i64,
    pub owner: Owner,
    pub encrypted_key: Option<String>,
    pub key_decryption_nonce: Option<String>,
    pub kek_encrypted_key: Option<String>,
    pub kek_key_decryption_nonce: Option<String>,
    pub pq_encrypted_key: Option<String>,
    pub pq_wrapped_encrypted_key: Option<String>,
    pub encrypted_name: Option<String>,
    pub name_decryption_nonce: Option<String>,
    pub name: Option<String>,
    #[serde(rename = "type")]
    pub kind: String,
    pub updation_time: i64,
    pub is_deleted: Option<bool>,
    pub magic_metadata: Option<EncryptedMetadata>,
    pub pub_magic_metadata: Option<EncryptedMetadata>,
    pub shared_magic_metadata: Option<EncryptedMetadata>,
    #[serde(flatten)]
    pub extra: serde_json::Map<String, serde_json::Value>,
}

impl Collection {
    pub fn is_deleted(&self) -> bool {
        self.is_deleted == Some(true)
    }

    pub fn open_key(&self, session: &Session) -> Result<Key> {
        open_collection_key(
            session,
            StoredCollectionKey {
                collection_id: self.id,
                owner_id: self.owner.id,
                encrypted_key: self.encrypted_key.as_deref(),
                key_decryption_nonce: self.key_decryption_nonce.as_deref(),
                kek_encrypted_key: self.kek_encrypted_key.as_deref(),
                kek_key_decryption_nonce: self.kek_key_decryption_nonce.as_deref(),
                pq_encrypted_key: self.pq_encrypted_key.as_deref(),
                pq_wrapped_encrypted_key: self.pq_wrapped_encrypted_key.as_deref(),
            },
        )
    }

    pub fn open_name_bytes(&self, key: &Key) -> Result<Vec<u8>> {
        open_name_bytes(
            self.id,
            self.name.as_deref(),
            self.encrypted_name.as_deref(),
            self.name_decryption_nonce.as_deref(),
            key,
        )
    }
}

fn open_name_bytes(
    id: i64,
    name: Option<&str>,
    encrypted_name: Option<&str>,
    nonce: Option<&str>,
    key: &Key,
) -> Result<Vec<u8>> {
    if let Some(name) = name.filter(|name| !name.is_empty()) {
        return Ok(name.as_bytes().to_vec());
    }
    let encrypted = encrypted_name.ok_or(Error::InvalidCollection {
        id,
        reason: "missing name",
    })?;
    let nonce = nonce.ok_or(Error::InvalidCollection {
        id,
        reason: "missing name nonce",
    })?;
    Ok(secretbox::decrypt(
        &b64::decode(encrypted)?,
        &Nonce::try_from_slice(&b64::decode(nonce)?)?,
        key,
    )?)
}

#[derive(Clone, Serialize, Deserialize)]
pub struct Owner {
    pub id: i64,
    #[serde(flatten)]
    pub extra: serde_json::Map<String, serde_json::Value>,
}

#[derive(Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct File {
    pub id: i64,
    #[serde(rename = "collectionID")]
    pub collection_id: i64,
    #[serde(rename = "ownerID")]
    pub owner_id: i64,
    pub encrypted_key: String,
    pub key_decryption_nonce: String,
    pub file: FileAttributes,
    pub metadata: FileAttributes,
    pub is_deleted: bool,
    pub updation_time: i64,
    pub magic_metadata: Option<EncryptedMetadata>,
    pub pub_magic_metadata: Option<EncryptedMetadata>,
    #[serde(flatten)]
    pub extra: serde_json::Map<String, serde_json::Value>,
}

impl File {
    pub fn file_ref(&self) -> CollectionFileRef {
        CollectionFileRef {
            file_id: self.id,
            collection_id: self.collection_id,
        }
    }

    pub fn is_deleted(&self) -> bool {
        self.is_deleted || self.metadata.encrypted_data.as_deref() == Some("-")
    }

    pub fn moderation_status(&self) -> Option<&str> {
        self.extra.get("moderationStatus")?.as_str()
    }

    pub fn collection_added_at(&self) -> Option<i64> {
        self.extra.get("collectionAddedAt")?.as_i64()
    }

    pub fn thumbnail_decryption_header(&self) -> Option<&str> {
        self.extra
            .get("thumbnail")?
            .get("decryptionHeader")?
            .as_str()
    }

    pub fn file_size(&self) -> Option<i64> {
        self.extra.get("info")?.get("fileSize")?.as_i64()
    }

    pub fn open_key(&self, collection_key: &Key) -> Result<Key> {
        let bytes = secretbox::decrypt(
            &b64::decode(&self.encrypted_key)?,
            &Nonce::try_from_slice(&b64::decode(&self.key_decryption_nonce)?)?,
            collection_key,
        )?;
        Ok(Key::try_from_slice(&bytes)?)
    }
}

#[derive(Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FileAttributes {
    pub encrypted_data: Option<String>,
    pub decryption_header: String,
    #[serde(flatten)]
    pub extra: serde_json::Map<String, serde_json::Value>,
}

#[derive(Clone, Serialize, Deserialize)]
pub struct EncryptedMetadata {
    pub data: String,
    pub header: String,
    #[serde(flatten)]
    pub extra: serde_json::Map<String, serde_json::Value>,
}

impl EncryptedMetadata {
    pub fn version(&self) -> Option<i64> {
        self.extra.get("version")?.as_i64()
    }

    pub fn decrypt(&self, key: &Key) -> Result<Vec<u8>> {
        Ok(blob::decrypt(
            &b64::decode(&self.data)?,
            &Header::try_from_slice(&b64::decode(&self.header)?)?,
            key,
        )?)
    }
}

#[derive(Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TrashEntry {
    pub file: File,
    pub is_deleted: bool,
    pub is_restored: bool,
    pub delete_by: i64,
    pub created_at: i64,
    pub updated_at: i64,
    #[serde(flatten)]
    pub extra: serde_json::Map<String, serde_json::Value>,
}

#[cfg(test)]
mod tests;
