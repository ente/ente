use ente_core::{
    b64,
    crypto::{Key, blob, secretbox},
};
use ente_photos::{
    files::RemoteFile,
    sync::{self, Metadata},
};
use serde_json::json;

#[test]
fn reuse_requires_the_same_collection_key_and_encrypted_metadata()
-> Result<(), Box<dyn std::error::Error>> {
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
