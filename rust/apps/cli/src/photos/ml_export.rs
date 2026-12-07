use std::{
    collections::{BTreeSet, HashMap, HashSet},
    io::{self, BufWriter, Write},
};

use anyhow::{Context, Result, ensure};
use ente_core::Session;
use ente_photos::{
    ml_db::{ClipEmbedding, FaceBox, FaceRow, Landmark},
    ml_store::quantize_i8,
    people::{PersonLinks, file_people, person_links},
};
use serde::Serialize;

use crate::{
    args::{EmbeddingFormat, MlExportArgs, Options},
    output::escape_controls,
};

use super::{
    ml,
    people::{self, Record},
    replica::Replica,
};

const BATCH: usize = 256;

#[derive(Serialize)]
struct Person<'a> {
    id: &'a str,
    name: &'a str,
    hidden: bool,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Line<'a> {
    file_id: String,
    people: Vec<&'a Person<'a>>,
    faces: Option<Vec<Face<'a>>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    clip: Option<Option<Clip>>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Face<'a> {
    face_id: String,
    person: Option<&'a Person<'a>>,
    #[serde(rename = "box")]
    bounds: Bounds,
    landmarks: Vec<Point>,
    score: f64,
    blur: f64,
    #[serde(skip_serializing_if = "Option::is_none")]
    embedding: Option<Embedding>,
}

#[derive(Serialize)]
struct Bounds {
    x: f64,
    y: f64,
    width: f64,
    height: f64,
}

impl From<FaceBox> for Bounds {
    fn from(bounds: FaceBox) -> Self {
        Self {
            x: bounds.x,
            y: bounds.y,
            width: bounds.width,
            height: bounds.height,
        }
    }
}

#[derive(Serialize)]
struct Point {
    x: f64,
    y: f64,
}

impl From<Landmark> for Point {
    fn from(landmark: Landmark) -> Self {
        Self {
            x: landmark.x,
            y: landmark.y,
        }
    }
}

#[derive(Serialize)]
struct Clip {
    embedding: Embedding,
}

#[derive(Serialize)]
#[serde(untagged)]
enum Embedding {
    Int8 { scale: f32, values: Vec<i8> },
    Float32(Vec<f32>),
}

struct Scope {
    owned: HashSet<i64>,
    unreadable: HashMap<i64, anyhow::Error>,
}

struct Labels<'a> {
    persons: HashMap<&'a str, Person<'a>>,
    links: PersonLinks,
    assigned: HashMap<i64, BTreeSet<String>>,
}

pub async fn run(
    args: &MlExportArgs,
    album: Option<i64>,
    mut incomplete: bool,
    cache: &mut ml::Cache,
    session: &Session,
    replica: &mut Replica<'_>,
    options: &Options,
) -> Result<()> {
    let format = args.embeddings.then_some(args.embedding_format);
    let scope = scope(replica, album, session.user_id)?;
    cache
        .download(replica, &scope.owned, session, options)
        .await?;
    let pending = cache.pending()?;
    let missing = pending
        .iter()
        .filter(|id| scope.owned.contains(id) || scope.unreadable.contains_key(id))
        .count();
    incomplete |= ml::report_missing(missing, options);
    let with_faces = cache.face_indexed()?;
    let with_clip = cache.indexed()?;
    let records = people::records(replica.db, &mut incomplete)?;
    let labels = labels(&records);
    let has_data = |id: &i64| {
        with_faces.contains(id) || with_clip.contains(id) || labels.assigned.contains_key(id)
    };
    for (id, error) in &scope.unreadable {
        if has_data(id) || pending.contains(id) {
            eprintln!("file {id}: {error:#}");
            incomplete = true;
        }
    }
    let mut file_ids: Vec<i64> = scope.owned.iter().copied().filter(has_data).collect();
    file_ids.sort_unstable();
    let mut out = BufWriter::new(io::stdout().lock());
    let mut exported = 0;
    let mut face_count = 0;
    for batch in file_ids.chunks(BATCH) {
        let mut faces: HashMap<i64, Vec<FaceRow>> = HashMap::new();
        for face in cache.faces(batch)? {
            faces.entry(face.file_id).or_default().push(face);
        }
        let mut clips: HashMap<i64, ClipEmbedding> = match format {
            Some(_) => cache
                .clip(batch)?
                .into_iter()
                .map(|clip| (clip.file_id, clip))
                .collect(),
            None => HashMap::new(),
        };
        for &file_id in batch {
            let file_faces = with_faces
                .contains(&file_id)
                .then(|| faces.remove(&file_id).unwrap_or_default());
            let clip = clips.remove(&file_id);
            match line(file_id, file_faces, clip, &labels, format) {
                Ok(line) => {
                    face_count += line.faces.as_ref().map_or(0, Vec::len);
                    exported += 1;
                    serde_json::to_writer(&mut out, &line)?;
                    out.write_all(b"\n")?;
                }
                Err(error) => {
                    eprintln!("file {file_id}: {error:#}");
                    incomplete = true;
                }
            }
        }
    }
    out.flush()?;
    eprintln!("Exported machine learning data for {exported} files with {face_count} faces.");
    ensure!(!incomplete, "machine learning export is incomplete");
    Ok(())
}

fn scope(replica: &Replica<'_>, album: Option<i64>, user_id: i64) -> Result<Scope> {
    replica.files(album, None, None, |rows| {
        let mut scope = Scope {
            owned: HashSet::new(),
            unreadable: HashMap::new(),
        };
        for row in rows {
            let entry = row?;
            if entry.owner_id != user_id {
                continue;
            }
            match entry.file {
                Ok(_) => {
                    scope.owned.insert(entry.id);
                }
                Err(error) => {
                    scope.unreadable.insert(entry.id, error);
                }
            }
        }
        Ok(scope)
    })
}

fn labels(records: &[Record]) -> Labels<'_> {
    let persons: HashMap<&str, Person<'_>> = records
        .iter()
        .filter(|record| record.person.is_named())
        .map(|record| {
            (
                record.id.as_str(),
                Person {
                    id: &record.id,
                    name: &record.person.name,
                    hidden: record.person.hidden,
                },
            )
        })
        .collect();
    let links = person_links(records.iter().map(Record::entry));
    let mut assigned = file_people(&links, records.iter().map(Record::entry));
    assigned.retain(|_, ids| {
        ids.retain(|id| persons.contains_key(id.as_str()));
        !ids.is_empty()
    });
    Labels {
        persons,
        links,
        assigned,
    }
}

fn line<'a>(
    file_id: i64,
    faces: Option<Vec<FaceRow>>,
    clip: Option<ClipEmbedding>,
    labels: &'a Labels<'a>,
    format: Option<EmbeddingFormat>,
) -> Result<Line<'a>> {
    Ok(Line {
        file_id: file_id.to_string(),
        people: labels
            .assigned
            .get(&file_id)
            .into_iter()
            .flatten()
            .filter_map(|id| labels.persons.get(id.as_str()))
            .collect(),
        faces: faces
            .map(|rows| detected_faces(rows, labels, format))
            .transpose()?,
        clip: format
            .map(|format| {
                clip.map(|clip| {
                    embedding(&clip.embedding, format)
                        .context("CLIP embedding")
                        .map(|embedding| Clip { embedding })
                })
                .transpose()
            })
            .transpose()?,
    })
}

fn detected_faces<'a>(
    rows: Vec<FaceRow>,
    labels: &'a Labels<'a>,
    format: Option<EmbeddingFormat>,
) -> Result<Vec<Face<'a>>> {
    let mut faces = rows
        .into_iter()
        .filter(FaceRow::is_detected)
        .map(|row| {
            let detection = row.detection().with_context(|| {
                format!("face {}: invalid detection", escape_controls(&row.face_id))
            })?;
            let embedding = format
                .map(|format| embedding(&row.embedding, format))
                .transpose()
                .with_context(|| format!("face {}", escape_controls(&row.face_id)))?;
            let person = labels
                .links
                .person_id(&row.face_id)
                .and_then(|person_id| labels.persons.get(person_id));
            Ok(Face {
                person,
                bounds: detection.bounds.into(),
                landmarks: detection.landmarks.into_iter().map(Point::from).collect(),
                score: row.score,
                blur: row.blur,
                embedding,
                face_id: row.face_id,
            })
        })
        .collect::<Result<Vec<_>>>()?;
    faces.sort_by(|a, b| a.face_id.cmp(&b.face_id));
    Ok(faces)
}

fn embedding(values: &[f64], format: EmbeddingFormat) -> Result<Embedding> {
    let values: Vec<f32> = values.iter().map(|&value| value as f32).collect();
    ensure!(
        values.iter().all(|value| value.is_finite()),
        "the embedding has values outside the 32-bit float range"
    );
    Ok(match format {
        EmbeddingFormat::Int8 => {
            let (scale, values) = quantize_i8(&values);
            Embedding::Int8 { scale, values }
        }
        EmbeddingFormat::Float32 => Embedding::Float32(values),
    })
}
