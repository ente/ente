CREATE INDEX CONCURRENTLY IF NOT EXISTS collection_files_collection_id_index
    ON collection_files (collection_id);
