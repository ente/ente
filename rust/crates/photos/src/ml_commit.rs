use std::collections::BTreeMap;

use ente_core::Session;
use ente_core::crypto::Key;
use serde_json::value::{RawValue, to_raw_value};
use serde_json::{Value, json};

use crate::ml_data::{self, MlData};
use crate::ml_db::{CLIP_ML_VERSION, FACE_ML_VERSION};
use crate::ml_store::{self, MlStore};

pub(crate) const FACE: &str = "face";
pub(crate) const CLIP: &str = "clip";

pub struct Indexed {
    pub file_id: i64,
    pub width: i64,
    pub height: i64,
    pub faces: Option<Vec<IndexedFace>>,
    pub clip: Option<Vec<f32>>,
}

pub struct IndexedFace {
    pub face_id: String,
    pub box_xyxy: [f32; 4],
    pub landmarks: Vec<[f32; 2]>,
    pub score: f32,
    pub blur: f32,
    pub embedding: Vec<f32>,
}

pub struct Upload<'a> {
    pub key: &'a Key,
    pub existing: Option<&'a [u8]>,
    pub client: &'a str,
    pub flags: i64,
}

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("the ML result has a number that is not finite")]
    NotFinite,
    #[error("the ML data has no {0} part")]
    Missing(&'static str),
    #[error("the {0} part of the ML data would not be read back")]
    Unreadable(&'static str),
    #[error("the face ID {0} does not start with a file ID")]
    FaceId(String),
    #[error("the stored detection of face {0} is not readable")]
    Detection(String),
    #[error(transparent)]
    Json(#[from] serde_json::Error),
    #[error(transparent)]
    Data(#[from] ml_data::Error),
    #[error(transparent)]
    Store(#[from] ml_store::Error),
}

pub type Result<T> = std::result::Result<T, Error>;

pub async fn commit(
    session: &Session,
    store: &MlStore,
    indexed: &Indexed,
    upload: &Upload<'_>,
) -> Result<()> {
    let json = indexed.remote_json(upload)?;
    let data = indexed.read_back(&json)?;
    ml_data::put(session, indexed.file_id, upload.key, &json).await?;
    store.put_ml_data(&[data])?;
    Ok(())
}

pub fn store_locally(store: &MlStore, indexed: &Indexed) -> Result<()> {
    let parts: BTreeMap<&str, Value> = indexed.parts()?.into_iter().collect();
    let data = indexed.read_back(&serde_json::to_vec(&parts)?)?;
    store.put_ml_data(&[data])?;
    Ok(())
}

impl Indexed {
    fn parts(&self) -> Result<Vec<(&'static str, Value)>> {
        let mut parts = Vec::new();
        if let Some(faces) = &self.faces {
            parts.push((FACE, self.face_part(faces)?));
        }
        if let Some(clip) = &self.clip {
            parts.push((
                CLIP,
                json!({"embedding": numbers(clip)?, "version": CLIP_ML_VERSION}),
            ));
        }
        Ok(parts)
    }

    fn face_part(&self, faces: &[IndexedFace]) -> Result<Value> {
        let faces = if faces.is_empty() {
            vec![self.no_face()]
        } else {
            faces.iter().map(IndexedFace::json).collect::<Result<_>>()?
        };
        Ok(json!({
            "faces": faces,
            "version": FACE_ML_VERSION,
            "height": self.height,
            "width": self.width,
        }))
    }

    fn no_face(&self) -> Value {
        json!({
            "faceID": format!("{}_0_0_0_0", self.file_id),
            "embedding": [],
            "detection": {
                "box": {"x": 0.0, "y": 0.0, "width": 0.0, "height": 0.0},
                "landmarks": [],
            },
            "score": 0.0,
            "blur": 0.0,
        })
    }

    fn remote_json(&self, upload: &Upload<'_>) -> Result<Vec<u8>> {
        merged(upload.existing, self.parts()?, upload.client, upload.flags)
    }

    fn read_back(&self, json: &[u8]) -> Result<MlData> {
        read_back(
            self.file_id,
            json,
            self.faces.is_some(),
            self.clip.is_some(),
        )
    }
}

pub(crate) fn merged(
    existing: Option<&[u8]>,
    parts: Vec<(&'static str, Value)>,
    client: &str,
    flags: i64,
) -> Result<Vec<u8>> {
    let mut data: BTreeMap<String, Box<RawValue>> = match existing {
        Some(existing) => serde_json::from_slice(existing)?,
        None => BTreeMap::new(),
    };
    for (name, mut part) in parts {
        part["client"] = client.into();
        if flags != 0 {
            part["flags"] = flags.into();
        }
        data.insert(name.to_owned(), to_raw_value(&part)?);
    }
    for name in [FACE, CLIP] {
        if data.get(name).is_none_or(|part| part.get() == "null") {
            return Err(Error::Missing(name));
        }
    }
    Ok(serde_json::to_vec(&data)?)
}

pub(crate) fn read_back(file_id: i64, json: &[u8], faces: bool, clip: bool) -> Result<MlData> {
    let data = MlData::from_json(file_id, json)?;
    Ok(MlData {
        file_id,
        faces: faces
            .then(|| data.faces.ok_or(Error::Unreadable(FACE)))
            .transpose()?,
        clip: clip
            .then(|| data.clip.ok_or(Error::Unreadable(CLIP)))
            .transpose()?,
    })
}

impl IndexedFace {
    fn json(&self) -> Result<Value> {
        let [x_min, y_min, x_max, y_max] = self.box_xyxy.map(unit);
        let landmarks: Vec<Value> = self
            .landmarks
            .iter()
            .map(|[x, y]| json!({"x": unit(*x), "y": unit(*y)}))
            .collect();
        Ok(json!({
            "faceID": self.face_id,
            "embedding": numbers(&self.embedding)?,
            "detection": {
                "box": {"x": x_min, "y": y_min, "width": x_max - x_min, "height": y_max - y_min},
                "landmarks": landmarks,
            },
            "score": number(self.score)?,
            "blur": number(self.blur)?,
        }))
    }
}

fn unit(value: f32) -> f64 {
    if value.is_nan() || value > 1.0 {
        1.0
    } else if value > 0.0 {
        f64::from(value)
    } else {
        0.0
    }
}

fn number(value: f32) -> Result<f64> {
    if value.is_finite() {
        Ok(f64::from(value))
    } else {
        Err(Error::NotFinite)
    }
}

fn numbers(values: &[f32]) -> Result<Vec<f64>> {
    values.iter().copied().map(number).collect()
}

#[cfg(test)]
mod tests {
    use mockito::Server;

    use super::*;
    use crate::ml_data::MAX_DATA_BYTES;
    use crate::ml_data::tests::{mock_put, session, temporary_store, uploaded};
    use crate::ml_db::{CLIP_EMBEDDING_DIMENSIONS, ClipEmbedding, FaceRow};

    const CLIENT: &str = "io.ente.photos/1.2.3";

    fn face(face_id: &str) -> IndexedFace {
        IndexedFace {
            face_id: face_id.to_owned(),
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
            embedding: vec![0.1, -0.2, 0.3],
        }
    }

    fn clip() -> Vec<f32> {
        [0.1, -0.3].repeat(CLIP_EMBEDDING_DIMENSIONS / 2)
    }

    fn indexed(faces: Option<Vec<IndexedFace>>, clip: Option<Vec<f32>>) -> Indexed {
        Indexed {
            file_id: 7,
            width: 4032,
            height: 3024,
            faces,
            clip,
        }
    }

    fn upload<'a>(key: &'a Key, existing: Option<&'a [u8]>) -> Upload<'a> {
        Upload {
            key,
            existing,
            client: CLIENT,
            flags: 3,
        }
    }

    fn wide(values: &[f32]) -> Vec<f64> {
        values.iter().copied().map(f64::from).collect()
    }

    fn remote(indexed: &Indexed, existing: Option<&[u8]>) -> Result<Value> {
        let key = Key::generate();
        Ok(serde_json::from_slice(
            &indexed.remote_json(&upload(&key, existing))?,
        )?)
    }

    fn stored(store: &MlStore) -> (Vec<FaceRow>, Vec<ClipEmbedding>) {
        (
            store
                .db()
                .get_faces_for_file_ids(&[7], FACE_ML_VERSION)
                .unwrap(),
            store
                .db()
                .get_clip_embeddings_for_file_ids(&[7], CLIP_ML_VERSION)
                .unwrap(),
        )
    }

    #[test]
    fn faces_and_clip_are_written_with_the_numbers_mobile_writes() {
        let wide_one = |value: f32| f64::from(value);

        let written = remote(&indexed(Some(vec![face("7_a")]), Some(clip())), None).unwrap();

        assert_eq!(
            written,
            json!({
                "face": {
                    "faces": [{
                        "faceID": "7_a",
                        "embedding": wide(&[0.1, -0.2, 0.3]),
                        "detection": {
                            "box": {
                                "x": wide_one(0.1),
                                "y": wide_one(0.2),
                                "width": wide_one(0.4) - wide_one(0.1),
                                "height": wide_one(0.7) - wide_one(0.2),
                            },
                            "landmarks": [
                                {"x": wide_one(0.2), "y": wide_one(0.3)},
                                {"x": wide_one(0.3), "y": wide_one(0.3)},
                                {"x": wide_one(0.25), "y": wide_one(0.4)},
                                {"x": wide_one(0.21), "y": wide_one(0.5)},
                                {"x": wide_one(0.29), "y": wide_one(0.5)},
                            ],
                        },
                        "score": wide_one(0.81),
                        "blur": wide_one(123.4),
                    }],
                    "version": 1,
                    "client": CLIENT,
                    "height": 3024,
                    "width": 4032,
                    "flags": 3,
                },
                "clip": {
                    "embedding": wide(&clip()),
                    "version": 1,
                    "client": CLIENT,
                    "flags": 3,
                },
            })
        );
    }

    #[test]
    fn a_face_run_without_faces_writes_the_no_face_entry() {
        let written = remote(&indexed(Some(Vec::new()), Some(clip())), None).unwrap();

        assert_eq!(
            written["face"]["faces"],
            json!([{
                "faceID": "7_0_0_0_0",
                "embedding": [],
                "detection": {
                    "box": {"x": 0.0, "y": 0.0, "width": 0.0, "height": 0.0},
                    "landmarks": [],
                },
                "score": 0.0,
                "blur": 0.0,
            }])
        );
    }

    #[test]
    fn box_and_landmarks_are_clamped_to_the_image_like_mobile() {
        let mut outside = face("7_a");
        outside.box_xyxy = [-0.05, f32::NAN, 1.25, -0.0];
        outside.landmarks[0] = [f32::INFINITY, f32::NEG_INFINITY];
        outside.landmarks[1] = [-0.0, 1.0];

        let key = Key::generate();
        let json = indexed(Some(vec![outside]), Some(clip()))
            .remote_json(&upload(&key, None))
            .unwrap();
        let written: Value = serde_json::from_slice(&json).unwrap();

        let detection = &written["face"]["faces"][0]["detection"];
        assert_eq!(
            detection["box"],
            json!({"x": 0.0, "y": 1.0, "width": 1.0, "height": -1.0})
        );
        assert_eq!(detection["landmarks"][0], json!({"x": 1.0, "y": 0.0}));
        assert_eq!(detection["landmarks"][1], json!({"x": 0.0, "y": 1.0}));
        assert!(!String::from_utf8(json).unwrap().contains("-0.0"));
    }

    #[test]
    fn numbers_that_mobile_cannot_encode_are_refused() {
        let mut bad_score = face("7_a");
        bad_score.score = f32::NAN;
        let mut bad_blur = face("7_a");
        bad_blur.blur = f32::INFINITY;
        let mut bad_embedding = face("7_a");
        bad_embedding.embedding[1] = f32::NAN;
        let mut bad_clip = clip();
        bad_clip[3] = f32::NEG_INFINITY;

        for indexed in [
            indexed(Some(vec![bad_score]), Some(clip())),
            indexed(Some(vec![bad_blur]), Some(clip())),
            indexed(Some(vec![bad_embedding]), Some(clip())),
            indexed(Some(vec![face("7_a")]), Some(bad_clip)),
        ] {
            assert!(matches!(remote(&indexed, None), Err(Error::NotFinite)));
        }
    }

    #[test]
    fn integers_stay_integers_and_zero_flags_are_left_out() {
        let key = Key::generate();
        let upload = Upload {
            flags: 0,
            ..upload(&key, None)
        };

        let json = indexed(Some(vec![face("7_a")]), Some(clip()))
            .remote_json(&upload)
            .unwrap();

        let text = String::from_utf8(json).unwrap();
        let written: Value = serde_json::from_str(&text).unwrap();
        assert!(written["face"].get("flags").is_none());
        assert!(written["clip"].get("flags").is_none());
        assert!(text.contains(r#""height":3024,"#));
        assert!(text.contains(r#""version":1"#));
        assert!(!text.contains(r#""version":1.0"#));
    }

    #[test]
    fn a_run_replaces_only_its_own_parts_and_keeps_the_rest_byte_for_byte() {
        let other_face =
            r#"{"version":1,"client":"web","width":10,"height":20,"faces":[], "x" : 1.50}"#;
        let unknown = r#"{"a" : [1, 2.50e0]}"#;
        let existing =
            format!(r#"{{"face": {other_face}, "unknown":{unknown}, "clip":{{"version":0}}}}"#);
        let key = Key::generate();

        let json = indexed(None, Some(clip()))
            .remote_json(&upload(&key, Some(existing.as_bytes())))
            .unwrap();

        let text = String::from_utf8(json).unwrap();
        assert!(text.contains(&format!(r#""face":{other_face}"#)));
        assert!(text.contains(&format!(r#""unknown":{unknown}"#)));
        let written: Value = serde_json::from_str(&text).unwrap();
        assert_eq!(written["clip"]["embedding"], json!(wide(&clip())));
        assert_eq!(written["clip"]["client"], CLIENT);
    }

    #[test]
    fn the_uploaded_data_needs_both_a_face_and_a_clip_part() {
        let faces_only = indexed(Some(vec![face("7_a")]), None);
        let clip_only = indexed(None, Some(clip()));

        assert!(matches!(
            remote(&faces_only, None),
            Err(Error::Missing("clip"))
        ));
        assert!(matches!(
            remote(&faces_only, Some(br#"{"clip":null}"#)),
            Err(Error::Missing("clip"))
        ));
        assert!(matches!(
            remote(&clip_only, Some(br#"{"face": null}"#)),
            Err(Error::Missing("face"))
        ));
        assert!(matches!(
            remote(&clip_only, Some(b"[]")),
            Err(Error::Json(_))
        ));
        assert!(remote(&faces_only, Some(br#"{"clip":{"version":1}}"#)).is_ok());
    }

    #[test]
    fn a_part_that_would_not_be_read_back_is_refused() {
        let mut placeholder_landmarks = face("7_a");
        placeholder_landmarks.landmarks = vec![[0.5, 0.5]; 5];
        let key = Key::generate();

        for (indexed, part) in [
            (
                indexed(Some(vec![placeholder_landmarks]), Some(clip())),
                FACE,
            ),
            (indexed(Some(vec![face("8_a")]), Some(clip())), FACE),
            (indexed(Some(vec![face("7_a")]), Some(vec![0.5; 3])), CLIP),
        ] {
            let json = indexed.remote_json(&upload(&key, None)).unwrap();
            assert!(matches!(
                indexed.read_back(&json),
                Err(Error::Unreadable(name)) if name == part
            ));
        }
    }

    #[test]
    fn local_results_are_stored_as_hydration_reads_them() {
        let (_directory, store) = temporary_store();
        let indexed = indexed(Some(vec![face("7_a"), face("7_b")]), Some(clip()));
        let key = Key::generate();
        let remote = indexed.remote_json(&upload(&key, None)).unwrap();

        store_locally(&store, &indexed).unwrap();

        let expected = MlData::from_json(7, &remote).unwrap();
        let (faces, clips) = stored(&store);
        assert_eq!(Some(faces), expected.faces);
        assert_eq!(clips, Vec::from_iter(expected.clip));
    }

    #[test]
    fn a_faceless_local_result_is_stored_with_the_image_size() {
        let (_directory, store) = temporary_store();

        store_locally(&store, &indexed(Some(Vec::new()), None)).unwrap();

        let (faces, clips) = stored(&store);
        let [no_face] = faces.as_slice() else {
            panic!("expected one face row, got {}", faces.len());
        };
        assert_eq!(no_face.face_id, "7_0_0_0_0");
        assert!(no_face.embedding.is_empty());
        assert_eq!((no_face.image_width, no_face.image_height), (4032, 3024));
        assert!(clips.is_empty());
    }

    #[tokio::test]
    async fn commit_uploads_once_then_stores_what_the_upload_holds() {
        let mut server = Server::new_async().await;
        let session = session(server.url());
        let (_directory, store) = temporary_store();
        let key = Key::generate();
        let (put, body) = mock_put(&mut server, 7, 1).await;
        let existing = br#"{"face":{"version":1},"other":true}"#;
        let indexed = indexed(Some(vec![face("7_a")]), Some(clip()));

        commit(&session, &store, &indexed, &upload(&key, Some(existing)))
            .await
            .unwrap();

        put.assert_async().await;
        let uploaded = uploaded(&body).open_json(&key).unwrap();
        assert_eq!(
            uploaded,
            indexed.remote_json(&upload(&key, Some(existing))).unwrap()
        );
        let hydrated = MlData::from_json(7, &uploaded).unwrap();
        let (faces, clips) = stored(&store);
        assert_eq!(Some(faces), hydrated.faces);
        assert_eq!(clips, Vec::from_iter(hydrated.clip));
    }

    #[tokio::test]
    async fn commit_refuses_a_merge_that_hydration_would_reject_as_too_large() {
        let mut server = Server::new_async().await;
        let session = session(server.url());
        let (_directory, store) = temporary_store();
        let key = Key::generate();
        let (put, _) = mock_put(&mut server, 7, 0).await;
        let face = r#"{"version":1,"client":"web","width":10,"height":20,"faces":[]}"#;
        let shell = format!(r#"{{"face":{face},"unknown":[]}}"#);
        let padding = " ".repeat(MAX_DATA_BYTES - shell.len());
        let existing = format!(r#"{{"face":{face},"unknown":[{padding}]}}"#);
        assert_eq!(existing.len(), MAX_DATA_BYTES);

        let refused = commit(
            &session,
            &store,
            &indexed(None, Some(clip())),
            &upload(&key, Some(existing.as_bytes())),
        )
        .await;

        assert!(matches!(
            refused,
            Err(Error::Data(ml_data::Error::TooLarge))
        ));
        put.assert_async().await;
        assert_eq!(stored(&store), (Vec::new(), Vec::new()));
    }

    #[tokio::test]
    async fn commit_stores_nothing_when_the_upload_fails_or_is_refused() {
        let mut server = Server::new_async().await;
        let session = session(server.url());
        let (_directory, store) = temporary_store();
        let key = Key::generate();
        let put = server
            .mock("PUT", "/files/data")
            .with_status(500)
            .expect(1)
            .create_async()
            .await;

        let failed = commit(
            &session,
            &store,
            &indexed(Some(vec![face("7_a")]), Some(clip())),
            &upload(&key, None),
        )
        .await;
        let incomplete = commit(
            &session,
            &store,
            &indexed(Some(vec![face("7_a")]), None),
            &upload(&key, None),
        )
        .await;

        assert!(matches!(
            failed,
            Err(Error::Data(ml_data::Error::Http(error))) if error.status_code() == Some(500)
        ));
        assert!(matches!(incomplete, Err(Error::Missing("clip"))));
        put.assert_async().await;
        assert_eq!(stored(&store), (Vec::new(), Vec::new()));
    }
}
