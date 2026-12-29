CREATE INDEX CONCURRENTLY tokens_active_space_creation_idx
    ON tokens (creation_time)
    WHERE app = 'space' AND NOT is_deleted;
