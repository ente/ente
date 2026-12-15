#![cfg(feature = "museum")]

use ente_core::crypto::Key;
use ente_photos::ml_carry_over::{self, Carried, CarryOver};
use ente_photos::ml_commit::{self, Indexed, IndexedFace, Upload};
use ente_photos::ml_data::{self, Hydrated, MlData, Wanted};
use ente_photos::ml_db::{
    CLIP_EMBEDDING_DIMENSIONS, CLIP_ML_VERSION, ClipEmbedding, FACE_ML_VERSION, FaceRow,
};
use ente_photos::ml_store::{Index, MlStore};
use ente_test_support::{Museum, TestResult, account_fixture, photos_fixture};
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
    ml_data::put(
        &session,
        indexed,
        &indexed_key,
        first.to_string().as_bytes(),
    )
    .await?;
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

    let second = ml_json(indexed, "second").to_string();
    ml_data::put(&session, indexed, &indexed_key, second.as_bytes()).await?;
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

    let committing_directory = tempfile::tempdir()?;
    let committing = MlStore::open(committing_directory.path().join("ente.ml.db"))?;
    let analysed = Indexed {
        file_id: pending,
        width: 640,
        height: 480,
        faces: Some(vec![IndexedFace {
            face_id: format!("{pending}_10000_20000_40000_70000"),
            box_xyxy: [0.1, 0.2, 0.4, 0.7],
            landmarks: vec![
                [0.2, 0.3],
                [0.3, 0.3],
                [0.25, 0.4],
                [0.21, 0.5],
                [0.29, 0.5],
            ],
            score: 0.81,
            blur: 123.4,
            embedding: vec![0.07; 192],
        }]),
        clip: Some(vec![0.03; CLIP_EMBEDDING_DIMENSIONS]),
    };
    ml_commit::commit(
        &session,
        &committing,
        &analysed,
        &upload(&pending_key, None),
    )
    .await?;
    let other_directory = tempfile::tempdir()?;
    let other = MlStore::open(other_directory.path().join("ente.ml.db"))?;
    let hydrated = ml_data::hydrate(
        &session,
        &other,
        &[Wanted {
            file_id: pending,
            key: Some(&pending_key),
            faces: true,
            clip: true,
        }],
    )
    .await?;
    assert!(
        matches!(
            hydrated.as_slice(),
            [(
                file_id,
                Hydrated::Found {
                    stored_faces: true,
                    stored_clip: true,
                    json: None,
                },
            )] if *file_id == pending
        ),
        "{hydrated:?}"
    );
    assert_eq!(rows(&other, pending)?, rows(&committing, pending)?);
    assert_eq!(rows(&committing, pending)?.1.len(), 1);

    let (clip_later, clip_later_key) = photos_fixture::upload_file(
        &session,
        album,
        &album_key,
        b"clip later",
        "clip-later.jpg",
        None,
    )
    .await?;
    let mut faces_only = ml_json(clip_later, "remote");
    faces_only
        .as_object_mut()
        .ok_or("the ML data is an object")?
        .remove("clip");
    ml_data::put(
        &session,
        clip_later,
        &clip_later_key,
        faces_only.to_string().as_bytes(),
    )
    .await?;
    let wanted = [Wanted {
        file_id: clip_later,
        key: Some(&clip_later_key),
        faces: true,
        clip: true,
    }];
    let hydrated = ml_data::hydrate(&session, &committing, &wanted).await?;
    let [
        (
            _,
            Hydrated::Found {
                json: Some(existing),
                ..
            },
        ),
    ] = hydrated.as_slice()
    else {
        panic!("expected the faces-only data back, got {hydrated:?}");
    };
    let clip_only = Indexed {
        file_id: clip_later,
        faces: None,
        ..analysed
    };
    ml_commit::commit(
        &session,
        &committing,
        &clip_only,
        &upload(&clip_later_key, Some(existing.as_slice())),
    )
    .await?;
    let refreshed_directory = tempfile::tempdir()?;
    let refreshed = MlStore::open(refreshed_directory.path().join("ente.ml.db"))?;
    ml_data::hydrate(&session, &refreshed, &wanted).await?;
    let (faces, clips) = rows(&refreshed, clip_later)?;
    assert_eq!(
        faces,
        MlData::from_json(clip_later, faces_only.to_string().as_bytes())?
            .faces
            .ok_or("the remote faces are readable")?
    );
    assert_eq!(clips.len(), 1);
    assert_eq!(
        rows(&refreshed, clip_later)?,
        rows(&committing, clip_later)?
    );

    let (carried, carried_key) =
        photos_fixture::upload_file(&session, album, &album_key, b"carried", "carried.jpg", None)
            .await?;
    let local_gallery_directory = tempfile::tempdir()?;
    let local_gallery = MlStore::open(local_gallery_directory.path().join("ente.ml.offline.db"))?;
    local_gallery.db().bulk_insert_faces(&[FaceRow {
        file_id: 5,
        face_id: "5_31415_27182_77777_66666".to_owned(),
        detection_json: r#"{"box":{"xMin":0.1,"yMin":0.2,"width":0.3,"height":0.4},"landmarks":[{"x":0.3,"y":0.3},{"x":0.7,"y":0.3},{"x":0.5,"y":0.5},{"x":0.35,"y":0.7},{"x":0.65,"y":0.7}]}"#.to_owned(),
        embedding: vec![0.07; 192],
        score: 0.81,
        blur: 123.4,
        is_sideways: false,
        image_height: 3024,
        image_width: 4032,
        ml_version: FACE_ML_VERSION,
    }])?;
    local_gallery.db().insert_clip_rows(&[ClipEmbedding {
        file_id: 5,
        embedding: vec![0.03; CLIP_EMBEDDING_DIMENSIONS],
        version: CLIP_ML_VERSION,
    }])?;
    let outcome = ml_carry_over::carry_over(
        &session,
        &committing,
        &local_gallery,
        &CarryOver {
            local_id: 5,
            file_id: carried,
            key: &carried_key,
            faces: true,
            clip: true,
            existing: None,
        },
        "ente-photos-ml-carry-over-e2e",
    )
    .await?;
    assert!(
        matches!(
            outcome,
            Carried::Stored {
                faces: true,
                clip: true
            }
        ),
        "{outcome:?}"
    );
    let carried_directory = tempfile::tempdir()?;
    let carried_store = MlStore::open(carried_directory.path().join("ente.ml.db"))?;
    ml_data::hydrate(
        &session,
        &carried_store,
        &[Wanted {
            file_id: carried,
            key: Some(&carried_key),
            faces: true,
            clip: true,
        }],
    )
    .await?;
    let (faces, clips) = rows(&carried_store, carried)?;
    assert_eq!(
        faces
            .iter()
            .map(|face| face.face_id.as_str())
            .collect::<Vec<_>>(),
        [format!("{carried}_31415_27182_77777_66666")]
    );
    assert_eq!(clips.len(), 1);
    assert_eq!(rows(&carried_store, carried)?, rows(&committing, carried)?);

    let stranger = account_fixture::create_account(museum.endpoint(), "ml-data-stranger")
        .await?
        .session(museum.endpoint(), "ente-photos-ml-data-e2e")?;
    let (stranger_album, stranger_album_key) =
        photos_fixture::create_album(&stranger, "Elsewhere").await?;
    let (foreign, foreign_key) = photos_fixture::upload_file(
        &stranger,
        stranger_album,
        &stranger_album_key,
        b"foreign",
        "foreign.jpg",
        None,
    )
    .await?;
    ml_data::put(
        &stranger,
        foreign,
        &foreign_key,
        ml_json(foreign, "private").to_string().as_bytes(),
    )
    .await?;
    for payload in [
        json!({"fileIDs": [indexed, foreign], "type": "mldata"}),
        json!({"fileIDs": [indexed, foreign], "type": "vid_preview", "allowPartial": true}),
    ] {
        let response = session
            .api
            .post("/files/data/fetch")
            .json(&payload)
            .send()
            .await?;
        assert_eq!(response.status(), 403);
    }

    let write = ml_data::put(&session, foreign, &foreign_key, b"{}").await;
    assert!(matches!(write, Err(ml_data::Error::Http(error)) if error.status_code() == Some(403)));
    let single = session
        .api
        .get("/files/data/fetch")
        .query(&[
            ("fileID", foreign.to_string()),
            ("type", "mldata".to_owned()),
        ])
        .send()
        .await?;
    assert_eq!(single.status(), 403);

    let denied = ml_data::fetch(&session, &[foreign, -1]).await?;
    assert_eq!(denied.failed, [foreign, -1]);
    assert!(denied.found.is_empty() && denied.missing.is_empty());
    let with_foreign = [
        Wanted {
            file_id: indexed,
            key: Some(&indexed_key),
            faces: true,
            clip: true,
        },
        Wanted {
            file_id: foreign,
            key: Some(&foreign_key),
            faces: true,
            clip: true,
        },
    ];
    let hydrated = ml_data::hydrate(&session, &fresh, &with_foreign).await?;
    assert!(
        matches!(
            hydrated.as_slice(),
            [(found, Hydrated::Found { .. }), (denied, Hydrated::Unavailable)]
                if *found == indexed && *denied == foreign
        ),
        "{hydrated:?}"
    );
    assert!(face_ids(&fresh, foreign)?.is_empty());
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

fn upload<'a>(key: &'a Key, existing: Option<&'a [u8]>) -> Upload<'a> {
    Upload {
        key,
        existing,
        client: "ente-photos-ml-commit-e2e",
        flags: 1,
    }
}

fn rows(store: &MlStore, file_id: i64) -> TestResult<(Vec<FaceRow>, Vec<ClipEmbedding>)> {
    Ok((
        store
            .db()
            .get_faces_for_file_ids(&[file_id], FACE_ML_VERSION)?,
        store
            .db()
            .get_clip_embeddings_for_file_ids(&[file_id], CLIP_ML_VERSION)?,
    ))
}

fn face_ids(store: &MlStore, file_id: i64) -> TestResult<Vec<String>> {
    Ok(store
        .db()
        .get_faces_for_given_file_id(file_id)?
        .into_iter()
        .map(|face| face.face_id)
        .collect())
}
