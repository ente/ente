use ente_collections::ShareableCollection;
use ente_core::{b64, crypto::Key, pq};
use flutter_rust_bridge::frb;

use crate::session::Session;

#[frb(non_opaque)]
pub enum CollectionsError {
    KeyNotShareable { message: String },
    Other { message: String },
}

impl From<ente_collections::Error> for CollectionsError {
    fn from(error: ente_collections::Error) -> Self {
        let message = ente_core::error::chain(&error);
        match error {
            ente_collections::Error::KeyNotShareable(_) => Self::KeyNotShareable { message },
            _ => Self::Other { message },
        }
    }
}

impl From<ente_core::crypto::Error> for CollectionsError {
    fn from(error: ente_core::crypto::Error) -> Self {
        ente_collections::Error::from(error).into()
    }
}

#[frb(non_opaque)]
pub struct StoredCollectionKey {
    pub collection_id: i64,
    pub owner_id: i64,
    pub encrypted_key: Option<String>,
    pub key_decryption_nonce: Option<String>,
    pub kek_encrypted_key: Option<String>,
    pub kek_key_decryption_nonce: Option<String>,
    pub pq_encrypted_key: Option<String>,
    pub pq_wrapped_encrypted_key: Option<String>,
}

#[frb(sync)]
pub fn open_collection_key(
    session: &Session,
    stored: StoredCollectionKey,
) -> Result<Vec<u8>, CollectionsError> {
    Ok(ente_collections::open_collection_key(
        session.as_ref(),
        ente_collections::StoredCollectionKey {
            collection_id: stored.collection_id,
            owner_id: stored.owner_id,
            encrypted_key: stored.encrypted_key.as_deref(),
            key_decryption_nonce: stored.key_decryption_nonce.as_deref(),
            kek_encrypted_key: stored.kek_encrypted_key.as_deref(),
            kek_key_decryption_nonce: stored.kek_key_decryption_nonce.as_deref(),
            pq_encrypted_key: stored.pq_encrypted_key.as_deref(),
            pq_wrapped_encrypted_key: stored.pq_wrapped_encrypted_key.as_deref(),
        },
    )?
    .as_bytes()
    .to_vec())
}

fn key(collection_key: &[u8]) -> Result<Key, CollectionsError> {
    Ok(Key::try_from_slice(collection_key)?)
}

#[frb(non_opaque)]
pub struct LockedCollectionKey {
    pub encrypted_key: String,
    pub key_decryption_nonce: String,
    pub kek_encrypted_key: String,
    pub kek_key_decryption_nonce: String,
}

#[frb(sync)]
pub fn lock_collection_key(
    session: &Session,
    collection_key: Vec<u8>,
) -> Result<LockedCollectionKey, CollectionsError> {
    let locked = ente_collections::lock_collection_key(session.as_ref(), &key(&collection_key)?)?;
    Ok(LockedCollectionKey {
        encrypted_key: locked.encrypted_key,
        key_decryption_nonce: locked.key_decryption_nonce,
        kek_encrypted_key: locked.kek_encrypted_key,
        kek_key_decryption_nonce: locked.kek_key_decryption_nonce,
    })
}

#[frb(sync)]
pub fn ensure_collection_key_shareable(
    session: &Session,
    collection_id: i64,
    collection_key: Vec<u8>,
    encrypted_name: Option<String>,
    name_decryption_nonce: Option<String>,
) -> Result<(), CollectionsError> {
    Ok(ente_collections::ensure_collection_key_shareable(
        session.as_ref(),
        ShareableCollection {
            id: collection_id,
            key: &key(&collection_key)?,
            encrypted_name: encrypted_name.as_deref(),
            name_decryption_nonce: name_decryption_nonce.as_deref(),
        },
    )?)
}

#[frb(non_opaque)]
pub struct EncryptedName {
    pub encrypted_name: String,
    pub name_decryption_nonce: String,
}

#[frb(non_opaque)]
pub struct OldFolderPath {
    pub name: String,
    pub encrypted_path: String,
    pub path_decryption_nonce: String,
}

#[frb(non_opaque)]
pub struct LockedFileKey {
    pub encrypted_key: String,
    pub key_decryption_nonce: String,
}

pub fn encrypt_plain_album_name(
    session: &Session,
    collection_key: Vec<u8>,
    name: Option<String>,
    encrypted_name: Option<String>,
    old_folders: Vec<OldFolderPath>,
    file_keys: Vec<LockedFileKey>,
) -> Result<Option<EncryptedName>, CollectionsError> {
    let old_folders: Vec<_> = old_folders
        .iter()
        .map(|folder| ente_collections::OldFolderPath {
            name: &folder.name,
            encrypted_path: &folder.encrypted_path,
            path_decryption_nonce: &folder.path_decryption_nonce,
        })
        .collect();
    let file_keys: Vec<_> = file_keys
        .iter()
        .map(|file| ente_collections::LockedFileKey {
            encrypted_key: &file.encrypted_key,
            key_decryption_nonce: &file.key_decryption_nonce,
        })
        .collect();
    Ok(ente_collections::encrypt_plain_album_name(
        session.as_ref(),
        ente_collections::PlainNamedAlbum {
            key: &key(&collection_key)?,
            name: name.as_deref(),
            encrypted_name: encrypted_name.as_deref(),
            old_folders: &old_folders,
            file_keys: &file_keys,
        },
    )
    .map(|name| EncryptedName {
        encrypted_name: b64::encode(&name.encrypted_data),
        name_decryption_nonce: b64::encode(name.nonce.as_bytes()),
    }))
}

#[frb(non_opaque)]
pub struct SealedCollectionKey {
    pub encrypted_key: Option<String>,
    pub pq_encrypted_key: Option<String>,
}

impl From<pq::SealedCopies> for SealedCollectionKey {
    fn from(sealed: pq::SealedCopies) -> Self {
        Self {
            encrypted_key: sealed.classical,
            pq_encrypted_key: sealed.pq,
        }
    }
}

#[frb(sync)]
pub fn seal_collection_key(
    session: &Session,
    collection_id: i64,
    collection_key: Vec<u8>,
    encrypted_name: Option<String>,
    name_decryption_nonce: Option<String>,
    recipient_public_key: String,
    recipient_pq_public_key: Option<String>,
) -> Result<SealedCollectionKey, CollectionsError> {
    Ok(ente_collections::seal_collection_key(
        session.as_ref(),
        ShareableCollection {
            id: collection_id,
            key: &key(&collection_key)?,
            encrypted_name: encrypted_name.as_deref(),
            name_decryption_nonce: name_decryption_nonce.as_deref(),
        },
        &pq::Recipient::new(&recipient_public_key, recipient_pq_public_key.as_deref())?,
    )?
    .into())
}

#[frb(sync)]
pub fn seal_collection_key_for_self(
    session: &Session,
    collection_id: i64,
    collection_key: Vec<u8>,
) -> Result<SealedCollectionKey, CollectionsError> {
    Ok(ente_collections::seal_collection_key_for_self(
        session.as_ref(),
        collection_id,
        &key(&collection_key)?,
    )?
    .into())
}
