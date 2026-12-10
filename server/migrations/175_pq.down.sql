DO $$ BEGIN
    IF EXISTS (SELECT 1 FROM key_attributes WHERE pq_public_key IS NOT NULL) THEN
        RAISE EXCEPTION 'Cannot roll back while accounts have PQ keys';
    END IF;
END $$;
ALTER TABLE legacy_kit
    DROP CONSTRAINT legacy_kit_has_auth_public_key,
    DROP COLUMN pq_auth_public_key,
    ALTER COLUMN auth_public_key SET NOT NULL;

ALTER TABLE public_file_tokens
    DROP COLUMN pq_encrypted_share_key;

ALTER TABLE emergency_contact
    DROP CONSTRAINT chk_encrypted_key_null,
    DROP COLUMN pq_encrypted_key,
    ADD CONSTRAINT chk_encrypted_key_null
        CHECK ((state IN ('REVOKED', 'DELETED', 'CONTACT_LEFT', 'CONTACT_DENIED') AND encrypted_key IS NULL) OR
               (state NOT IN ('REVOKED', 'DELETED', 'CONTACT_LEFT', 'CONTACT_DENIED') AND encrypted_key IS NOT NULL));

ALTER TABLE collections
    DROP COLUMN kek_encrypted_key,
    DROP COLUMN kek_key_decryption_nonce;

ALTER TABLE collection_shares
    DROP CONSTRAINT collection_shares_has_key,
    DROP COLUMN pq_encrypted_key,
    ALTER COLUMN encrypted_key SET NOT NULL;

ALTER TABLE key_attributes
    DROP CONSTRAINT key_attributes_pq_all_or_none,
    DROP COLUMN pq_public_key,
    DROP COLUMN pq_encrypted_secret_key,
    DROP COLUMN pq_secret_key_decryption_nonce;
