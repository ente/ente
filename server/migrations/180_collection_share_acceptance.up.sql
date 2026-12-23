CREATE TYPE share_acceptance_status AS ENUM ('PENDING', 'ACCEPTED', 'DECLINED');

ALTER TABLE collection_shares
    ADD COLUMN acceptance_status share_acceptance_status NOT NULL DEFAULT 'ACCEPTED',
    ADD COLUMN invited_by_user_id BIGINT REFERENCES users(user_id) ON DELETE SET NULL;

CREATE TABLE collection_share_auto_accept (
    recipient_user_id BIGINT NOT NULL REFERENCES users(user_id) ON DELETE CASCADE,
    inviter_user_id   BIGINT NOT NULL REFERENCES users(user_id) ON DELETE CASCADE,
    PRIMARY KEY (recipient_user_id, inviter_user_id),
    CHECK (recipient_user_id <> inviter_user_id)
);

CREATE INDEX collection_share_auto_accept_inviter_idx ON collection_share_auto_accept (inviter_user_id);
