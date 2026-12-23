CREATE INDEX CONCURRENTLY collection_shares_pending_inviter_idx
    ON collection_shares (invited_by_user_id)
    WHERE acceptance_status = 'PENDING' AND NOT is_deleted;
