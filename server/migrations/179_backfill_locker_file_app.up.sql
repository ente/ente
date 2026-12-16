WITH locker_files AS MATERIALIZED (
    SELECT DISTINCT cf.file_id
    FROM collections AS c
    JOIN collection_files AS cf ON cf.collection_id = c.collection_id
    WHERE c.app = 'locker'
    ORDER BY cf.file_id
),
locked_files AS MATERIALIZED (
    SELECT f.file_id
    FROM files AS f
    JOIN locker_files AS lf ON lf.file_id = f.file_id
    WHERE f.app IS NULL
      AND NOT EXISTS (
          SELECT 1
          FROM collection_files AS cf2
          JOIN collections AS c2 ON c2.collection_id = cf2.collection_id
          WHERE cf2.file_id = f.file_id
            AND c2.app <> 'locker'
      )
    ORDER BY f.file_id
    FOR NO KEY UPDATE OF f
)
UPDATE files AS f
SET app = 'locker'
FROM locked_files AS lf
WHERE f.file_id = lf.file_id;
