use std::collections::HashMap;

use ente_core::Session;
use ente_core::crypto::Key;
use serde_json::{Value, json};

use crate::ml_commit::{self, CLIP, Error, FACE, Result};
use crate::ml_data;
use crate::ml_db::{
    CLIP_EMBEDDING_DIMENSIONS, CLIP_ML_VERSION, ClipEmbedding, FACE_ML_VERSION, FaceRow,
};
use crate::ml_store::{self, MlStore};

pub struct CarryOver<'a> {
    pub local_id: i64,
    pub file_id: i64,
    pub key: &'a Key,
    pub faces: bool,
    pub clip: bool,
    pub existing: Option<&'a [u8]>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Coverage {
    pub local_id: i64,
    pub faces: bool,
    pub clip: bool,
}

#[derive(Debug)]
pub enum Carried {
    Stored { faces: bool, clip: bool },
    Incomplete,
    Unusable(Error),
    Failed(Error),
}

pub fn coverage(local_gallery: &MlStore, local_ids: &[i64]) -> Result<Vec<Coverage>> {
    let faces = local_gallery
        .db()
        .get_file_ids_with_usable_faces(local_ids, FACE_ML_VERSION)
        .map_err(ml_store::Error::from)?;
    let clips = Local::clips(local_gallery, local_ids)?;
    Ok(local_ids
        .iter()
        .map(|&local_id| Coverage {
            local_id,
            faces: faces.contains(&local_id),
            clip: clips.contains_key(&local_id),
        })
        .collect())
}

pub async fn carry_over(
    session: &Session,
    store: &MlStore,
    local_gallery: &MlStore,
    file: &CarryOver<'_>,
    client: &str,
) -> Result<Carried> {
    let local = match Local::load(local_gallery, &[file.local_id]) {
        Ok(local) => local,
        Err(error) => return Ok(Carried::Unusable(error)),
    };
    let faces = local.faces.get(&file.local_id).filter(|_| file.faces);
    let clip = local.clips.get(&file.local_id).filter(|_| file.clip);
    let wanted = file.faces || file.clip;
    if !wanted || (file.faces && faces.is_none()) || (file.clip && clip.is_none()) {
        return Ok(Carried::Incomplete);
    }
    let json = match remote_json(file, faces, clip, client) {
        Ok(json) => json,
        Err(Error::Missing(_)) => return Ok(Carried::Incomplete),
        Err(error) => return Ok(Carried::Unusable(error)),
    };
    let data = match ml_commit::read_back(file.file_id, &json, file.faces, file.clip) {
        Ok(data) => data,
        Err(error) => return Ok(Carried::Unusable(error)),
    };
    match ml_data::put(session, file.file_id, file.key, &json).await {
        Ok(()) => {}
        Err(ml_data::Error::TooLarge) => {
            return Ok(Carried::Unusable(ml_data::Error::TooLarge.into()));
        }
        Err(error) => return Ok(Carried::Failed(error.into())),
    }
    store.put_ml_data(&[data])?;
    Ok(Carried::Stored {
        faces: file.faces,
        clip: file.clip,
    })
}

fn remote_json(
    file: &CarryOver<'_>,
    faces: Option<&Vec<FaceRow>>,
    clip: Option<&ClipEmbedding>,
    client: &str,
) -> Result<Vec<u8>> {
    let mut parts = Vec::new();
    if let Some(faces) = faces {
        parts.push((FACE, face_part(file.file_id, faces)?));
    }
    if let Some(clip) = clip {
        parts.push((
            CLIP,
            json!({"embedding": numbers(&clip.embedding)?, "version": CLIP_ML_VERSION}),
        ));
    }
    ml_commit::merged(file.existing, parts, client, 0)
}

fn face_part(file_id: i64, faces: &[FaceRow]) -> Result<Value> {
    let first = faces.first().ok_or(Error::Missing(FACE))?;
    Ok(json!({
        "faces": faces
            .iter()
            .map(|face| face_json(file_id, face))
            .collect::<Result<Vec<_>>>()?,
        "version": FACE_ML_VERSION,
        "height": first.image_height,
        "width": first.image_width,
    }))
}

fn face_json(file_id: i64, face: &FaceRow) -> Result<Value> {
    let (_, rest) = face
        .face_id
        .split_once('_')
        .ok_or_else(|| Error::FaceId(face.face_id.clone()))?;
    Ok(json!({
        "faceID": format!("{file_id}_{rest}"),
        "embedding": numbers(&face.embedding)?,
        "detection": detection(&face.detection_json)
            .ok_or_else(|| Error::Detection(face.face_id.clone()))?,
        "score": number(face.score)?,
        "blur": number(face.blur)?,
    }))
}

fn detection(stored: &str) -> Option<Value> {
    let stored: Value = serde_json::from_str(stored).ok()?;
    let bounds = stored.get("box")?;
    let coordinate = |value: &Value, key: &str| value.get(key).and_then(Value::as_f64);
    let landmarks = stored
        .get("landmarks")?
        .as_array()?
        .iter()
        .map(|point| Some(json!({"x": coordinate(point, "x")?, "y": coordinate(point, "y")?})))
        .collect::<Option<Vec<_>>>()?;
    Some(json!({
        "box": {
            "x": coordinate(bounds, "x").or_else(|| coordinate(bounds, "xMin"))?,
            "y": coordinate(bounds, "y").or_else(|| coordinate(bounds, "yMin"))?,
            "width": coordinate(bounds, "width")?,
            "height": coordinate(bounds, "height")?,
        },
        "landmarks": landmarks,
    }))
}

fn number(value: f64) -> Result<f64> {
    value.is_finite().then_some(value).ok_or(Error::NotFinite)
}

fn numbers(values: &[f64]) -> Result<Vec<f64>> {
    values.iter().copied().map(number).collect()
}

struct Local {
    faces: HashMap<i64, Vec<FaceRow>>,
    clips: HashMap<i64, ClipEmbedding>,
}

impl Local {
    fn load(local_gallery: &MlStore, local_ids: &[i64]) -> Result<Self> {
        let mut faces: HashMap<i64, Vec<FaceRow>> = HashMap::new();
        for face in local_gallery
            .db()
            .get_faces_for_file_ids(local_ids, FACE_ML_VERSION)
            .map_err(ml_store::Error::from)?
        {
            if face.score >= 0.0 {
                faces.entry(face.file_id).or_default().push(face);
            }
        }
        let clips = Self::clips(local_gallery, local_ids)?;
        Ok(Self { faces, clips })
    }

    fn clips(local_gallery: &MlStore, local_ids: &[i64]) -> Result<HashMap<i64, ClipEmbedding>> {
        Ok(local_gallery
            .db()
            .get_clip_embeddings_for_file_ids(local_ids, CLIP_ML_VERSION)
            .map_err(ml_store::Error::from)?
            .into_iter()
            .filter(|clip| clip.embedding.len() == CLIP_EMBEDDING_DIMENSIONS)
            .map(|clip| (clip.file_id, clip))
            .collect())
    }
}

#[cfg(test)]
mod tests {
    use mockito::Server;

    use super::*;
    use crate::ml_data::tests::{mock_put, session, temporary_store, uploaded};
    use crate::ml_data::{MAX_DATA_BYTES, MlData};

    const CLIENT: &str = "io.ente.photos/1.2.3";
    const DETECTION: &str = r#"{"box":{"x":0.1,"y":0.2,"width":0.30000000000000004,"height":0.5},"landmarks":[{"x":0.2,"y":0.3},{"x":0.3,"y":0.3},{"x":0.25,"y":0.4},{"x":0.21,"y":0.5},{"x":0.29,"y":0.5}]}"#;
    const LEGACY_DETECTION: &str = r#"{"box":{"xMin":0,"yMin":0.25,"width":1,"height":0.5},"landmarks":[{"x":0,"y":1},{"x":0.5,"y":0.25}]}"#;
    const NO_FACE_DETECTION: &str =
        r#"{"box":{"x":0.0,"y":0.0,"width":0.0,"height":0.0},"landmarks":[]}"#;

    fn face(local_id: i64, face_id: &str, detection: &str, score: f64) -> FaceRow {
        FaceRow {
            file_id: local_id,
            face_id: face_id.to_owned(),
            detection_json: detection.to_owned(),
            embedding: vec![f64::from(0.1_f32), -0.25, f64::from(0.3_f32)],
            score,
            blur: 12.5,
            is_sideways: false,
            image_height: 3024,
            image_width: 4032,
            ml_version: FACE_ML_VERSION,
        }
    }

    fn clip(local_id: i64, dimensions: usize) -> ClipEmbedding {
        ClipEmbedding {
            file_id: local_id,
            embedding: vec![-0.125; dimensions],
            version: CLIP_ML_VERSION,
        }
    }

    fn local_gallery(faces: &[FaceRow], clips: &[ClipEmbedding]) -> (tempfile::TempDir, MlStore) {
        let (directory, store) = temporary_store();
        store.db().bulk_insert_faces(faces).unwrap();
        store.db().insert_clip_rows(clips).unwrap();
        (directory, store)
    }

    fn file<'a>(
        key: &'a Key,
        faces: bool,
        clip: bool,
        existing: Option<&'a [u8]>,
    ) -> CarryOver<'a> {
        CarryOver {
            local_id: 3,
            file_id: 70,
            key,
            faces,
            clip,
            existing,
        }
    }

    async fn carry_all(
        session: &Session,
        store: &MlStore,
        local_gallery: &MlStore,
        files: &[CarryOver<'_>],
    ) -> Vec<Carried> {
        let mut carried = Vec::new();
        for file in files {
            carried.push(
                carry_over(session, store, local_gallery, file, CLIENT)
                    .await
                    .unwrap(),
            );
        }
        carried
    }

    fn stored(store: &MlStore, file_id: i64) -> (Vec<FaceRow>, Vec<ClipEmbedding>) {
        (
            store
                .db()
                .get_faces_for_file_ids(&[file_id], FACE_ML_VERSION)
                .unwrap(),
            store
                .db()
                .get_clip_embeddings_for_file_ids(&[file_id], CLIP_ML_VERSION)
                .unwrap(),
        )
    }

    #[test]
    fn coverage_counts_only_usable_faces_and_full_clip_embeddings() {
        let (_directory, local_gallery) = local_gallery(
            &[
                face(3, "3_a", DETECTION, 0.5),
                face(4, "4_0_0_0_0", NO_FACE_DETECTION, -1.0),
                FaceRow {
                    ml_version: FACE_ML_VERSION + 1,
                    ..face(5, "5_a", DETECTION, 0.5)
                },
            ],
            &[clip(3, CLIP_EMBEDDING_DIMENSIONS), clip(4, 511)],
        );

        let covered = coverage(&local_gallery, &[3, 4, 5]).unwrap();

        assert_eq!(
            covered,
            [
                Coverage {
                    local_id: 3,
                    faces: true,
                    clip: true
                },
                Coverage {
                    local_id: 4,
                    faces: false,
                    clip: false
                },
                Coverage {
                    local_id: 5,
                    faces: false,
                    clip: false
                },
            ]
        );
    }

    #[tokio::test]
    async fn local_rows_are_uploaded_as_mobile_wrote_them_and_stored_as_hydration_reads_them() {
        let mut server = Server::new_async().await;
        let session = session(server.url());
        let (_online, store) = temporary_store();
        let (_local, local_gallery) = local_gallery(
            &[
                face(3, "3_a", DETECTION, 0.8),
                face(3, "3_b", LEGACY_DETECTION, 0.0),
                face(3, "3_c", DETECTION, -1.0),
            ],
            &[clip(3, CLIP_EMBEDDING_DIMENSIONS)],
        );
        let key = Key::generate();
        let (put, body) = mock_put(&mut server, 70, 1).await;

        let carried = carry_over(
            &session,
            &store,
            &local_gallery,
            &file(&key, true, true, None),
            CLIENT,
        )
        .await
        .unwrap();

        put.assert_async().await;
        assert!(matches!(
            carried,
            Carried::Stored {
                faces: true,
                clip: true
            }
        ));
        let json = uploaded(&body).open_json(&key).unwrap();
        let embedding = vec![f64::from(0.1_f32), -0.25, f64::from(0.3_f32)];
        assert_eq!(
            serde_json::from_slice::<Value>(&json).unwrap(),
            json!({
                "face": {
                    "faces": [
                        {
                            "faceID": "70_a",
                            "embedding": embedding,
                            "detection": serde_json::from_str::<Value>(DETECTION).unwrap(),
                            "score": 0.8,
                            "blur": 12.5,
                        },
                        {
                            "faceID": "70_b",
                            "embedding": embedding,
                            "detection": {
                                "box": {"x": 0.0, "y": 0.25, "width": 1.0, "height": 0.5},
                                "landmarks": [{"x": 0.0, "y": 1.0}, {"x": 0.5, "y": 0.25}],
                            },
                            "score": 0.0,
                            "blur": 12.5,
                        },
                    ],
                    "version": FACE_ML_VERSION,
                    "client": CLIENT,
                    "height": 3024,
                    "width": 4032,
                },
                "clip": {
                    "embedding": vec![-0.125; CLIP_EMBEDDING_DIMENSIONS],
                    "version": CLIP_ML_VERSION,
                    "client": CLIENT,
                },
            })
        );
        let hydrated = MlData::from_json(70, &json).unwrap();
        let (faces, clips) = stored(&store, 70);
        assert_eq!(Some(faces), hydrated.faces);
        assert_eq!(clips, Vec::from_iter(hydrated.clip));
    }

    #[tokio::test]
    async fn a_faceless_local_row_is_carried_over_as_the_no_face_entry() {
        let mut server = Server::new_async().await;
        let session = session(server.url());
        let (_online, store) = temporary_store();
        let no_face = FaceRow {
            embedding: Vec::new(),
            score: 0.0,
            blur: 0.0,
            image_height: 0,
            image_width: 0,
            ..face(3, "3_0_0_0_0", NO_FACE_DETECTION, 0.0)
        };
        let (_local, local_gallery) = local_gallery(&[no_face], &[]);
        let key = Key::generate();
        let existing = br#"{"clip":{"version":1,"client":"web","embedding":[]},"other":true}"#;
        let (put, body) = mock_put(&mut server, 70, 1).await;

        let carried = carry_over(
            &session,
            &store,
            &local_gallery,
            &file(&key, true, false, Some(existing)),
            CLIENT,
        )
        .await
        .unwrap();

        put.assert_async().await;
        assert!(matches!(
            carried,
            Carried::Stored {
                faces: true,
                clip: false
            }
        ));
        let json = uploaded(&body).open_json(&key).unwrap();
        let text = String::from_utf8(json.clone()).unwrap();
        assert!(text.contains(r#""clip":{"version":1,"client":"web","embedding":[]}"#));
        assert!(text.contains(r#""other":true"#));
        assert_eq!(
            serde_json::from_slice::<Value>(&json).unwrap()["face"],
            json!({
                "faces": [{
                    "faceID": "70_0_0_0_0",
                    "embedding": [],
                    "detection": serde_json::from_str::<Value>(NO_FACE_DETECTION).unwrap(),
                    "score": 0.0,
                    "blur": 0.0,
                }],
                "version": FACE_ML_VERSION,
                "client": CLIENT,
                "height": 0,
                "width": 0,
            })
        );
        let (faces, clips) = stored(&store, 70);
        assert_eq!(Some(faces), MlData::from_json(70, &json).unwrap().faces);
        assert!(clips.is_empty());
    }

    #[tokio::test]
    async fn a_file_is_carried_over_only_when_local_rows_and_the_remote_complete_it() {
        let mut server = Server::new_async().await;
        let session = session(server.url());
        let (_online, store) = temporary_store();
        let (_local, local_gallery) = local_gallery(&[face(3, "3_a", DETECTION, 0.8)], &[]);
        let key = Key::generate();
        let both = br#"{"face":{"version":1,"client":"web","width":1,"height":1,"faces":[]},"clip":{"version":1,"client":"web","embedding":[]}}"#;
        let put = server
            .mock("PUT", "/files/data")
            .expect(0)
            .create_async()
            .await;

        let files = [
            file(&key, true, true, None),
            file(&key, true, false, None),
            file(&key, false, true, Some(both)),
            file(&key, false, false, Some(both)),
            CarryOver {
                local_id: 9,
                ..file(&key, true, false, Some(both))
            },
        ];
        let carried = carry_all(&session, &store, &local_gallery, &files).await;

        put.assert_async().await;
        assert_eq!(carried.len(), files.len());
        assert!(
            carried
                .iter()
                .all(|outcome| matches!(outcome, Carried::Incomplete))
        );
        assert_eq!(stored(&store, 70), (Vec::new(), Vec::new()));
    }

    #[tokio::test]
    async fn unusable_local_rows_are_reported_without_uploading() {
        let mut server = Server::new_async().await;
        let session = session(server.url());
        let (_online, store) = temporary_store();
        let not_finite = FaceRow {
            embedding: vec![f64::NAN],
            ..face(6, "6_a", DETECTION, 0.5)
        };
        let placeholder =
            r#"{"box":{"x":0.1,"y":0.2,"width":0.3,"height":0.5},"landmarks":[{"x":0.5,"y":0.5}]}"#;
        let (_local, local_gallery) = local_gallery(
            &[
                face(4, "nofileid", DETECTION, 0.5),
                face(5, "5_a", r#"{"box":{"x":0.1}}"#, 0.5),
                not_finite,
                face(7, "7_a", placeholder, 0.5),
            ],
            &[4, 5, 6, 7].map(|local_id| clip(local_id, CLIP_EMBEDDING_DIMENSIONS)),
        );
        let key = Key::generate();
        let put = server
            .mock("PUT", "/files/data")
            .expect(0)
            .create_async()
            .await;

        let files = [4, 5, 6, 7].map(|local_id| CarryOver {
            local_id,
            file_id: local_id * 10,
            ..file(&key, true, true, None)
        });
        let carried = carry_all(&session, &store, &local_gallery, &files).await;

        put.assert_async().await;
        assert!(matches!(
            carried.as_slice(),
            [
                Carried::Unusable(Error::FaceId(_)),
                Carried::Unusable(Error::Detection(_)),
                Carried::Unusable(Error::NotFinite),
                Carried::Unusable(Error::Unreadable("face")),
            ]
        ));
        for file_id in [40, 50, 60, 70] {
            assert_eq!(stored(&store, file_id), (Vec::new(), Vec::new()));
        }
    }

    #[tokio::test]
    async fn an_unreadable_local_row_is_unusable_without_blocking_its_batch() {
        let mut server = Server::new_async().await;
        let session = session(server.url());
        let (_online, store) = temporary_store();
        let (local, local_gallery) = local_gallery(
            &[
                face(3, "3_a", DETECTION, 0.8),
                face(4, "4_a", DETECTION, 0.8),
            ],
            &[
                clip(3, CLIP_EMBEDDING_DIMENSIONS),
                clip(4, CLIP_EMBEDDING_DIMENSIONS),
            ],
        );
        rusqlite::Connection::open(local.path().join("ente.ml.db"))
            .unwrap()
            .execute(
                "UPDATE faces SET embedding = ?1 WHERE face_id = '3_a'",
                [vec![0x0A_u8, 0x03, 1, 2, 3]],
            )
            .unwrap();
        let key = Key::generate();
        let (put, _body) = mock_put(&mut server, 80, 1).await;

        let covered = coverage(&local_gallery, &[3, 4]).unwrap();
        let carried = carry_all(
            &session,
            &store,
            &local_gallery,
            &[
                file(&key, true, true, None),
                CarryOver {
                    local_id: 4,
                    file_id: 80,
                    ..file(&key, true, true, None)
                },
            ],
        )
        .await;

        put.assert_async().await;
        assert!(
            covered
                .iter()
                .all(|coverage| coverage.faces && coverage.clip)
        );
        assert!(matches!(carried[0], Carried::Unusable(Error::Store(_))));
        assert!(matches!(
            carried[1],
            Carried::Stored {
                faces: true,
                clip: true
            }
        ));
        assert_eq!(stored(&store, 70), (Vec::new(), Vec::new()));
        assert_eq!(stored(&store, 80).0.len(), 1);
    }

    #[tokio::test]
    async fn a_failed_upload_is_retried_later_and_a_too_large_merge_is_unusable() {
        let mut server = Server::new_async().await;
        let session = session(server.url());
        let (_online, store) = temporary_store();
        let (_local, local_gallery) = local_gallery(
            &[face(3, "3_a", DETECTION, 0.8)],
            &[clip(3, CLIP_EMBEDDING_DIMENSIONS)],
        );
        let key = Key::generate();
        let shell = r#"{"unknown":[]}"#;
        let padding = " ".repeat(MAX_DATA_BYTES - shell.len());
        let large = format!(r#"{{"unknown":[{padding}]}}"#);
        let put = server
            .mock("PUT", "/files/data")
            .with_status(500)
            .expect(1)
            .create_async()
            .await;

        let carried = carry_all(
            &session,
            &store,
            &local_gallery,
            &[
                file(&key, true, true, None),
                file(&key, true, true, Some(large.as_bytes())),
            ],
        )
        .await;

        put.assert_async().await;
        assert!(matches!(
            carried.as_slice(),
            [
                Carried::Failed(Error::Data(ml_data::Error::Http(error))),
                Carried::Unusable(Error::Data(ml_data::Error::TooLarge)),
            ] if error.status_code() == Some(500)
        ));
        assert_eq!(stored(&store, 70), (Vec::new(), Vec::new()));
    }
}
