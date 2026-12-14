ALTER TABLE spaces
    ADD COLUMN pq_public_key BYTEA,
    ADD COLUMN pq_encrypted_secret_key BYTEA;

ALTER TABLE space_messages
    DROP CONSTRAINT chk_space_messages_reaction,
    ADD CONSTRAINT chk_space_messages_reaction CHECK (
        (sender_encrypted_reaction IS NULL AND recipient_encrypted_reaction IS NULL)
        OR (sender_encrypted_reaction IS NOT NULL AND recipient_encrypted_reaction IS NOT NULL
            AND recipient_liked_at IS NOT NULL AND kind IN ('regular', 'post_reply') AND NOT is_deleted)
    ) NOT VALID;
