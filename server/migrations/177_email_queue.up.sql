CREATE TABLE email_queue (
    user_id BIGINT NOT NULL REFERENCES users (user_id) ON DELETE CASCADE,
    email TEXT NOT NULL,
    available_at BIGINT NOT NULL,
    PRIMARY KEY (user_id, email)
);

CREATE INDEX email_queue_available_at_idx ON email_queue (available_at);
