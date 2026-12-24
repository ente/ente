use std::cell::Cell;
use std::collections::{HashMap, HashSet};
use std::fmt;
use std::io::{Read, Write};

use ente_core::crypto::{self, Header, Key, blob};
use ente_core::{Session, b64, http};
use flate2::Compression;
use flate2::read::MultiGzDecoder;
use flate2::write::GzEncoder;
use serde::Deserialize;
use serde::de::{self, DeserializeSeed, Deserializer, MapAccess, SeqAccess, Visitor};
use serde_json::value::RawValue;
use serde_json::{Map, Number, Value, json};

use crate::ml_db::{
    CLIP_EMBEDDING_DIMENSIONS, CLIP_ML_VERSION, ClipEmbedding, FACE_ML_VERSION, FaceBox,
    FaceDetection, FaceRow, Landmark, try_file_id_from_face_id,
};
use crate::ml_store::{self, MlStore};

pub const FETCH_LIMIT: usize = 200;

const DATA_TYPE: &str = "mldata";
const DIFF_PAGE_SIZE: usize = 5000;
const FETCH_BYTES: u64 = 16 * 1024 * 1024;
pub(crate) const MAX_DATA_BYTES: usize = 4 * 1024 * 1024;
const MAX_PART_VALUES: usize = 100_000;
const DEFAULT_BLUR: f64 = 10_000.0;
const NO_FACE_DETECTION: &str =
    r#"{"box":{"x":0.0,"y":0.0,"width":0.0,"height":0.0},"landmarks":[]}"#;

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error(transparent)]
    Http(#[from] http::Error),
    #[error(transparent)]
    Crypto(#[from] crypto::Error),
    #[error(transparent)]
    Base64(#[from] b64::DecodeError),
    #[error("ML data could not be compressed: {0}")]
    Compress(std::io::Error),
    #[error("ML data could not be decompressed: {0}")]
    Decompress(std::io::Error),
    #[error("ML data is larger than {MAX_DATA_BYTES} bytes")]
    TooLarge,
    #[error("ML data is not valid: {0}")]
    Json(#[from] serde_json::Error),
    #[error("invalid ML data diff: {0}")]
    InvalidDiff(&'static str),
    #[error("ML data can be fetched for at most {FETCH_LIMIT} files at once, not {0}")]
    TooManyFiles(usize),
    #[error("the file key is not available")]
    MissingKey,
}

pub type Result<T> = std::result::Result<T, Error>;

pub struct Page {
    pub changes: Vec<Change>,
    pub cursor: i64,
    pub has_more: bool,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Change {
    pub file_id: i64,
    pub updated_at: i64,
    pub deleted: bool,
    pub size: u64,
}

#[derive(Default)]
pub struct Fetched {
    pub found: Vec<Sealed>,
    pub missing: Vec<i64>,
    pub failed: Vec<i64>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Sealed {
    #[serde(rename = "fileID")]
    pub file_id: i64,
    encrypted_data: String,
    decryption_header: String,
}

#[derive(Clone, Debug, PartialEq)]
pub struct MlData {
    pub file_id: i64,
    pub faces: Option<Vec<FaceRow>>,
    pub clip: Option<ClipEmbedding>,
}

pub async fn diff(session: &Session, since: i64) -> Result<Page> {
    #[derive(Deserialize)]
    struct Response {
        diff: Option<Vec<Status>>,
    }
    let response: Response = http::retry(|| async {
        session
            .api
            .post("/files/data/status-diff")
            .json(&json!({ "lastUpdatedAt": since }))
            .send()
            .await?
            .error_for_code()
            .await?
            .json()
            .await
    })
    .await?;
    page(response.diff.unwrap_or_default(), since)
}

pub async fn fetch(session: &Session, file_ids: &[i64]) -> Result<Fetched> {
    let file_ids = distinct_ids(file_ids.iter().copied())?;
    if file_ids.is_empty() {
        return Ok(Fetched::default());
    }
    Ok(http::retry(|| request(session, &file_ids)).await?)
}

pub async fn put(session: &Session, file_id: i64, key: &Key, json: &[u8]) -> Result<()> {
    if json.len() > MAX_DATA_BYTES {
        return Err(Error::TooLarge);
    }
    let sealed = Sealed::seal(file_id, key, json)?;
    session
        .api
        .put("/files/data")
        .json(&json!({
            "fileID": sealed.file_id,
            "type": DATA_TYPE,
            "encryptedData": sealed.encrypted_data,
            "decryptionHeader": sealed.decryption_header,
        }))
        .send()
        .await?
        .error_for_code()
        .await?;
    Ok(())
}

fn distinct_ids(file_ids: impl IntoIterator<Item = i64>) -> Result<Vec<i64>> {
    let mut seen = HashSet::new();
    let file_ids: Vec<i64> = file_ids
        .into_iter()
        .filter(|file_id| seen.insert(*file_id))
        .collect();
    if file_ids.len() > FETCH_LIMIT {
        return Err(Error::TooManyFiles(file_ids.len()));
    }
    Ok(file_ids)
}

async fn request(session: &Session, file_ids: &[i64]) -> std::result::Result<Fetched, http::Error> {
    #[derive(Deserialize)]
    struct Response {
        data: Option<Vec<Sealed>>,
        #[serde(rename = "pendingIndexFileIDs")]
        missing: Option<Vec<i64>>,
        #[serde(rename = "errFileIDs")]
        failed: Option<Vec<i64>>,
    }
    let response: Response = session
        .api
        .post("/files/data/fetch")
        .json(&json!({ "fileIDs": file_ids, "type": DATA_TYPE }))
        .send()
        .await?
        .error_for_code()
        .await?
        .json()
        .await?;
    Ok(Fetched {
        found: response.data.unwrap_or_default(),
        missing: response.missing.unwrap_or_default(),
        failed: response.failed.unwrap_or_default(),
    })
}

enum FetchedFile {
    Found(Sealed),
    Unavailable,
    Absent,
}

struct FetchedByFile {
    found: HashMap<i64, Sealed>,
    failed: HashSet<i64>,
}

impl FetchedByFile {
    fn new(found: Vec<Sealed>, failed: Vec<i64>) -> Self {
        Self {
            found: found
                .into_iter()
                .map(|sealed| (sealed.file_id, sealed))
                .collect(),
            failed: failed.into_iter().collect(),
        }
    }

    fn take(&mut self, file_id: i64) -> FetchedFile {
        match self.found.remove(&file_id) {
            Some(sealed) => FetchedFile::Found(sealed),
            None if self.failed.contains(&file_id) => FetchedFile::Unavailable,
            None => FetchedFile::Absent,
        }
    }
}

pub fn batches(files: &[(i64, u64)]) -> Vec<&[(i64, u64)]> {
    let mut batches = Vec::new();
    let mut start = 0;
    let mut bytes: u64 = 0;
    for (index, (_, size)) in files.iter().enumerate() {
        let full = index - start == FETCH_LIMIT || bytes.saturating_add(*size) > FETCH_BYTES;
        if index > start && full {
            batches.push(&files[start..index]);
            start = index;
            bytes = 0;
        }
        bytes = bytes.saturating_add(*size);
    }
    if start < files.len() {
        batches.push(&files[start..]);
    }
    batches
}

#[derive(Debug)]
pub enum Outcome {
    Downloaded(MlData),
    Absent,
    Unavailable,
    Unreadable(Error),
}

pub async fn download<'a>(
    session: &Session,
    files: &'a [(i64, &'a Key)],
) -> Result<impl Iterator<Item = (i64, Outcome)> + 'a> {
    let file_ids: Vec<i64> = files.iter().map(|(file_id, _)| *file_id).collect();
    let fetched = fetch(session, &file_ids).await?;
    let mut by_file = FetchedByFile::new(fetched.found, fetched.failed);
    let mut seen = HashSet::new();
    Ok(files
        .iter()
        .filter(move |(file_id, _)| seen.insert(*file_id))
        .map(move |(file_id, key)| {
            let outcome = match by_file.take(*file_id) {
                FetchedFile::Found(sealed) => sealed
                    .open(key)
                    .map_or_else(Outcome::Unreadable, Outcome::Downloaded),
                FetchedFile::Unavailable => Outcome::Unavailable,
                FetchedFile::Absent => Outcome::Absent,
            };
            (*file_id, outcome)
        }))
}

pub struct Wanted<'a> {
    pub file_id: i64,
    pub key: Option<&'a Key>,
    pub faces: bool,
    pub clip: bool,
}

#[derive(Debug)]
pub enum Hydrated {
    Found {
        stored_faces: bool,
        stored_clip: bool,
        json: Option<Vec<u8>>,
    },
    Absent,
    Unavailable,
    Unreadable(Error),
}

#[derive(Debug, thiserror::Error)]
pub enum HydrateError {
    #[error(transparent)]
    Download(#[from] Error),
    #[error(transparent)]
    Store(#[from] ml_store::Error),
}

pub async fn hydrate(
    session: &Session,
    store: &MlStore,
    files: &[Wanted<'_>],
) -> std::result::Result<Vec<(i64, Hydrated)>, HydrateError> {
    let file_ids = distinct_ids(files.iter().map(|file| file.file_id))?;
    if file_ids.is_empty() {
        return Ok(Vec::new());
    }
    let fetched = request(session, &file_ids).await.map_err(Error::from)?;
    let mut by_file = FetchedByFile::new(fetched.found, fetched.failed);
    let mut seen = HashSet::new();
    let mut kept = Vec::new();
    let mut hydrated = Vec::new();
    for file in files.iter().filter(|file| seen.insert(file.file_id)) {
        let outcome = match by_file.take(file.file_id) {
            FetchedFile::Found(sealed) => match file.keep(&sealed) {
                Ok((data, outcome)) => {
                    kept.push(data);
                    outcome
                }
                Err(error) => Hydrated::Unreadable(error),
            },
            FetchedFile::Unavailable => Hydrated::Unavailable,
            FetchedFile::Absent => Hydrated::Absent,
        };
        hydrated.push((file.file_id, outcome));
    }
    store.put_ml_data(&kept)?;
    Ok(hydrated)
}

impl Wanted<'_> {
    fn keep(&self, sealed: &Sealed) -> Result<(MlData, Hydrated)> {
        let json = sealed.open_json(self.key.ok_or(Error::MissingKey)?)?;
        let data = MlData::from_json(self.file_id, &json)?;
        let data = MlData {
            file_id: data.file_id,
            faces: data.faces.filter(|_| self.faces),
            clip: data.clip.filter(|_| self.clip),
        };
        let stored_faces = data.faces.is_some();
        let stored_clip = data.clip.is_some();
        let complete = (stored_faces || !self.faces) && (stored_clip || !self.clip);
        let outcome = Hydrated::Found {
            stored_faces,
            stored_clip,
            json: (!complete).then_some(json),
        };
        Ok((data, outcome))
    }
}

impl Sealed {
    pub fn open(&self, key: &Key) -> Result<MlData> {
        MlData::from_json(self.file_id, &self.open_json(key)?)
    }

    fn seal(file_id: i64, key: &Key, json: &[u8]) -> Result<Self> {
        let mut encoder = GzEncoder::new(Vec::new(), Compression::default());
        encoder.write_all(json).map_err(Error::Compress)?;
        let encrypted = blob::encrypt(&encoder.finish().map_err(Error::Compress)?, key)?;
        Ok(Self {
            file_id,
            encrypted_data: b64::encode(&encrypted.encrypted_data),
            decryption_header: b64::encode(encrypted.decryption_header.as_bytes()),
        })
    }

    pub(crate) fn open_json(&self, key: &Key) -> Result<Vec<u8>> {
        let compressed = blob::decrypt(
            &b64::decode(&self.encrypted_data)?,
            &Header::try_from_slice(&b64::decode(&self.decryption_header)?)?,
            key,
        )?;
        let mut json = Vec::new();
        MultiGzDecoder::new(compressed.as_slice())
            .take(MAX_DATA_BYTES as u64 + 1)
            .read_to_end(&mut json)
            .map_err(Error::Decompress)?;
        if json.len() > MAX_DATA_BYTES {
            return Err(Error::TooLarge);
        }
        Ok(json)
    }
}

impl MlData {
    pub fn from_json(file_id: i64, json: &[u8]) -> Result<Self> {
        let parts: HashMap<String, Box<RawValue>> = serde_json::from_slice(json)?;
        let part = |name: &str| -> Option<Value> {
            let remaining = Cell::new(MAX_PART_VALUES);
            BoundedValue {
                remaining: &remaining,
            }
            .deserialize(&mut serde_json::Deserializer::from_str(
                parts.get(name)?.get(),
            ))
            .ok()
        };
        Ok(Self {
            file_id,
            faces: part("face").and_then(|face_index| face_rows(file_id, &face_index)),
            clip: part("clip").and_then(|clip| clip_embedding(file_id, &clip)),
        })
    }
}

struct BoundedValue<'a> {
    remaining: &'a Cell<usize>,
}

impl BoundedValue<'_> {
    fn count<E: de::Error>(&self) -> std::result::Result<(), E> {
        let remaining = self
            .remaining
            .get()
            .checked_sub(1)
            .ok_or_else(|| E::custom("ML data part has too many values"))?;
        self.remaining.set(remaining);
        Ok(())
    }

    fn nested(&self) -> Self {
        Self {
            remaining: self.remaining,
        }
    }
}

impl<'de> DeserializeSeed<'de> for BoundedValue<'_> {
    type Value = Value;

    fn deserialize<D: Deserializer<'de>>(
        self,
        deserializer: D,
    ) -> std::result::Result<Value, D::Error> {
        deserializer.deserialize_any(self)
    }
}

impl<'de> Visitor<'de> for BoundedValue<'_> {
    type Value = Value;

    fn expecting(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str("a JSON value")
    }

    fn visit_bool<E: de::Error>(self, value: bool) -> std::result::Result<Value, E> {
        self.count()?;
        Ok(Value::Bool(value))
    }

    fn visit_i64<E: de::Error>(self, value: i64) -> std::result::Result<Value, E> {
        self.count()?;
        Ok(Value::from(value))
    }

    fn visit_u64<E: de::Error>(self, value: u64) -> std::result::Result<Value, E> {
        self.count()?;
        Ok(Value::from(value))
    }

    fn visit_f64<E: de::Error>(self, value: f64) -> std::result::Result<Value, E> {
        self.count()?;
        Ok(Number::from_f64(value).map_or(Value::Null, Value::Number))
    }

    fn visit_str<E: de::Error>(self, value: &str) -> std::result::Result<Value, E> {
        self.count()?;
        Ok(Value::String(value.to_owned()))
    }

    fn visit_string<E: de::Error>(self, value: String) -> std::result::Result<Value, E> {
        self.count()?;
        Ok(Value::String(value))
    }

    fn visit_unit<E: de::Error>(self) -> std::result::Result<Value, E> {
        self.count()?;
        Ok(Value::Null)
    }

    fn visit_seq<A: SeqAccess<'de>>(self, mut seq: A) -> std::result::Result<Value, A::Error> {
        self.count()?;
        let mut values = Vec::new();
        while let Some(value) = seq.next_element_seed(self.nested())? {
            values.push(value);
        }
        Ok(Value::Array(values))
    }

    fn visit_map<A: MapAccess<'de>>(self, mut map: A) -> std::result::Result<Value, A::Error> {
        self.count()?;
        let mut values = Map::new();
        while let Some(key) = map.next_key::<String>()? {
            let value = map.next_value_seed(self.nested())?;
            values.insert(key, value);
        }
        Ok(Value::Object(values))
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Status {
    #[serde(rename = "fileID")]
    file_id: i64,
    #[serde(rename = "type")]
    data_type: String,
    is_deleted: bool,
    updated_at: i64,
    size: u64,
}

fn page(statuses: Vec<Status>, since: i64) -> Result<Page> {
    if statuses.iter().any(|status| status.updated_at <= since) {
        return Err(Error::InvalidDiff("status is not newer than the cursor"));
    }
    let has_more = statuses.len() >= DIFF_PAGE_SIZE;
    let cursor = statuses
        .iter()
        .map(|status| status.updated_at)
        .max()
        .unwrap_or(since);
    let changes = statuses
        .into_iter()
        .filter(|status| status.data_type == DATA_TYPE)
        .map(|status| Change {
            file_id: status.file_id,
            updated_at: status.updated_at,
            deleted: status.is_deleted,
            size: status.size,
        })
        .collect();
    Ok(Page {
        changes,
        cursor,
        has_more,
    })
}

struct RemoteFace {
    face_id: String,
    embedding: Vec<f64>,
    score: f64,
    blur: f64,
    bounds: FaceBox,
    landmarks: Vec<Landmark>,
}

fn face_rows(file_id: i64, face_index: &Value) -> Option<Vec<FaceRow>> {
    let version = face_index.get("version")?.as_i64()?;
    let width = face_index.get("width")?.as_i64()?;
    let height = face_index.get("height")?.as_i64()?;
    let remote_faces = face_index
        .get("faces")?
        .as_array()?
        .iter()
        .map(remote_face)
        .collect::<Option<Vec<_>>>()?;
    if version < FACE_ML_VERSION || has_placeholder_landmarks(&remote_faces) {
        return None;
    }
    if remote_faces.is_empty() {
        return Some(vec![no_face(file_id)]);
    }
    remote_faces
        .into_iter()
        .map(|face| face_row(file_id, face, width, height))
        .collect()
}

fn remote_face(face: &Value) -> Option<RemoteFace> {
    let detection = face.get("detection")?;
    let bounds = detection.get("box")?;
    Some(RemoteFace {
        face_id: face.get("faceID")?.as_str()?.to_owned(),
        embedding: numbers(face.get("embedding")?)?,
        score: number(face, "score")?,
        blur: number(face, "blur").unwrap_or(DEFAULT_BLUR),
        bounds: FaceBox {
            x: number(bounds, "x").or_else(|| number(bounds, "xMin"))?,
            y: number(bounds, "y").or_else(|| number(bounds, "yMin"))?,
            width: number(bounds, "width")?,
            height: number(bounds, "height")?,
        },
        landmarks: detection
            .get("landmarks")?
            .as_array()?
            .iter()
            .map(point)
            .collect::<Option<_>>()?,
    })
}

fn number(object: &Value, key: &str) -> Option<f64> {
    object.get(key)?.as_f64()
}

fn numbers(values: &Value) -> Option<Vec<f64>> {
    values.as_array()?.iter().map(Value::as_f64).collect()
}

fn point(value: &Value) -> Option<Landmark> {
    Some(Landmark {
        x: number(value, "x")?,
        y: number(value, "y")?,
    })
}

fn has_placeholder_landmarks(faces: &[RemoteFace]) -> bool {
    !faces.is_empty()
        && faces.iter().all(|face| {
            !face.landmarks.is_empty() && face.landmarks.iter().all(|point| point.x == point.y)
        })
}

fn no_face(file_id: i64) -> FaceRow {
    FaceRow {
        file_id,
        face_id: format!("{file_id}_0_0_0_0"),
        detection_json: NO_FACE_DETECTION.to_owned(),
        embedding: Vec::new(),
        score: 0.0,
        blur: 0.0,
        is_sideways: false,
        image_height: 0,
        image_width: 0,
        ml_version: FACE_ML_VERSION,
    }
}

fn face_row(file_id: i64, face: RemoteFace, width: i64, height: i64) -> Option<FaceRow> {
    if try_file_id_from_face_id(&face.face_id) != Some(file_id) {
        return None;
    }
    let detection = FaceDetection {
        bounds: face.bounds,
        landmarks: face.landmarks,
    };
    Some(FaceRow {
        file_id,
        is_sideways: is_sideways(&detection.landmarks),
        detection_json: serde_json::to_string(&detection).ok()?,
        face_id: face.face_id,
        embedding: face.embedding,
        score: face.score,
        blur: face.blur,
        image_height: height,
        image_width: width,
        ml_version: FACE_ML_VERSION,
    })
}

fn is_sideways(landmarks: &[Landmark]) -> bool {
    let [left_eye, right_eye, nose, left_mouth, right_mouth, ..] = landmarks else {
        return false;
    };
    let eye_distance_x = (right_eye.x - left_eye.x).abs();
    let eye_distance_y = (right_eye.y - left_eye.y).abs();
    let mouth_distance_y = (right_mouth.y - left_mouth.y).abs();
    let upright = left_eye.y.max(right_eye.y) + 0.5 * eye_distance_y < nose.y
        && nose.y + 0.5 * mouth_distance_y < left_mouth.y.min(right_mouth.y);
    let nose_out_left = nose.x < left_eye.x.min(right_eye.x) - 0.5 * eye_distance_x
        && nose.x < left_mouth.x.min(right_mouth.x);
    let nose_out_right = nose.x > left_eye.x.max(right_eye.x) + 0.5 * eye_distance_x
        && nose.x > left_mouth.x.max(right_mouth.x);
    upright && (nose_out_left || nose_out_right)
}

fn clip_embedding(file_id: i64, clip: &Value) -> Option<ClipEmbedding> {
    let version = clip.get("version")?.as_i64()?;
    let embedding = numbers(clip.get("embedding")?)?;
    (version >= CLIP_ML_VERSION && embedding.len() == CLIP_EMBEDDING_DIMENSIONS).then_some(
        ClipEmbedding {
            file_id,
            embedding,
            version,
        },
    )
}

#[cfg(test)]
pub(crate) mod tests {
    use std::sync::{Arc, Mutex};

    use ente_core::crypto::SecretKey;
    use ente_core::http::{ApiConfig, Auth};
    use mockito::{Matcher, Mock, Server};

    use super::*;

    const STRAIGHT: &str = r#"[{"x":0.3,"y":0.3},{"x":0.7,"y":0.3},{"x":0.5,"y":0.5},{"x":0.35,"y":0.7},{"x":0.65,"y":0.7}]"#;
    const SIDEWAYS: &str = r#"[{"x":0.5,"y":0.3},{"x":0.6,"y":0.3},{"x":0.1,"y":0.5},{"x":0.45,"y":0.7},{"x":0.55,"y":0.7}]"#;

    fn landmarks(points: &str) -> Value {
        serde_json::from_str(points).unwrap()
    }

    fn face(face_id: &str, points: &str) -> Value {
        json!({
            "faceID": face_id,
            "embedding": [0.5, -0.25],
            "score": 0.9,
            "blur": 120,
            "detection": {
                "box": {"x": 0.1, "y": 0.2, "width": 0.3, "height": 0.4},
                "landmarks": landmarks(points),
            },
        })
    }

    fn face_data(version: i64, faces: Vec<Value>) -> Value {
        json!({"version": version, "client": "test", "width": 4000, "height": 3000, "faces": faces})
    }

    fn clip_values() -> Vec<f64> {
        [0.5, 0.25].repeat(CLIP_EMBEDDING_DIMENSIONS / 2)
    }

    fn clip_data(version: i64) -> Value {
        json!({"version": version, "client": "test", "embedding": clip_values()})
    }

    fn decode(face: Value, clip: Value) -> MlData {
        let json = json!({"face": face, "clip": clip}).to_string();
        MlData::from_json(7, json.as_bytes()).unwrap()
    }

    fn gzip(plaintext: &[u8]) -> Vec<u8> {
        let mut encoder = GzEncoder::new(Vec::new(), Compression::default());
        encoder.write_all(plaintext).unwrap();
        encoder.finish().unwrap()
    }

    fn sealed(file_id: i64, payload: &[u8], key: &Key) -> Sealed {
        let encrypted = blob::encrypt(payload, key).unwrap();
        Sealed {
            file_id,
            encrypted_data: b64::encode(&encrypted.encrypted_data),
            decryption_header: b64::encode(encrypted.decryption_header.as_bytes()),
        }
    }

    fn status(file_id: i64, data_type: &str, updated_at: i64, is_deleted: bool) -> Status {
        Status {
            file_id,
            data_type: data_type.to_owned(),
            is_deleted,
            updated_at,
            size: file_id.unsigned_abs() * 10,
        }
    }

    #[test]
    fn reads_faces_and_clip_like_mobile() {
        let sideways = json!({
            "faceID": "7_b",
            "embedding": [1],
            "score": 1,
            "detection": {
                "box": {"xMin": 0.15, "yMin": 0.25, "width": 1, "height": 1},
                "landmarks": landmarks(SIDEWAYS),
            },
        });
        let data = decode(
            face_data(1, vec![face("7_a", STRAIGHT), sideways]),
            clip_data(1),
        );
        assert_eq!(data.file_id, 7);
        assert_eq!(
            data.faces.unwrap(),
            [
                FaceRow {
                    file_id: 7,
                    face_id: "7_a".to_owned(),
                    detection_json: format!(
                        r#"{{"box":{{"x":0.1,"y":0.2,"width":0.3,"height":0.4}},"landmarks":{STRAIGHT}}}"#
                    ),
                    embedding: vec![0.5, -0.25],
                    score: 0.9,
                    blur: 120.0,
                    is_sideways: false,
                    image_height: 3000,
                    image_width: 4000,
                    ml_version: FACE_ML_VERSION,
                },
                FaceRow {
                    file_id: 7,
                    face_id: "7_b".to_owned(),
                    detection_json: format!(
                        r#"{{"box":{{"x":0.15,"y":0.25,"width":1.0,"height":1.0}},"landmarks":{SIDEWAYS}}}"#
                    ),
                    embedding: vec![1.0],
                    score: 1.0,
                    blur: DEFAULT_BLUR,
                    is_sideways: true,
                    image_height: 3000,
                    image_width: 4000,
                    ml_version: FACE_ML_VERSION,
                },
            ]
        );
        assert_eq!(
            data.clip,
            Some(ClipEmbedding {
                file_id: 7,
                embedding: clip_values(),
                version: 1,
            })
        );
    }

    #[test]
    fn a_file_without_faces_is_stored_as_faceless() {
        let data = decode(face_data(2, Vec::new()), Value::Null);
        assert_eq!(
            data.faces,
            Some(vec![FaceRow {
                file_id: 7,
                face_id: "7_0_0_0_0".to_owned(),
                detection_json: NO_FACE_DETECTION.to_owned(),
                embedding: Vec::new(),
                score: 0.0,
                blur: 0.0,
                is_sideways: false,
                image_height: 0,
                image_width: 0,
                ml_version: FACE_ML_VERSION,
            }])
        );
        assert_eq!(data.clip, None);
    }

    #[test]
    fn unusable_face_data_is_left_out_without_losing_clip() {
        let placeholder = r#"[{"x":0.2,"y":0.2},{"x":0.4,"y":0.4}]"#;
        let mut without_x = face("7_a", STRAIGHT);
        without_x["detection"]["box"]
            .as_object_mut()
            .unwrap()
            .remove("x");
        let mut unscored = face("7_a", STRAIGHT);
        unscored["score"] = json!("high");
        let mut listed_box = face("7_a", STRAIGHT);
        listed_box["detection"]["box"] = json!([0.1, 0.2, 0.3, 0.4]);
        let mut listed_landmarks = face("7_a", STRAIGHT);
        listed_landmarks["detection"]["landmarks"] = json!([[0.3, 0.3], [0.7, 0.3]]);
        let mut fractional_version = face_data(1, vec![face("7_a", STRAIGHT)]);
        fractional_version["version"] = json!(1.0);
        let cases = [
            ("array-shaped part", json!([1, 4000, 3000, []])),
            (
                "array-shaped face",
                face_data(1, vec![json!(["7_a", [0.5], 0.9, 120])]),
            ),
            ("array-shaped box", face_data(1, vec![listed_box])),
            (
                "array-shaped landmarks",
                face_data(1, vec![listed_landmarks]),
            ),
            ("score not a number", face_data(1, vec![unscored])),
            ("fractional version", fractional_version),
            ("older version", face_data(0, vec![face("7_a", STRAIGHT)])),
            (
                "placeholder landmarks",
                face_data(1, vec![face("7_a", placeholder), face("7_b", placeholder)]),
            ),
            (
                "another file's face",
                face_data(1, vec![face("7_a", STRAIGHT), face("8_a", STRAIGHT)]),
            ),
            ("box without x", face_data(1, vec![without_x])),
            (
                "faces missing",
                json!({"version": 1, "width": 1, "height": 1}),
            ),
            ("not an object", json!("faces")),
        ];
        for (name, face) in cases {
            let data = decode(face, clip_data(1));
            assert_eq!(data.faces, None, "{name}");
            assert!(data.clip.is_some(), "{name}");
        }

        let mixed = decode(
            face_data(1, vec![face("7_a", placeholder), face("7_b", STRAIGHT)]),
            Value::Null,
        );
        assert_eq!(mixed.faces.map(|faces| faces.len()), Some(2));
        let unmarked = decode(face_data(1, vec![face("7_a", "[]")]), Value::Null);
        assert_eq!(unmarked.faces.map(|faces| faces.len()), Some(1));
    }

    #[test]
    fn numbers_parse_to_the_exact_doubles_they_name() {
        let values: Vec<f64> = (1..=2000)
            .map(|step| (f64::from(step) * 0.618_033_988_749_894_9).fract())
            .collect();
        let mut precise = face("7_a", STRAIGHT);
        precise["embedding"] = json!(values);
        precise["score"] = json!(values[0]);
        let faces = decode(face_data(1, vec![precise]), Value::Null)
            .faces
            .unwrap();
        assert_eq!(faces[0].embedding, values);
        assert_eq!(faces[0].score, values[0]);
    }

    #[test]
    fn optional_numbers_fall_back_like_mobile() {
        let mut lenient = face("7_a", STRAIGHT);
        lenient["blur"] = json!("sharp");
        lenient["detection"]["box"] = json!({"x": "left", "xMin": 0.15, "y": 0.2, "yMin": "top", "width": 0.3, "height": 0.4});
        let faces = decode(face_data(1, vec![lenient]), Value::Null)
            .faces
            .unwrap();
        assert_eq!(faces[0].blur, DEFAULT_BLUR);
        assert_eq!(
            faces[0].detection_json,
            format!(
                r#"{{"box":{{"x":0.15,"y":0.2,"width":0.3,"height":0.4}},"landmarks":{STRAIGHT}}}"#
            )
        );
    }

    #[test]
    fn stored_detections_read_back_as_written() {
        let faces = decode(face_data(1, vec![face("7_a", STRAIGHT)]), Value::Null)
            .faces
            .unwrap();
        let detection = faces[0].detection().unwrap();
        assert_eq!(
            detection.bounds,
            FaceBox {
                x: 0.1,
                y: 0.2,
                width: 0.3,
                height: 0.4,
            }
        );
        assert_eq!(
            detection.landmarks,
            landmarks(STRAIGHT)
                .as_array()
                .unwrap()
                .iter()
                .map(|value| point(value).unwrap())
                .collect::<Vec<_>>()
        );
        assert!(faces[0].is_detected());
        let no_face = decode(face_data(1, vec![]), Value::Null).faces.unwrap();
        assert!(!no_face[0].is_detected());
        assert!(no_face[0].detection().unwrap().landmarks.is_empty());
    }

    #[test]
    fn unusable_clip_data_is_left_out_without_losing_faces() {
        for clip in [
            clip_data(0),
            json!({"version": 1, "embedding": "x"}),
            json!({"version": 1, "embedding": [0.5, "x"]}),
            json!({"embedding": [0.5]}),
            json!([1, "test", clip_values()]),
            json!({"version": 1, "embedding": [0.5, 0.25]}),
            json!({"version": 1, "embedding": vec![0.5; CLIP_EMBEDDING_DIMENSIONS + 1]}),
        ] {
            let data = decode(face_data(1, Vec::new()), clip.clone());
            assert_eq!(data.clip, None, "{clip}");
            assert!(data.faces.is_some(), "{clip}");
        }
        let json = json!({"face": face_data(1, Vec::new())}).to_string();
        assert_eq!(MlData::from_json(7, json.as_bytes()).unwrap().clip, None);
    }

    #[test]
    fn a_part_with_too_many_values_is_left_out_without_losing_the_other() {
        let crowd: Vec<Value> = (0..100)
            .map(|number| {
                let mut face = face(&format!("7_{number}"), STRAIGHT);
                face["embedding"] = json!(vec![0.5; 192]);
                face
            })
            .collect();
        let data = decode(face_data(1, crowd), clip_data(1));
        assert_eq!(data.faces.map(|faces| faces.len()), Some(100));
        assert!(data.clip.is_some());

        let mut bloated = face("7_a", STRAIGHT);
        bloated["embedding"] = json!(vec![0.5; MAX_PART_VALUES]);
        let data = decode(face_data(1, vec![bloated]), clip_data(1));
        assert_eq!(data.faces, None);
        assert!(data.clip.is_some());

        let bloated_clip = json!({"version": 1, "embedding": vec![0.5; MAX_PART_VALUES]});
        let data = decode(face_data(1, Vec::new()), bloated_clip);
        assert!(data.faces.is_some());
        assert_eq!(data.clip, None);
    }

    #[test]
    fn a_number_out_of_range_spoils_only_its_own_part() {
        let face = face_data(1, Vec::new());
        let clip = clip_data(1);
        let spoiled_face = format!(r#"{{"face":{{"version":1e400,"faces":[]}},"clip":{clip}}}"#);
        let data = MlData::from_json(7, spoiled_face.as_bytes()).unwrap();
        assert_eq!(data.faces, None);
        assert!(data.clip.is_some());

        let spoiled_clip =
            format!(r#"{{"face":{face},"clip":{{"version":1,"embedding":[1e400]}}}}"#);
        let data = MlData::from_json(7, spoiled_clip.as_bytes()).unwrap();
        assert!(data.faces.is_some());
        assert_eq!(data.clip, None);

        let spoiled_extra = format!(r#"{{"extra":-1e400,"face":{face},"clip":{clip}}}"#);
        let data = MlData::from_json(7, spoiled_extra.as_bytes()).unwrap();
        assert!(data.faces.is_some() && data.clip.is_some());
    }

    #[test]
    fn ml_data_must_be_a_json_object() {
        for json in ["[]", "\"face\"", "{", ""] {
            assert!(
                matches!(MlData::from_json(7, json.as_bytes()), Err(Error::Json(_))),
                "{json}"
            );
        }
        let empty = MlData::from_json(7, b"{}").unwrap();
        assert_eq!((empty.faces, empty.clip), (None, None));
    }

    #[test]
    fn sealed_data_opens_with_the_file_key_up_to_four_mebibytes() {
        let key = Key::generate();
        let json = json!({"face": face_data(1, Vec::new()), "clip": clip_data(1)}).to_string();
        let expected = MlData::from_json(7, json.as_bytes()).unwrap();
        assert_eq!(
            sealed(7, &gzip(json.as_bytes()), &key).open(&key).unwrap(),
            expected
        );
        let (head, tail) = json.split_at(json.len() / 2);
        let members = [gzip(head.as_bytes()), gzip(tail.as_bytes())].concat();
        assert_eq!(sealed(7, &members, &key).open(&key).unwrap(), expected);

        assert!(matches!(
            sealed(7, &gzip(json.as_bytes()), &key).open(&Key::generate()),
            Err(Error::Crypto(_))
        ));
        assert!(matches!(
            sealed(7, json.as_bytes(), &key).open(&key),
            Err(Error::Decompress(_))
        ));

        let mut largest = b"{}".to_vec();
        largest.resize(MAX_DATA_BYTES, b' ');
        assert!(sealed(7, &gzip(&largest), &key).open(&key).is_ok());
        largest.push(b' ');
        assert!(matches!(
            sealed(7, &gzip(&largest), &key).open(&key),
            Err(Error::TooLarge)
        ));
        let padding = vec![b' '; MAX_DATA_BYTES - 1];
        let overflowing_member = [gzip(b"{}"), gzip(&padding)].concat();
        assert!(matches!(
            sealed(7, &overflowing_member, &key).open(&key),
            Err(Error::TooLarge)
        ));
    }

    #[test]
    fn sideways_needs_an_upright_face_with_the_nose_beyond_the_eyes() {
        let points = |json: &str| -> Vec<Landmark> {
            landmarks(json)
                .as_array()
                .unwrap()
                .iter()
                .map(|value| point(value).unwrap())
                .collect()
        };
        assert!(is_sideways(&points(SIDEWAYS)));
        assert!(!is_sideways(&points(STRAIGHT)));
        let mirrored = r#"[{"x":0.4,"y":0.3},{"x":0.5,"y":0.3},{"x":0.9,"y":0.5},{"x":0.45,"y":0.7},{"x":0.55,"y":0.7}]"#;
        assert!(is_sideways(&points(mirrored)));
        let upside_down = r#"[{"x":0.5,"y":0.7},{"x":0.6,"y":0.7},{"x":0.1,"y":0.5},{"x":0.45,"y":0.3},{"x":0.55,"y":0.3}]"#;
        assert!(!is_sideways(&points(upside_down)));
        assert!(!is_sideways(&points(
            r#"[{"x":0.5,"y":0.3},{"x":0.1,"y":0.5}]"#
        )));
    }

    #[test]
    fn batches_stay_within_the_file_limit_and_the_byte_budget() {
        let ids = |files: &[(i64, u64)]| -> Vec<Vec<i64>> {
            batches(files)
                .iter()
                .map(|batch| batch.iter().map(|(file_id, _)| *file_id).collect())
                .collect()
        };
        assert!(batches(&[]).is_empty());

        let small: Vec<(i64, u64)> = (0..450).map(|file_id| (file_id, 10)).collect();
        let lengths: Vec<usize> = batches(&small).iter().map(|batch| batch.len()).collect();
        assert_eq!(lengths, [FETCH_LIMIT, FETCH_LIMIT, 50]);

        let quarter = FETCH_BYTES / 4;
        let large = [
            (1, quarter),
            (2, quarter),
            (3, quarter),
            (4, quarter),
            (5, 1),
            (6, FETCH_BYTES * 2),
            (7, u64::MAX),
            (8, 1),
        ];
        assert_eq!(
            ids(&large),
            [vec![1, 2, 3, 4], vec![5], vec![6], vec![7], vec![8]]
        );
    }

    #[test]
    fn diff_pages_keep_only_ml_data_and_advance_over_every_status() {
        let empty = page(Vec::new(), 5).unwrap();
        assert!(empty.changes.is_empty());
        assert_eq!((empty.cursor, empty.has_more), (5, false));

        let partial = page(
            vec![
                status(1, DATA_TYPE, 10, false),
                status(2, "vid_preview", 12, false),
                status(3, DATA_TYPE, 11, true),
            ],
            5,
        )
        .unwrap();
        assert_eq!(
            partial.changes,
            [
                Change {
                    file_id: 1,
                    updated_at: 10,
                    deleted: false,
                    size: 10,
                },
                Change {
                    file_id: 3,
                    updated_at: 11,
                    deleted: true,
                    size: 30,
                },
            ]
        );
        assert_eq!((partial.cursor, partial.has_more), (12, false));

        let full: Vec<Status> = (0..DIFF_PAGE_SIZE as i64)
            .map(|offset| status(offset, DATA_TYPE, 6 + offset, false))
            .collect();
        let full = page(full, 5).unwrap();
        assert_eq!(full.changes.len(), DIFF_PAGE_SIZE);
        assert_eq!(
            (full.cursor, full.has_more),
            (5 + DIFF_PAGE_SIZE as i64, true)
        );

        let over_full: Vec<Status> = (0..DIFF_PAGE_SIZE as i64)
            .map(|offset| status(offset, DATA_TYPE, 6 + offset, false))
            .chain([status(
                DIFF_PAGE_SIZE as i64,
                DATA_TYPE,
                5 + DIFF_PAGE_SIZE as i64,
                false,
            )])
            .collect();
        let over_full = page(over_full, 5).unwrap();
        assert_eq!(
            (over_full.cursor, over_full.has_more),
            (5 + DIFF_PAGE_SIZE as i64, true)
        );

        let tied = (0..DIFF_PAGE_SIZE as i64)
            .map(|file_id| status(file_id, DATA_TYPE, 9, false))
            .collect();
        let tied = page(tied, 5).unwrap();
        assert_eq!((tied.cursor, tied.has_more), (9, true));
        assert!(matches!(
            page(vec![status(1, DATA_TYPE, 5, false)], 5),
            Err(Error::InvalidDiff(_))
        ));
    }

    pub(crate) fn session(origin: String) -> Session {
        Session::new(
            ApiConfig {
                origin,
                client_package: Some("io.ente.photos".into()),
                client_version: None,
                user_agent: Some("ente-photos-tests".into()),
                auth: Some(Auth::User("token".into())),
            },
            1,
            Key::generate(),
            Key::generate(),
            SecretKey::generate(),
            None,
        )
        .unwrap()
    }

    fn sealed_json(sealed: &Sealed) -> Value {
        json!({
            "fileID": sealed.file_id,
            "type": "mldata",
            "encryptedData": sealed.encrypted_data,
            "decryptionHeader": sealed.decryption_header,
        })
    }

    pub(crate) async fn mock_put(
        server: &mut Server,
        file_id: i64,
        hits: usize,
    ) -> (Mock, Arc<Mutex<Vec<u8>>>) {
        let body = Arc::new(Mutex::new(Vec::new()));
        let captured = Arc::clone(&body);
        let mock = server
            .mock("PUT", "/files/data")
            .match_body(Matcher::PartialJson(
                json!({"fileID": file_id, "type": "mldata"}),
            ))
            .with_body_from_request(move |request| {
                *captured.lock().unwrap() = request.body().unwrap().clone();
                Vec::new()
            })
            .expect(hits)
            .create_async()
            .await;
        (mock, body)
    }

    pub(crate) fn uploaded(body: &Mutex<Vec<u8>>) -> Sealed {
        serde_json::from_slice(&body.lock().unwrap()).unwrap()
    }

    #[tokio::test]
    async fn put_uploads_the_json_sealed_with_the_file_key() {
        let mut server = Server::new_async().await;
        let session = session(server.url());
        let key = Key::generate();
        let (upload, body) = mock_put(&mut server, 7, 1).await;
        let json = br#"{"clip":{"version":1}}"#;

        put(&session, 7, &key, json).await.unwrap();

        upload.assert_async().await;
        let sealed = uploaded(&body);
        assert_eq!(sealed.file_id, 7);
        assert_eq!(sealed.open_json(&key).unwrap(), json);
        assert!(sealed.open_json(&Key::generate()).is_err());
    }

    #[tokio::test]
    async fn put_refuses_json_that_hydration_would_reject_as_too_large() {
        let mut server = Server::new_async().await;
        let session = session(server.url());
        let key = Key::generate();
        let (upload, _) = mock_put(&mut server, 7, 1).await;

        put(&session, 7, &key, &vec![b' '; MAX_DATA_BYTES])
            .await
            .unwrap();
        let refused = put(&session, 7, &key, &vec![b' '; MAX_DATA_BYTES + 1]).await;

        assert!(matches!(refused, Err(Error::TooLarge)));
        upload.assert_async().await;
    }

    #[tokio::test]
    async fn download_opens_found_results_and_settles_or_retries_the_rest() {
        let mut server = Server::new_async().await;
        let session = session(server.url());
        let keys: Vec<Key> = (0..5).map(|_| Key::generate()).collect();
        let payload = gzip(json!({"clip": clip_data(1)}).to_string().as_bytes());
        let readable = sealed(1, &payload, &keys[0]);
        let unreadable = sealed(2, &payload, &Key::generate());
        let fetch = server
            .mock("POST", "/files/data/fetch")
            .match_body(Matcher::Json(
                json!({"fileIDs": [1, 2, 3, 4, 5], "type": "mldata"}),
            ))
            .with_header("content-type", "application/json")
            .with_body(
                json!({
                    "data": [sealed_json(&readable), sealed_json(&unreadable)],
                    "pendingIndexFileIDs": [3],
                    "errFileIDs": [1, 4],
                })
                .to_string(),
            )
            .expect(1)
            .create_async()
            .await;
        let files: Vec<(i64, &Key)> = [1, 2, 3, 4, 5, 1]
            .into_iter()
            .zip(keys.iter().cycle())
            .collect();

        let outcomes: Vec<(i64, Outcome)> = download(&session, &files).await.unwrap().collect();

        let kinds: Vec<(i64, &str)> = outcomes
            .iter()
            .map(|(file_id, outcome)| {
                let kind = match outcome {
                    Outcome::Downloaded(_) => "downloaded",
                    Outcome::Absent => "absent",
                    Outcome::Unavailable => "unavailable",
                    Outcome::Unreadable(Error::Crypto(_)) => "unreadable",
                    Outcome::Unreadable(_) => "unexpected error",
                };
                (*file_id, kind)
            })
            .collect();
        assert_eq!(
            kinds,
            [
                (1, "downloaded"),
                (2, "unreadable"),
                (3, "absent"),
                (4, "unavailable"),
                (5, "absent")
            ]
        );
        let Outcome::Downloaded(data) = &outcomes[0].1 else {
            unreachable!()
        };
        assert_eq!(data, &readable.open(&keys[0]).unwrap());
        fetch.assert_async().await;
    }

    pub(crate) fn temporary_store() -> (tempfile::TempDir, MlStore) {
        let directory = tempfile::tempdir().unwrap();
        let store = MlStore::open(directory.path().join("ente.ml.db")).unwrap();
        (directory, store)
    }

    #[tokio::test]
    async fn hydrate_stores_wanted_parts_and_returns_json_while_one_is_missing() {
        let mut server = Server::new_async().await;
        let session = session(server.url());
        let (_directory, store) = temporary_store();
        let key = Key::generate();
        let both = |file_id: i64| json!({"face": face_data(1, vec![face(&format!("{file_id}_a"), STRAIGHT)]), "clip": clip_data(1)});
        let old_clip =
            json!({"face": face_data(1, vec![face("3_a", STRAIGHT)]), "clip": clip_data(0)});
        let faces_only = json!({"face": face_data(1, vec![face("4_a", STRAIGHT)])});
        let seal = |file_id: i64, payload: &Value, key: &Key| {
            sealed_json(&sealed(file_id, &gzip(payload.to_string().as_bytes()), key))
        };
        let fetch = server
            .mock("POST", "/files/data/fetch")
            .match_body(Matcher::Json(
                json!({"fileIDs": [1, 2, 3, 4, 5, 6, 7, 8, 9], "type": "mldata"}),
            ))
            .with_header("content-type", "application/json")
            .with_body(
                json!({
                    "data": [
                        seal(1, &both(1), &key),
                        seal(2, &both(2), &key),
                        seal(3, &old_clip, &key),
                        seal(4, &faces_only, &key),
                        seal(7, &both(7), &Key::generate()),
                        seal(8, &both(8), &key),
                    ],
                    "pendingIndexFileIDs": [5, 9],
                    "errFileIDs": [6, 7],
                })
                .to_string(),
            )
            .expect(1)
            .create_async()
            .await;
        let wanted = |file_id, faces, clip| Wanted {
            file_id,
            key: Some(&key),
            faces,
            clip,
        };
        let keyless = |file_id| Wanted {
            file_id,
            key: None,
            faces: true,
            clip: true,
        };
        let files = [
            wanted(1, true, true),
            wanted(2, true, false),
            wanted(3, false, true),
            wanted(4, true, true),
            wanted(5, true, true),
            wanted(6, true, true),
            wanted(7, true, true),
            keyless(8),
            keyless(9),
            wanted(1, false, false),
        ];

        let hydrated = hydrate(&session, &store, &files).await.unwrap();

        let summary: Vec<(i64, String)> = hydrated
            .iter()
            .map(|(file_id, outcome)| {
                let kind = match outcome {
                    Hydrated::Found {
                        stored_faces,
                        stored_clip,
                        json,
                    } => format!("found {stored_faces} {stored_clip} {}", json.is_some()),
                    Hydrated::Absent => "absent".to_owned(),
                    Hydrated::Unavailable => "unavailable".to_owned(),
                    Hydrated::Unreadable(Error::Crypto(_)) => "unreadable".to_owned(),
                    Hydrated::Unreadable(Error::MissingKey) => "keyless".to_owned(),
                    Hydrated::Unreadable(error) => format!("unexpected {error}"),
                };
                (*file_id, kind)
            })
            .collect();
        assert_eq!(
            summary,
            [
                (1, "found true true false".to_owned()),
                (2, "found true false false".to_owned()),
                (3, "found false false true".to_owned()),
                (4, "found true false true".to_owned()),
                (5, "absent".to_owned()),
                (6, "unavailable".to_owned()),
                (7, "unreadable".to_owned()),
                (8, "keyless".to_owned()),
                (9, "absent".to_owned()),
            ]
        );
        let Hydrated::Found {
            json: Some(json), ..
        } = &hydrated[2].1
        else {
            unreachable!()
        };
        assert_eq!(json, old_clip.to_string().as_bytes());

        let mut faces: Vec<i64> = store
            .db()
            .face_indexed_file_ids(FACE_ML_VERSION)
            .unwrap()
            .into_keys()
            .collect();
        faces.sort_unstable();
        assert_eq!(faces, [1, 2, 4]);
        let clips: Vec<i64> = store
            .db()
            .clip_indexed_file_with_version()
            .unwrap()
            .into_keys()
            .collect();
        assert_eq!(clips, [1]);
        fetch.assert_async().await;
    }

    #[tokio::test]
    async fn hydrate_asks_once_and_stores_nothing_when_the_fetch_fails() {
        let mut server = Server::new_async().await;
        let session = session(server.url());
        let (_directory, store) = temporary_store();
        let key = Key::generate();
        let fetch = server
            .mock("POST", "/files/data/fetch")
            .with_status(500)
            .expect(1)
            .create_async()
            .await;

        assert!(hydrate(&session, &store, &[]).await.unwrap().is_empty());
        let files = [Wanted {
            file_id: 1,
            key: Some(&key),
            faces: true,
            clip: true,
        }];
        let error = hydrate(&session, &store, &files).await.unwrap_err();

        assert!(matches!(
            error,
            HydrateError::Download(Error::Http(error)) if error.status_code() == Some(500)
        ));
        assert!(
            store
                .db()
                .face_indexed_file_ids(FACE_ML_VERSION)
                .unwrap()
                .is_empty()
        );
        fetch.assert_async().await;
    }

    #[tokio::test]
    async fn fetch_asks_once_for_at_most_two_hundred_distinct_files() {
        let mut server = Server::new_async().await;
        let session = session(server.url());
        let distinct: Vec<i64> = (1..=FETCH_LIMIT as i64).collect();
        let full = server
            .mock("POST", "/files/data/fetch")
            .match_body(Matcher::Json(
                json!({"fileIDs": distinct, "type": "mldata"}),
            ))
            .with_header("content-type", "application/json")
            .with_body(
                json!({
                    "data": [{
                        "fileID": 1,
                        "type": "mldata",
                        "encryptedData": "data",
                        "decryptionHeader": "header",
                        "updatedAt": 3,
                    }],
                    "pendingIndexFileIDs": [2],
                    "errFileIDs": [3],
                })
                .to_string(),
            )
            .expect(1)
            .create_async()
            .await;
        let nulls = server
            .mock("POST", "/files/data/fetch")
            .match_body(Matcher::Json(json!({"fileIDs": [5], "type": "mldata"})))
            .with_header("content-type", "application/json")
            .with_body(
                json!({"data": null, "pendingIndexFileIDs": null, "errFileIDs": null}).to_string(),
            )
            .expect(1)
            .create_async()
            .await;

        let repeated: Vec<i64> = distinct.iter().copied().chain([1, 200]).collect();
        let fetched = fetch(&session, &repeated).await.unwrap();
        let found: Vec<i64> = fetched.found.iter().map(|sealed| sealed.file_id).collect();
        assert_eq!(found, [1]);
        assert_eq!(fetched.missing, [2]);
        assert_eq!(fetched.failed, [3]);

        let empty = fetch(&session, &[5]).await.unwrap();
        assert!(empty.found.is_empty() && empty.missing.is_empty() && empty.failed.is_empty());
        let nothing = fetch(&session, &[]).await.unwrap();
        assert!(
            nothing.found.is_empty() && nothing.missing.is_empty() && nothing.failed.is_empty()
        );
        let too_many: Vec<i64> = (1..=FETCH_LIMIT as i64 + 1).collect();
        assert!(matches!(
            fetch(&session, &too_many).await,
            Err(Error::TooManyFiles(201))
        ));
        full.assert_async().await;
        nulls.assert_async().await;
    }
}
