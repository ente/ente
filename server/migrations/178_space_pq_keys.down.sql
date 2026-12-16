DO $$ BEGIN
    IF EXISTS (SELECT 1 FROM spaces WHERE pq_public_key IS NOT NULL) THEN
        RAISE EXCEPTION 'Cannot roll back while Spaces have PQ keys';
    END IF;
END $$;
ALTER TABLE space_messages
    DROP CONSTRAINT chk_space_messages_reaction,
    ADD CONSTRAINT chk_space_messages_reaction CHECK (
        (sender_encrypted_reaction IS NULL AND recipient_encrypted_reaction IS NULL)
        OR (
            sender_encrypted_reaction IS NOT NULL
            AND recipient_encrypted_reaction IS NOT NULL
            AND octet_length(sender_encrypted_reaction) = 304
            AND octet_length(recipient_encrypted_reaction) = 304
            AND recipient_liked_at IS NOT NULL
            AND kind IN ('regular', 'post_reply')
            AND is_deleted = FALSE
        )
    );
ALTER TABLE spaces
    DROP COLUMN pq_public_key,
    DROP COLUMN pq_encrypted_secret_key;
