use std::num::NonZeroUsize;

use crate::db;
use crate::ml_db::vector_encoding::{
    VectorPrecision, clip_has_precision, decode_clip_vector, decode_vector, encode_clip_vector,
    encode_vector, has_precision,
};
use crate::ml_db::{Error, MlDb, Result};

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
        let checkpoint_blocked = self.db.write(|connection| {
            connection.execute_batch("PRAGMA auto_vacuum = INCREMENTAL; VACUUM;")?;
            connection.query_row("PRAGMA wal_checkpoint(TRUNCATE)", [], |row| {
                Ok(row.get::<_, i64>(0)? != 0)
            })
        })?;
        if checkpoint_blocked {
            return Err(Error::Invalid(
                "a reader blocked the WAL checkpoint after VACUUM".into(),
            ));
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use crate::db::Connection;
    use crate::ml_db::tests::open;

    #[test]
    fn vacuum_fails_while_a_reader_blocks_the_checkpoint() {
        let (directory, db) = open();
        db.db
            .write(|connection| connection.pragma_update("busy_timeout", 0))
            .unwrap();
        let reader = Connection::open(directory.path().join("ente.ml.db")).unwrap();
        reader
            .execute_batch("BEGIN; SELECT count(*) FROM faces;")
            .unwrap();

        assert!(db.vacuum().is_err());

        reader.execute_batch("COMMIT;").unwrap();
        db.vacuum().unwrap();
    }
}
