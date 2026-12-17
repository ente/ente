use ente_collections::{client::EncryptedMetadata, lock_collection_key};
use ente_core::{
    Session, b64,
    crypto::{Key, SecretKey, blob, secretbox},
    http::ApiConfig,
};
use ente_photos::{
    collections::RemoteCollection,
    files::RemoteFile,
    sync::{self, Metadata},
};
use ente_test_support::TestResult;
use serde_json::json;

#[test]
fn collection_reuse_ignores_timestamps_but_tracks_metadata() -> TestResult {
    let session = Session::new(
        ApiConfig::new("http://localhost".into()),
        1,
        Key::generate(),
        Key::generate(),
        SecretKey::generate(),
        None,
    )?;
    let key = Key::generate();
    let locked = lock_collection_key(&session, &key)?;
    let mut remote: RemoteCollection = serde_json::from_value(json!({
        "id": 2, "owner": {"id": session.user_id}, "type": "album", "name": "Trip",
        "updationTime": 3,
        "kekEncryptedKey": locked.kek_encrypted_key,
        "kekKeyDecryptionNonce": locked.kek_key_decryption_nonce,
    }))?;
    let encrypt = |data: &[u8]| -> TestResult<EncryptedMetadata> {
        let encrypted = blob::encrypt(data, &key)?;
        Ok(EncryptedMetadata {
            data: b64::encode(&encrypted.encrypted_data),
            header: b64::encode(encrypted.decryption_header.as_bytes()),
            extra: Default::default(),
        })
    };
    remote.pub_magic_metadata = Some(encrypt(br#"{"caption":"Before"}"#)?);
    let Metadata::Opened { input_hash, .. } = sync::collection(&session, &remote, None)? else {
        panic!("expected decrypted album metadata");
    };

    remote.updation_time += 1;
    assert!(matches!(
        sync::collection(&session, &remote, Some(&input_hash))?,
        Metadata::Cached
    ));
    let updated = br#"{"caption":"After"}"#;
    remote.pub_magic_metadata = Some(encrypt(updated)?);
    let Metadata::Opened { documents, .. } =
        sync::collection(&session, &remote, Some(&input_hash))?
    else {
        panic!("expected updated album metadata");
    };
    assert_eq!(documents.public.as_deref(), Some(updated.as_slice()));
    Ok(())
}

#[test]
fn reuse_requires_the_same_collection_key_and_encrypted_metadata() -> TestResult {
    let collection_key = Key::generate();
    let file_key = Key::generate();
    let wrapped = secretbox::encrypt(file_key.as_bytes(), &collection_key);
    let original = br#"{"title":"a.jpg","hash":"original"}"#;
    let metadata = blob::encrypt(original, &file_key)?;
    let mut remote: RemoteFile = serde_json::from_value(json!({
        "id": 1, "ownerID": 2, "collectionID": 3, "updationTime": 4, "isDeleted": false,
        "encryptedKey": b64::encode(&wrapped.encrypted_data),
        "keyDecryptionNonce": b64::encode(wrapped.nonce.as_bytes()),
        "file": {"decryptionHeader": ""},
        "metadata": {
            "encryptedData": b64::encode(&metadata.encrypted_data),
            "decryptionHeader": b64::encode(metadata.decryption_header.as_bytes())
        }
    }))?;

    let Metadata::Opened {
        input_hash,
        key,
        documents,
    } = sync::file(&collection_key, &remote, None)?
    else {
        panic!("expected decrypted metadata");
    };
    assert_eq!(key.as_bytes(), file_key.as_bytes());
    assert_eq!(documents.original, original);

    remote.updation_time += 1;
    assert!(matches!(
        sync::file(&collection_key, &remote, Some(&input_hash))?,
        Metadata::Cached
    ));
    assert!(matches!(
        sync::file(&Key::generate(), &remote, Some(&input_hash))?,
        Metadata::Unreadable { .. }
    ));
    remote.metadata.encrypted_data = Some("!".into());
    assert!(matches!(
        sync::file(&collection_key, &remote, Some(&input_hash))?,
        Metadata::Unreadable { .. }
    ));
    Ok(())
}
