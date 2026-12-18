use ente_collections::client::EncryptedMetadata;
use ente_core::{
    Session, b64,
    crypto::{Key, hash},
};
use serde_json::{Value, json};

use crate::{
    collections::{self, RemoteCollection},
    files::{self, RemoteFile},
    source::Documents,
};

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error(transparent)]
    Encode(#[from] serde_json::Error),
    #[error(transparent)]
    Hash(#[from] ente_core::crypto::Error),
    #[error(transparent)]
    Open(#[from] files::Error),
}

pub enum Metadata {
    Cached,
    Opened {
        input_hash: String,
        key: Key,
        documents: Documents,
    },
    Unreadable {
        input_hash: String,
        error: files::Error,
    },
}

pub fn collection(
    session: &Session,
    remote: &RemoteCollection,
    cached_hash: Option<&str>,
) -> Result<Metadata, Error> {
    let parent_key = if remote.owner.id == session.user_id {
        session.master_key.as_bytes().as_slice()
    } else {
        session.secret_key.as_bytes().as_slice()
    };
    let input = json!({
        "encryptedKey": remote.encrypted_key,
        "keyDecryptionNonce": remote.key_decryption_nonce,
        "kekEncryptedKey": remote.kek_encrypted_key,
        "kekKeyDecryptionNonce": remote.kek_key_decryption_nonce,
        "pqEncryptedKey": remote.pq_encrypted_key,
        "pqWrappedEncryptedKey": remote.pq_wrapped_encrypted_key,
        "name": remote.name,
        "encryptedName": remote.encrypted_name,
        "nameDecryptionNonce": remote.name_decryption_nonce,
        "magicMetadata": encrypted(remote.magic_metadata.as_ref()),
        "pubMagicMetadata": encrypted(remote.pub_magic_metadata.as_ref()),
        "sharedMagicMetadata": encrypted(remote.shared_magic_metadata.as_ref()),
    });
    decode(input, parent_key, cached_hash, || {
        collections::decrypt(remote, session).map_err(Into::into)
    })
}

pub fn file(
    collection_key: &Key,
    remote: &RemoteFile,
    cached_hash: Option<&str>,
) -> Result<Metadata, Error> {
    let input = json!({
        "encryptedKey": remote.encrypted_key,
        "keyDecryptionNonce": remote.key_decryption_nonce,
        "metadata": {
            "encryptedData": remote.metadata.encrypted_data,
            "decryptionHeader": remote.metadata.decryption_header,
        },
        "magicMetadata": encrypted(remote.magic_metadata.as_ref()),
        "pubMagicMetadata": encrypted(remote.pub_magic_metadata.as_ref()),
    });
    decode(input, collection_key.as_bytes(), cached_hash, || {
        files::decrypt(remote, collection_key)
    })
}

fn encrypted(metadata: Option<&EncryptedMetadata>) -> Option<Value> {
    metadata.map(|m| json!({"data": m.data, "header": m.header}))
}

fn decode(
    input: Value,
    parent_key: &[u8],
    cached_hash: Option<&str>,
    decrypt: impl FnOnce() -> Result<(Key, Documents), files::Error>,
) -> Result<Metadata, Error> {
    let input_hash = b64::encode(&hash::hash(
        &serde_json::to_vec(&input)?,
        Some(32),
        Some(parent_key),
    )?);

    if cached_hash == Some(&input_hash) {
        return Ok(Metadata::Cached);
    }
    match decrypt() {
        Ok((key, documents)) => Ok(Metadata::Opened {
            input_hash,
            key,
            documents,
        }),
        Err(error) if is_record_failure(&error) => Ok(Metadata::Unreadable { input_hash, error }),
        Err(error) => Err(error.into()),
    }
}

fn is_record_failure(error: &files::Error) -> bool {
    use ente_collections::Error as CollectionError;
    use files::Error;
    match error {
        Error::Base64(_)
        | Error::Collections(
            CollectionError::Decode(_)
            | CollectionError::MissingEncryptedKey
            | CollectionError::MissingKeyDecryptionNonce
            | CollectionError::InvalidCollection { .. },
        ) => true,
        Error::Crypto(error) | Error::Collections(CollectionError::Crypto(error)) => {
            decryption_failure(error)
        }
        _ => false,
    }
}

fn decryption_failure(error: &ente_core::crypto::Error) -> bool {
    use ente_core::crypto::Error::*;
    matches!(
        error,
        InvalidKeyLength { .. }
            | InvalidNonceLength { .. }
            | InvalidHeaderLength { .. }
            | CiphertextTooShort { .. }
            | DecryptionFailed
            | StreamPullFailed
            | StreamTruncated
            | StreamTrailingData
            | SealedBoxOpenFailed
    )
}
