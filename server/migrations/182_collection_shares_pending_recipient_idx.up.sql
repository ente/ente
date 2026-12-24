CREATE INDEX CONCURRENTLY collection_shares_pending_recipient_idx
    ON collection_shares (to_user_id)
    WHERE acceptance_status = 'PENDING' AND NOT is_deleted;
