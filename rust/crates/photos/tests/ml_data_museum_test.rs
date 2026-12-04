#![cfg(feature = "museum")]

use std::io::Write;

use ente_core::{
    Session, b64,
    crypto::{Key, blob},
};
use ente_photos::ml_data::{self, HydrateError, Hydrated, MlData, Wanted};
use ente_photos::ml_db::CLIP_EMBEDDING_DIMENSIONS;
use ente_photos::ml_store::{Index, MlStore};
use ente_test_support::{Museum, TestResult, account_fixture, photos_fixture};
use flate2::{Compression, write::GzEncoder};
use serde_json::{Value, json};

#[test]
fn ml_data_against_museum() -> TestResult {
    Museum::run(|museum| tokio::runtime::Runtime::new()?.block_on(run(museum)))
}

async fn run(museum: &Museum) -> TestResult {
    let session = account_fixture::create_account(museum.endpoint(), "ml-data")
        .await?
        .session(museum.endpoint(), "ente-photos-ml-data-e2e")?;

    let empty = ml_data::diff(&session, 0).await?;
    assert!(empty.changes.is_empty());
    assert_eq!(empty.cursor, 0);
    assert!(!empty.has_more);

    let (album, album_key) = photos_fixture::create_album(&session, "ML").await?;
    let (indexed, indexed_key) =
        photos_fixture::upload_file(&session, album, &album_key, b"indexed", "indexed.jpg", None)
            .await?;
    let (pending, pending_key) =
        photos_fixture::upload_file(&session, album, &album_key, b"pending", "pending.jpg", None)
            .await?;

    let first = ml_json(indexed, "first");
    put(&session, indexed, &indexed_key, &first).await?;
    let page = ml_data::diff(&session, 0).await?;
    assert!(!page.has_more);
    let [change] = page.changes.as_slice() else {
        panic!("expected one change, got {}", page.changes.len());
    };
    assert_eq!((change.file_id, change.deleted), (indexed, false));
    assert!(change.size > 0);
    assert_eq!(page.cursor, change.updated_at);

    let fetched = ml_data::fetch(&session, &[indexed, pending]).await?;
    assert_eq!(fetched.missing, [pending]);
    assert!(fetched.failed.is_empty());
    let [sealed] = fetched.found.as_slice() else {
        panic!("expected one sealed entry, got {}", fetched.found.len());
    };
    assert_eq!(sealed.file_id, indexed);
    let data = sealed.open(&indexed_key)?;
    assert_eq!(
        data,
        MlData::from_json(indexed, first.to_string().as_bytes())?
    );
    assert!(sealed.open(&album_key).is_err());

    let directory = tempfile::tempdir()?;
    let store = MlStore::open(directory.path().join("ente.ml.db"))?;
    store.fill_clip_index(false)?;
    store.put_ml_data(&[data])?;
    assert_eq!(face_ids(&store, indexed)?, [format!("{indexed}_first")]);
    assert!(store.contains(Index::Clip, &indexed.to_string())?);

    put(&session, indexed, &indexed_key, &ml_json(indexed, "second")).await?;
    let next = ml_data::diff(&session, page.cursor).await?;
    let changed: Vec<i64> = next.changes.iter().map(|change| change.file_id).collect();
    assert_eq!(changed, [indexed]);
    assert!(next.cursor > page.cursor);
    let refetched = ml_data::fetch(&session, &changed).await?;
    let data = refetched
        .found
        .iter()
        .map(|sealed| sealed.open(&indexed_key))
        .collect::<Result<Vec<_>, _>>()?;
    store.put_ml_data(&data)?;
    assert_eq!(face_ids(&store, indexed)?, [format!("{indexed}_second")]);

    let caught_up = ml_data::diff(&session, next.cursor).await?;
    assert!(caught_up.changes.is_empty());
    assert_eq!(caught_up.cursor, next.cursor);

    let fresh_directory = tempfile::tempdir()?;
    let fresh = MlStore::open(fresh_directory.path().join("ente.ml.db"))?;
    let wanted = [
        Wanted {
            file_id: indexed,
            key: Some(&indexed_key),
            faces: true,
            clip: true,
        },
        Wanted {
            file_id: pending,
            key: Some(&pending_key),
            faces: true,
            clip: true,
        },
    ];
    let hydrated = ml_data::hydrate(&session, &fresh, &wanted).await?;
    assert!(
        matches!(
            hydrated.as_slice(),
            [
                (
                    found,
                    Hydrated::Found {
                        stored_faces: true,
                        stored_clip: true,
                        json: None,
                    },
                ),
                (absent, Hydrated::Absent),
            ] if *found == indexed && *absent == pending
        ),
        "{hydrated:?}"
    );
    assert_eq!(face_ids(&fresh, indexed)?, [format!("{indexed}_second")]);
    assert!(
        fresh
            .db()
            .clip_indexed_file_with_version()?
            .contains_key(&indexed)
    );

    let stranger = account_fixture::create_account(museum.endpoint(), "ml-data-stranger")
        .await?
        .session(museum.endpoint(), "ente-photos-ml-data-e2e")?;
    let (stranger_album, stranger_album_key) =
        photos_fixture::create_album(&stranger, "Elsewhere").await?;
    let (foreign, _) = photos_fixture::upload_file(
        &stranger,
        stranger_album,
        &stranger_album_key,
        b"foreign",
        "foreign.jpg",
        None,
    )
    .await?;
    let with_foreign = [
        Wanted {
            file_id: indexed,
            key: Some(&indexed_key),
            faces: true,
            clip: true,
        },
        Wanted {
            file_id: foreign,
            key: None,
            faces: true,
            clip: true,
        },
    ];
    let refused = ml_data::hydrate(&session, &fresh, &with_foreign).await;
    assert!(
        matches!(
            &refused,
            Err(HydrateError::Download(ml_data::Error::Http(error)))
                if error.status_code() == Some(403)
        ),
        "{refused:?}"
    );
    Ok(())
}

fn ml_json(file_id: i64, face: &str) -> Value {
    let mut clip = vec![0.0; CLIP_EMBEDDING_DIMENSIONS];
    clip[0] = 1.0;
    json!({
        "face": {
            "version": 1,
            "client": "ente-photos-ml-data-e2e",
            "width": 4000,
            "height": 3000,
            "faces": [{
                "faceID": format!("{file_id}_{face}"),
                "embedding": [0.5, 0.25],
                "score": 0.9,
                "blur": 120.0,
                "detection": {
                    "box": {"x": 0.1, "y": 0.2, "width": 0.3, "height": 0.4},
                    "landmarks": [
                        {"x": 0.3, "y": 0.3},
                        {"x": 0.7, "y": 0.3},
                        {"x": 0.5, "y": 0.5},
                        {"x": 0.35, "y": 0.7},
                        {"x": 0.65, "y": 0.7},
                    ],
                },
            }],
        },
        "clip": {
            "version": 1,
            "client": "ente-photos-ml-data-e2e",
            "embedding": clip,
        },
    })
}

fn face_ids(store: &MlStore, file_id: i64) -> TestResult<Vec<String>> {
    Ok(store
        .db()
        .get_faces_for_given_file_id(file_id)?
        .into_iter()
        .map(|face| face.face_id)
        .collect())
}

async fn put(session: &Session, file_id: i64, key: &Key, data: &Value) -> TestResult {
    let mut encoder = GzEncoder::new(Vec::new(), Compression::default());
    encoder.write_all(data.to_string().as_bytes())?;
    let encrypted = blob::encrypt(&encoder.finish()?, key)?;
    session
        .api
        .put("/files/data")
        .json(&json!({
            "fileID": file_id,
            "type": "mldata",
            "encryptedData": b64::encode(&encrypted.encrypted_data),
            "decryptionHeader": b64::encode(encrypted.decryption_header.as_bytes()),
        }))
        .send()
        .await?
        .error_for_code()
        .await?;
    Ok(())
}
