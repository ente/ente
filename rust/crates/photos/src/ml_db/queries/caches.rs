use crate::ml_db::{MlDb, Result};

impl MlDb {
    pub fn put_face_id_cached_for_person_or_cluster(
        &self,
        person_or_cluster_id: &str,
        face_id: &str,
    ) -> Result<()> {
        self.execute(
            "INSERT OR REPLACE INTO face_cache (person_or_cluster_id, face_id) VALUES (?, ?)",
            [person_or_cluster_id, face_id],
        )?;
        Ok(())
    }

    pub fn get_face_id_used_for_person_or_cluster(
        &self,
        person_or_cluster_id: &str,
    ) -> Result<Option<String>> {
        self.read_optional(
            "SELECT face_id FROM face_cache WHERE person_or_cluster_id = ?",
            [person_or_cluster_id],
            |row| Ok(row.get(0)?),
        )
    }

    pub fn remove_face_id_cached_for_person_or_cluster(
        &self,
        person_or_cluster_id: &str,
    ) -> Result<()> {
        self.execute(
            "DELETE FROM face_cache WHERE person_or_cluster_id = ?",
            [person_or_cluster_id],
        )?;
        Ok(())
    }
}

#[cfg(test)]
pub(in crate::ml_db) mod tests {
    use super::MlDb;
    use crate::ml_db::tests::{cases, check, open};
    use tempfile::TempDir;

    pub(in crate::ml_db) fn seed(db: &MlDb) {
        db.put_face_id_cached_for_person_or_cluster("p1", "1_0")
            .unwrap();
    }

    fn seeded() -> (TempDir, MlDb) {
        let (directory, db) = open();
        seed(&db);
        (directory, db)
    }

    #[test]
    fn seeded_optional_values() {
        let (_directory, db) = seeded();
        check(
            &db,
            &cases![
                "cached face p1": Some("1_0".to_string()) =>
                    |db| db.get_face_id_used_for_person_or_cluster("p1"),
                "cached face p2": None => |db| db.get_face_id_used_for_person_or_cluster("p2"),
            ],
        );
    }

    #[test]
    fn face_cache_replaces_and_removes() {
        let (_directory, db) = seeded();
        db.put_face_id_cached_for_person_or_cluster("p1", "2_0")
            .unwrap();
        assert_eq!(
            db.get_face_id_used_for_person_or_cluster("p1").unwrap(),
            Some("2_0".to_string())
        );
        db.remove_face_id_cached_for_person_or_cluster("p1")
            .unwrap();
        assert_eq!(
            db.get_face_id_used_for_person_or_cluster("p1").unwrap(),
            None
        );
    }
}
