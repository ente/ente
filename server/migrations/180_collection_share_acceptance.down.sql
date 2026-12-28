DO $$ BEGIN
    LOCK TABLE collection_shares IN SHARE MODE;
    IF EXISTS (SELECT 1 FROM collection_shares WHERE acceptance_status = 'PENDING' AND NOT is_deleted) THEN
        RAISE EXCEPTION 'Cannot roll back while pending album invitations exist';
    END IF;
END $$;
DROP TABLE collection_share_auto_accept;
ALTER TABLE collection_shares
    DROP COLUMN inviter_user_id,
    DROP COLUMN acceptance_status;
DROP TYPE share_acceptance_status;
