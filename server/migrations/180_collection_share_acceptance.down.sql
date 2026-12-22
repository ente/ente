DROP TABLE collection_share_auto_accept;
ALTER TABLE collection_shares
    DROP COLUMN invited_by_user_id,
    DROP COLUMN acceptance_status;
DROP TYPE share_acceptance_status;
