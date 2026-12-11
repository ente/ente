use std::num::NonZeroUsize;
use std::time::{SystemTime, UNIX_EPOCH};

use super::{MlStore, Result};
use crate::ml_db::{self, VectorPrecision, VectorTable};

const PROGRESS_KEY: &str = "vectors.rewrite";
const REWRITTEN_KEY: &str = "vectors.rewritten";
const COMPACTED_KEY: &str = "vectors.compacted";
const COMPACTION_FAILED_KEY: &str = "vectors.compaction_failed";
const COMPACTION_RETRY_SECS: u64 = 7 * 24 * 60 * 60;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct VectorRewrite {
    pub rewritten: usize,
    pub done: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum VectorStorage {
    Rewriting,
    AwaitingCompaction,
    CompactionFailed { failed_at: u64 },
    Compacted,
}

struct Progress {
    table: usize,
    after_row: i64,
}

impl MlStore {
    pub fn rewrite_vectors(&self, max_rows: NonZeroUsize) -> Result<VectorRewrite> {
        let precision = precision_name(self.db.vector_precision());
        if self.db.get_meta(REWRITTEN_KEY)?.as_deref() == Some(precision) {
            return Ok(VectorRewrite {
                rewritten: 0,
                done: true,
            });
        }
        let mut progress = self.rewrite_progress(precision)?;
        let mut budget = max_rows.get();
        let mut rewritten = 0;
        while let Some(&table) = VectorTable::ALL.get(progress.table) {
            let Some(limit) = NonZeroUsize::new(budget) else {
                return Ok(VectorRewrite {
                    rewritten,
                    done: false,
                });
            };
            let page = self
                .db
                .rewrite_vector_page(table, progress.after_row, limit)?;
            rewritten += page.rewritten;
            budget -= page.scanned;
            progress = match page.last_row {
                Some(last_row) if page.scanned == limit.get() => Progress {
                    table: progress.table,
                    after_row: last_row,
                },
                _ => Progress {
                    table: progress.table + 1,
                    after_row: 0,
                },
            };
            self.save_rewrite_progress(precision, &progress)?;
        }
        self.db.set_meta(REWRITTEN_KEY, precision)?;
        self.db.delete_meta(PROGRESS_KEY)?;
        Ok(VectorRewrite {
            rewritten,
            done: true,
        })
    }

    pub fn compact_rewritten_vectors(&self) -> Result<bool> {
        self.compact_rewritten_vectors_at(SystemTime::now(), || self.db.vacuum())
    }

    pub fn vector_storage(&self) -> Result<VectorStorage> {
        let precision = precision_name(self.db.vector_precision());
        if self.db.get_meta(REWRITTEN_KEY)?.as_deref() != Some(precision) {
            return Ok(VectorStorage::Rewriting);
        }
        if self.db.get_meta(COMPACTED_KEY)?.as_deref() == Some(precision) {
            return Ok(VectorStorage::Compacted);
        }
        let failed_at = self
            .db
            .get_meta(COMPACTION_FAILED_KEY)?
            .and_then(|value| value.parse::<u64>().ok());
        Ok(match failed_at {
            Some(failed_at) => VectorStorage::CompactionFailed { failed_at },
            None => VectorStorage::AwaitingCompaction,
        })
    }

    fn compact_rewritten_vectors_at(
        &self,
        now: SystemTime,
        vacuum: impl FnOnce() -> ml_db::Result<()>,
    ) -> Result<bool> {
        let failed_at = match self.vector_storage()? {
            VectorStorage::Rewriting | VectorStorage::Compacted => return Ok(false),
            VectorStorage::AwaitingCompaction => None,
            VectorStorage::CompactionFailed { failed_at } => Some(failed_at),
        };
        let now = now
            .duration_since(UNIX_EPOCH)
            .map_or(0, |elapsed| elapsed.as_secs());
        if failed_at.is_some_and(|failed_at| now < failed_at.saturating_add(COMPACTION_RETRY_SECS))
        {
            return Ok(false);
        }
        if let Err(error) = vacuum() {
            self.db.set_meta(COMPACTION_FAILED_KEY, &now.to_string())?;
            return Err(error.into());
        }
        self.db.delete_meta(COMPACTION_FAILED_KEY)?;
        self.db
            .set_meta(COMPACTED_KEY, precision_name(self.db.vector_precision()))?;
        Ok(true)
    }

    fn rewrite_progress(&self, precision: &str) -> Result<Progress> {
        let saved = self.db.get_meta(PROGRESS_KEY)?;
        let parsed = saved.as_deref().and_then(|value| {
            let mut parts = value.splitn(3, ':');
            let (saved_precision, table, after_row) = (parts.next()?, parts.next()?, parts.next()?);
            Some(Progress {
                table: VectorTable::ALL
                    .iter()
                    .position(|candidate| candidate.name() == table)
                    .filter(|_| saved_precision == precision)?,
                after_row: after_row.parse().ok()?,
            })
        });
        Ok(parsed.unwrap_or(Progress {
            table: 0,
            after_row: 0,
        }))
    }

    fn save_rewrite_progress(&self, precision: &str, progress: &Progress) -> Result<()> {
        let Some(table) = VectorTable::ALL.get(progress.table) else {
            return Ok(());
        };
        self.db.set_meta(
            PROGRESS_KEY,
            &format!("{precision}:{}:{}", table.name(), progress.after_row),
        )?;
        Ok(())
    }
}

fn precision_name(precision: VectorPrecision) -> &'static str {
    match precision {
        VectorPrecision::Int8 => "int8",
        VectorPrecision::Float32 => "float32",
    }
}

#[cfg(test)]
mod tests {
    use std::cell::Cell;
    use std::collections::HashSet;
    use std::num::NonZeroUsize;
    use std::path::Path;
    use std::time::{Duration, UNIX_EPOCH};

    use tempfile::TempDir;

    use super::{COMPACTION_FAILED_KEY, VectorRewrite, VectorStorage};
    use crate::db::Connection;
    use crate::ml_db::vector_encoding::{decode_clip_vector, decode_vector, encode_evector};
    use crate::ml_db::{
        CLIP_EMBEDDING_DIMENSIONS, ClipEmbedding, FACE_EMBEDDING_DIMENSIONS, VectorPrecision,
    };
    use crate::ml_store::MlStore;
    use crate::ml_store::tests::{DB_FILE, assign, face};

    fn store(directory: &TempDir, precision: VectorPrecision) -> MlStore {
        MlStore::open_with_precision(directory.path().join(DB_FILE), precision).unwrap()
    }

    fn values(dims: usize, seed: usize) -> Vec<f64> {
        (0..dims)
            .map(|index| (((index * 31 + seed * 17) % 97) as f64 - 48.0) / 97.0)
            .collect()
    }

    fn raw_f32(values: &[f64]) -> Vec<u8> {
        values
            .iter()
            .flat_map(|value| (*value as f32).to_le_bytes())
            .collect()
    }

    fn seed_legacy_rows(path: &Path) {
        let connection = Connection::open(path).unwrap();
        for file_id in 1..=5_i64 {
            connection
                .execute(
                    "INSERT INTO faces (file_id, face_id, detection, embedding, score)
                     VALUES (?, ?, '{}', ?, 0.9)",
                    (
                        file_id,
                        format!("{file_id}_1"),
                        encode_evector(&values(FACE_EMBEDDING_DIMENSIONS, file_id as usize)),
                    ),
                )
                .unwrap();
            connection
                .execute(
                    "INSERT INTO clip (file_id, embedding, ml_version) VALUES (?, ?, 1)",
                    (
                        file_id,
                        raw_f32(&values(CLIP_EMBEDDING_DIMENSIONS, file_id as usize)),
                    ),
                )
                .unwrap();
        }
        connection
            .execute(
                "INSERT INTO faces (file_id, face_id, detection, embedding, score)
                 VALUES (6, '6_0_0_0_0', '{}', x'', -1)",
                (),
            )
            .unwrap();
        connection
            .execute(
                "INSERT INTO cluster_summary (cluster_id, avg, count) VALUES ('c1', ?, 3)",
                [encode_evector(&values(FACE_EMBEDDING_DIMENSIONS, 9))],
            )
            .unwrap();
    }

    fn blobs(path: &Path, sql: &str) -> Vec<Vec<u8>> {
        let connection = Connection::open(path).unwrap();
        let mut statement = connection.prepare_cached(sql).unwrap();
        statement
            .query_map((), |row| Ok(row.get(0)?))
            .unwrap()
            .collect::<Result<_, _>>()
            .unwrap()
    }

    fn face_blobs(path: &Path) -> Vec<Vec<u8>> {
        blobs(path, "SELECT embedding FROM faces ORDER BY face_id")
    }

    fn clip_blobs(path: &Path) -> Vec<Vec<u8>> {
        blobs(path, "SELECT embedding FROM clip ORDER BY file_id")
    }

    fn summary_blobs(path: &Path) -> Vec<Vec<u8>> {
        blobs(path, "SELECT avg FROM cluster_summary ORDER BY cluster_id")
    }

    fn cosine(a: &[f32], b: &[f64]) -> f64 {
        let dot: f64 = a.iter().zip(b).map(|(x, y)| f64::from(*x) * y).sum();
        let norm_a = a.iter().map(|x| f64::from(*x).powi(2)).sum::<f64>().sqrt();
        let norm_b = b.iter().map(|y| y.powi(2)).sum::<f64>().sqrt();
        dot / (norm_a * norm_b)
    }

    fn rewrite_until_done(store: &MlStore, max_rows: usize) -> (usize, usize) {
        let max_rows = NonZeroUsize::new(max_rows).unwrap();
        let mut calls = 0;
        let mut rewritten = 0;
        loop {
            calls += 1;
            let VectorRewrite {
                rewritten: batch,
                done,
            } = store.rewrite_vectors(max_rows).unwrap();
            rewritten += batch;
            if done {
                return (calls, rewritten);
            }
        }
    }

    #[test]
    fn int8_stores_rewrite_every_legacy_vector_in_resumable_batches() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join(DB_FILE);
        drop(store(&directory, VectorPrecision::Int8));
        seed_legacy_rows(&path);

        let first = store(&directory, VectorPrecision::Int8)
            .rewrite_vectors(NonZeroUsize::new(4).unwrap())
            .unwrap();
        assert_eq!(
            first,
            VectorRewrite {
                rewritten: 4,
                done: false
            }
        );
        let (calls, rewritten) = rewrite_until_done(&store(&directory, VectorPrecision::Int8), 4);
        assert!(calls > 1);
        assert_eq!(first.rewritten + rewritten, 11);

        let faces = face_blobs(&path);
        assert!(faces[5].is_empty());
        for (index, blob) in faces[..5].iter().enumerate() {
            assert_eq!(blob[..2], [0, 2]);
            assert_eq!(blob.len(), 6 + FACE_EMBEDDING_DIMENSIONS);
            let original = values(FACE_EMBEDDING_DIMENSIONS, index + 1);
            assert!(cosine(&decode_vector(blob).unwrap(), &original) > 0.999);
        }
        for (index, blob) in clip_blobs(&path).iter().enumerate() {
            assert_eq!(blob[..2], [0, 2]);
            assert_eq!(blob.len(), 6 + CLIP_EMBEDDING_DIMENSIONS);
            let original = values(CLIP_EMBEDDING_DIMENSIONS, index + 1);
            assert!(cosine(&decode_clip_vector(blob).unwrap(), &original) > 0.999);
        }
        let summary = &summary_blobs(&path)[0];
        assert_eq!(summary[..2], [0, 1]);
        assert!(
            cosine(
                &decode_vector(summary).unwrap(),
                &values(FACE_EMBEDDING_DIMENSIONS, 9)
            ) > 0.999
        );

        let rewritten_again = store(&directory, VectorPrecision::Int8)
            .rewrite_vectors(NonZeroUsize::new(100).unwrap())
            .unwrap();
        assert_eq!(
            rewritten_again,
            VectorRewrite {
                rewritten: 0,
                done: true
            }
        );
    }

    #[test]
    fn float32_stores_keep_raw_clip_rows_and_narrow_float64_vectors() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join(DB_FILE);
        drop(store(&directory, VectorPrecision::Float32));
        seed_legacy_rows(&path);
        let legacy_clip = clip_blobs(&path);

        let (_, rewritten) = rewrite_until_done(&store(&directory, VectorPrecision::Float32), 100);

        assert_eq!(rewritten, 6);
        assert_eq!(clip_blobs(&path), legacy_clip);
        for (index, blob) in face_blobs(&path)[..5].iter().enumerate() {
            assert_eq!(blob[..2], [0, 1]);
            let decoded = decode_vector(blob).unwrap();
            let original = values(FACE_EMBEDDING_DIMENSIONS, index + 1);
            assert!(
                decoded
                    .iter()
                    .zip(&original)
                    .all(|(narrow, wide)| *narrow == *wide as f32)
            );
        }
        assert_eq!(summary_blobs(&path)[0][..2], [0, 1]);
    }

    #[test]
    fn new_writes_use_the_store_precision() {
        for (precision, format, clip_bytes) in [
            (VectorPrecision::Int8, 2, 6 + CLIP_EMBEDDING_DIMENSIONS),
            (VectorPrecision::Float32, 1, 4 * CLIP_EMBEDDING_DIMENSIONS),
        ] {
            let directory = tempfile::tempdir().unwrap();
            let path = directory.path().join(DB_FILE);
            let store = store(&directory, precision);
            store.bulk_insert_faces(&[face(1, 30.0)]).unwrap();
            store
                .put_clip(&[ClipEmbedding {
                    file_id: 1,
                    embedding: values(CLIP_EMBEDDING_DIMENSIONS, 1),
                    version: 1,
                }])
                .unwrap();
            assign(&store, &[(1, "c1")]);
            let face_counts = store.db().cluster_id_to_face_count().unwrap();
            store
                .refresh_cluster_averages(&face_counts, &HashSet::new(), 1)
                .unwrap();

            assert_eq!(face_blobs(&path)[0][..2], [0, format]);
            assert_eq!(clip_blobs(&path)[0].len(), clip_bytes);
            assert_eq!(summary_blobs(&path)[0][..2], [0, 1]);
            let stored = &store.db().get_faces_for_file_ids(&[1], 1).unwrap()[0];
            let narrowed: Vec<f32> = stored.embedding.iter().map(|value| *value as f32).collect();
            assert!(cosine(&narrowed, &face(1, 30.0).embedding) > 0.999);
        }
    }

    #[test]
    fn compaction_runs_once_after_the_rewrite_finishes() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join(DB_FILE);
        drop(store(&directory, VectorPrecision::Int8));
        seed_legacy_rows(&path);
        let store = store(&directory, VectorPrecision::Int8);

        assert!(!store.compact_rewritten_vectors().unwrap());
        assert_eq!(store.vector_storage().unwrap(), VectorStorage::Rewriting);
        rewrite_until_done(&store, 100);
        assert_eq!(
            store.vector_storage().unwrap(),
            VectorStorage::AwaitingCompaction
        );
        assert!(store.compact_rewritten_vectors().unwrap());
        assert_eq!(store.vector_storage().unwrap(), VectorStorage::Compacted);
        assert!(!store.compact_rewritten_vectors().unwrap());

        let auto_vacuum: i64 = Connection::open(&path)
            .unwrap()
            .pragma_query_value("auto_vacuum", |row| Ok(row.get(0)?))
            .unwrap();
        assert_eq!(auto_vacuum, 2);
        assert_eq!(face_blobs(&path).len(), 6);
    }

    #[test]
    fn a_failed_compaction_waits_a_week_before_trying_again() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join(DB_FILE);
        drop(store(&directory, VectorPrecision::Int8));
        seed_legacy_rows(&path);
        let store = store(&directory, VectorPrecision::Int8);
        rewrite_until_done(&store, 100);
        let failed_at = UNIX_EPOCH + Duration::from_secs(1_000_000);
        let day = Duration::from_secs(24 * 60 * 60);

        let failure = store.compact_rewritten_vectors_at(failed_at, || {
            Err(crate::ml_db::Error::Invalid(
                "database or disk is full".into(),
            ))
        });
        assert!(failure.is_err());
        assert_eq!(
            store.vector_storage().unwrap(),
            VectorStorage::CompactionFailed {
                failed_at: 1_000_000
            }
        );

        let attempted = Cell::new(false);
        let waited = store
            .compact_rewritten_vectors_at(failed_at + 6 * day, || {
                attempted.set(true);
                Ok(())
            })
            .unwrap();
        assert!(!waited);
        assert!(!attempted.get());

        assert!(
            store
                .compact_rewritten_vectors_at(failed_at + 7 * day, || store.db().vacuum())
                .unwrap()
        );
        assert_eq!(store.db().get_meta(COMPACTION_FAILED_KEY).unwrap(), None);
        assert_eq!(store.vector_storage().unwrap(), VectorStorage::Compacted);
        assert!(!store.compact_rewritten_vectors().unwrap());
    }

    #[test]
    fn switching_precision_starts_a_new_rewrite() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join(DB_FILE);
        drop(store(&directory, VectorPrecision::Float32));
        seed_legacy_rows(&path);
        rewrite_until_done(&store(&directory, VectorPrecision::Float32), 100);

        let (_, rewritten) = rewrite_until_done(&store(&directory, VectorPrecision::Int8), 100);

        assert_eq!(rewritten, 10);
        assert!(
            face_blobs(&path)[..5]
                .iter()
                .all(|blob| blob[..2] == [0, 2])
        );
    }
}
