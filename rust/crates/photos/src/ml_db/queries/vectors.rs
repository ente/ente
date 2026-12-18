use std::num::NonZeroUsize;

use crate::db;
use crate::ml_db::vector_encoding::{
    VectorPrecision, clip_has_precision, decode_clip_vector, decode_vector, encode_clip_vector,
    encode_vector, has_precision,
};
use crate::ml_db::{MlDb, Result};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum VectorTable {
    Faces,
    Clip,
    ClusterSummary,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct VectorPage {
    pub(crate) scanned: usize,
    pub(crate) rewritten: usize,
    pub(crate) last_row: Option<i64>,
}

impl VectorTable {
    pub(crate) const ALL: [Self; 3] = [Self::Faces, Self::Clip, Self::ClusterSummary];

    pub(crate) fn name(self) -> &'static str {
        match self {
            Self::Faces => "faces",
            Self::Clip => "clip",
            Self::ClusterSummary => "cluster_summary",
        }
    }

    fn select(self) -> &'static str {
        match self {
            Self::Faces => {
                "SELECT rowid, embedding FROM faces WHERE rowid > ? ORDER BY rowid LIMIT ?"
            }
            Self::Clip => {
                "SELECT rowid, embedding FROM clip WHERE rowid > ? ORDER BY rowid LIMIT ?"
            }
            Self::ClusterSummary => {
                "SELECT rowid, avg FROM cluster_summary WHERE rowid > ? ORDER BY rowid LIMIT ?"
            }
        }
    }

    fn update(self) -> &'static str {
        match self {
            Self::Faces => "UPDATE faces SET embedding = ? WHERE rowid = ?",
            Self::Clip => "UPDATE clip SET embedding = ? WHERE rowid = ?",
            Self::ClusterSummary => "UPDATE cluster_summary SET avg = ? WHERE rowid = ?",
        }
    }

    fn converted(self, bytes: &[u8], precision: VectorPrecision) -> Option<Vec<u8>> {
        match self {
            Self::Clip if !clip_has_precision(bytes, precision) => decode_clip_vector(bytes)
                .ok()
                .map(|values| encode_clip_vector(&values, precision)),
            Self::Faces if !has_precision(bytes, precision) => decode_vector(bytes)
                .ok()
                .map(|values| encode_vector(&values, precision)),
            Self::ClusterSummary if !has_precision(bytes, VectorPrecision::Float32) => {
                decode_vector(bytes)
                    .ok()
                    .map(|values| encode_vector(&values, VectorPrecision::Float32))
            }
            _ => None,
        }
    }
}

impl MlDb {
    pub(crate) fn rewrite_vector_page(
        &self,
        table: VectorTable,
        after_row: i64,
        limit: NonZeroUsize,
    ) -> Result<VectorPage> {
        let precision = self.precision;
        let limit = i64::try_from(limit.get()).unwrap_or(i64::MAX);
        self.write_transaction(|transaction| {
            let rows = transaction
                .prepare_cached(table.select())?
                .query_map((after_row, limit), |row| Ok((row.get(0)?, row.get(1)?)))?
                .collect::<db::Result<Vec<(i64, Vec<u8>)>>>()?;
            let mut update = transaction.prepare_cached(table.update())?;
            let mut rewritten = 0;
            for (row, bytes) in &rows {
                if let Some(converted) = table.converted(bytes, precision) {
                    update.execute((converted, row))?;
                    rewritten += 1;
                }
            }
            Ok(VectorPage {
                scanned: rows.len(),
                rewritten,
                last_row: rows.last().map(|(row, _)| *row),
            })
        })
    }

    pub(crate) fn vacuum(&self) -> Result<()> {
        self.db.write(|connection| {
            connection.execute_batch("VACUUM")?;

            let timeout: i64 =
                connection.pragma_query_value("busy_timeout", |row| Ok(row.get(0)?))?;
            connection.pragma_update("busy_timeout", 0)?;
            let checkpoint =
                connection.query_row("PRAGMA wal_checkpoint(TRUNCATE)", [], |_| Ok(()));
            connection.pragma_update("busy_timeout", timeout)?;
            checkpoint
        })?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use std::time::{Duration, Instant};

    use crate::db::Connection;
    use crate::ml_db::MlDb;
    use crate::ml_db::tests::open;

    fn writer_timeout(db: &MlDb) -> i64 {
        db.db
            .write(|connection| {
                connection.pragma_query_value("busy_timeout", |row| Ok(row.get(0)?))
            })
            .unwrap()
    }

    #[test]
    fn vacuum_truncates_the_wal_when_idle() {
        let (directory, db) = open();
        let wal = directory.path().join("ente.ml.db-wal");
        db.db
            .write(|connection| connection.pragma_update("busy_timeout", 1234))
            .unwrap();
        db.set_meta("before_vacuum", "1").unwrap();
        assert!(wal.metadata().unwrap().len() > 0);

        db.vacuum().unwrap();

        assert_eq!(wal.metadata().unwrap().len(), 0);
        assert_eq!(writer_timeout(&db), 1234);
    }

    #[test]
    fn vacuum_returns_without_waiting_for_a_reader_and_shrinks_the_file_later() {
        let (directory, db) = open();
        let path = directory.path().join("ente.ml.db");
        let file_size = || std::fs::metadata(&path).unwrap().len();
        db.db
            .write(|connection| {
                connection.execute_batch(
                    "CREATE TABLE kept (value BLOB);
                     CREATE TABLE dropped (value BLOB);
                     INSERT INTO kept
                       WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 1200)
                       SELECT randomblob(4000) FROM n;
                     INSERT INTO dropped
                       WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 2000)
                       SELECT randomblob(4000) FROM n;
                     DROP TABLE dropped;",
                )?;
                connection.query_row("PRAGMA wal_checkpoint(TRUNCATE)", [], |_| Ok(()))
            })
            .unwrap();
        let full_size = file_size();
        let reader = Connection::open(&path).unwrap();
        reader
            .execute_batch("BEGIN; SELECT count(*) FROM faces;")
            .unwrap();

        let timeout = writer_timeout(&db);
        let started = Instant::now();
        db.vacuum().unwrap();
        let elapsed = started.elapsed();
        assert!(elapsed < Duration::from_secs(10), "vacuum took {elapsed:?}");
        assert_eq!(writer_timeout(&db), timeout);
        assert_eq!(file_size(), full_size);

        reader.execute_batch("COMMIT;").unwrap();
        db.set_meta("after_vacuum", "1").unwrap();
        assert!(file_size() < full_size / 2);
    }
}
