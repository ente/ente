ALTER TABLE key_attributes
    ADD COLUMN pq_public_key TEXT,
    ADD COLUMN pq_encrypted_secret_key TEXT,
    ADD COLUMN pq_secret_key_decryption_nonce TEXT,
    ADD CONSTRAINT key_attributes_pq_all_or_none
        CHECK (num_nonnulls(pq_public_key, pq_encrypted_secret_key, pq_secret_key_decryption_nonce) IN (0, 3))
        NOT VALID;

ALTER TABLE collection_shares
    ALTER COLUMN encrypted_key DROP NOT NULL,
    ADD COLUMN pq_encrypted_key TEXT,
    ADD CONSTRAINT collection_shares_has_key
        CHECK (encrypted_key IS NOT NULL OR pq_encrypted_key IS NOT NULL)
        NOT VALID;

ALTER TABLE collections
    ADD COLUMN kek_encrypted_key TEXT,
    ADD COLUMN kek_key_decryption_nonce TEXT;

ALTER TABLE emergency_contact
    ADD COLUMN pq_encrypted_key TEXT,
    DROP CONSTRAINT chk_encrypted_key_null,
    ADD CONSTRAINT chk_encrypted_key_null
        CHECK ((state IN ('REVOKED', 'DELETED', 'CONTACT_LEFT', 'CONTACT_DENIED')
                AND encrypted_key IS NULL AND pq_encrypted_key IS NULL) OR
               (state NOT IN ('REVOKED', 'DELETED', 'CONTACT_LEFT', 'CONTACT_DENIED')
                AND (encrypted_key IS NOT NULL OR pq_encrypted_key IS NOT NULL)));

ALTER TABLE public_file_tokens
    ADD COLUMN pq_encrypted_share_key TEXT;

ALTER TABLE legacy_kit
    ALTER COLUMN auth_public_key DROP NOT NULL,
    ADD COLUMN pq_auth_public_key TEXT,
    ADD CONSTRAINT legacy_kit_has_auth_public_key
        CHECK ((auth_public_key IS NULL) <> (pq_auth_public_key IS NULL));
