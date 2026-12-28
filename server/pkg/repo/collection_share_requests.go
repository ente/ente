package repo

import (
	"context"
	"database/sql"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/pkg/utils/crypto"
	"github.com/ente/museum/pkg/utils/time"
	"github.com/ente/stacktrace"
	"github.com/lib/pq"
)

func getRecipientsRequiringAcceptance(ctx context.Context, tx *sql.Tx, inviterID int64, recipientIDs []int64) ([]int64, error) {
	var pendingRecipientIDs pq.Int64Array
	err := tx.QueryRowContext(ctx, `
		SELECT ARRAY(
			SELECT r.user_id FROM remote_store r
			WHERE r.user_id = ANY($2) AND r.key_name = $3 AND r.key_value = 'true'
			AND NOT EXISTS (
				SELECT 1 FROM users inviter
				JOIN users recipient ON recipient.family_admin_id = inviter.family_admin_id
				WHERE inviter.user_id = $1 AND recipient.user_id = r.user_id
			)
			AND NOT EXISTS (
				SELECT 1 FROM collection_share_auto_accept
				WHERE recipient_user_id = r.user_id AND inviter_user_id = $1
			)
			AND NOT EXISTS (
				SELECT 1 FROM collection_shares cs
				JOIN collections c USING (collection_id)
				WHERE cs.to_user_id = r.user_id AND cs.from_user_id = $1 AND cs.inviter_user_id IS NULL
					AND cs.acceptance_status = 'ACCEPTED' AND NOT cs.is_deleted
					AND c.app = 'photos' AND NOT c.is_deleted
			)
		)`, inviterID, pq.Array(recipientIDs), string(ente.IsInternalUser)).Scan(&pendingRecipientIDs)
	return pendingRecipientIDs, stacktrace.Propagate(err, "")
}

func (repo *CollectionRepository) GetPendingCollectionShares(ctx context.Context, recipientID int64) ([]ente.PendingCollectionShare, error) {
	rows, err := repo.DB.QueryContext(ctx, `
		SELECT c.collection_id, c.type, COALESCE(c.name, ''), COALESCE(c.encrypted_name, ''), COALESCE(c.name_decryption_nonce, ''),
			COALESCE(cs.encrypted_key, ''), COALESCE(cs.pq_encrypted_key, ''), cs.role_type, cs.shared_at,
			GREATEST(cs.updation_time, c.updation_time),
			c.owner_id, owner.encrypted_email, owner.email_decryption_nonce,
			inviter.user_id, inviter.encrypted_email, inviter.email_decryption_nonce
		FROM collection_shares cs
		JOIN collections c ON c.collection_id = cs.collection_id
		JOIN users owner ON owner.user_id = c.owner_id
		JOIN users inviter ON inviter.user_id = cs.inviter_user_id
		WHERE cs.to_user_id = $1 AND cs.acceptance_status = 'PENDING' AND NOT cs.is_deleted
			AND EXISTS (SELECT 1 FROM remote_store WHERE user_id = $1 AND key_name = $2 AND key_value = 'true')
			AND c.app = 'photos' AND NOT c.is_deleted
			AND owner.encrypted_email IS NOT NULL AND inviter.encrypted_email IS NOT NULL`, recipientID, string(ente.IsInternalUser))
	if err != nil {
		return nil, stacktrace.Propagate(err, "")
	}
	defer rows.Close()

	shares := make([]ente.PendingCollectionShare, 0)
	for rows.Next() {
		var share ente.PendingCollectionShare
		var ownerEmail, ownerNonce, inviterEmail, inviterNonce []byte
		if err := rows.Scan(&share.ID, &share.Type, &share.Name, &share.EncryptedName, &share.NameDecryptionNonce,
			&share.EncryptedKey, &share.PQEncryptedKey, &share.Role, &share.SharedAt, &share.UpdationTime,
			&share.Owner.ID, &ownerEmail, &ownerNonce, &share.InvitedBy.ID, &inviterEmail, &inviterNonce); err != nil {
			return nil, stacktrace.Propagate(err, "")
		}
		if share.Name != "" {
			share.EncryptedName = ""
			share.NameDecryptionNonce = ""
		}
		share.Owner.Email, err = crypto.Decrypt(ownerEmail, repo.SecretEncryptionKey, ownerNonce)
		if err != nil {
			return nil, stacktrace.Propagate(err, "failed to decrypt owner email")
		}
		if share.InvitedBy.ID == share.Owner.ID {
			share.InvitedBy.Email = share.Owner.Email
		} else {
			share.InvitedBy.Email, err = crypto.Decrypt(inviterEmail, repo.SecretEncryptionKey, inviterNonce)
			if err != nil {
				return nil, stacktrace.Propagate(err, "failed to decrypt inviter email")
			}
		}
		shares = append(shares, share)
	}
	if err := rows.Err(); err != nil {
		return nil, stacktrace.Propagate(err, "")
	}
	return shares, nil
}

func (repo *CollectionRepository) RespondToCollectionShareRequest(
	ctx context.Context,
	recipientID, inviterID int64,
	collectionIDs []int64,
	accept, autoAcceptFuture bool,
) error {
	savePreference := accept && autoAcceptFuture
	_, err := repo.DB.ExecContext(ctx, `
		WITH matching_shares AS (
			SELECT cs.collection_id, cs.from_user_id, cs.to_user_id, cs.acceptance_status
			FROM collection_shares cs
			JOIN collections c USING (collection_id)
			WHERE cs.to_user_id = $1
				AND EXISTS (SELECT 1 FROM remote_store WHERE user_id = $1 AND key_name = $7 AND key_value = 'true')
				AND cs.inviter_user_id = $2
				AND cs.collection_id = ANY($3)
				AND (cs.acceptance_status = 'PENDING' OR ($6 AND cs.acceptance_status = 'ACCEPTED'))
				AND NOT cs.is_deleted
				AND c.app = 'photos'
				AND NOT c.is_deleted
			ORDER BY cs.collection_id
			FOR NO KEY UPDATE
		), updated_shares AS (
			UPDATE collection_shares cs
			SET acceptance_status = (CASE WHEN $4 THEN 'ACCEPTED' ELSE 'DECLINED' END)::share_acceptance_status,
				is_deleted = NOT $4,
				shared_at = CASE WHEN $4 THEN $5 ELSE cs.shared_at END,
				updation_time = GREATEST(cs.updation_time + 1, $5)
			FROM matching_shares m
			WHERE m.acceptance_status = 'PENDING'
				AND cs.collection_id = m.collection_id
				AND cs.from_user_id = m.from_user_id
				AND cs.to_user_id = m.to_user_id
			RETURNING cs.collection_id
		), saved_preference AS (
			INSERT INTO collection_share_auto_accept (recipient_user_id, inviter_user_id)
			SELECT $1, $2 WHERE $6 AND EXISTS (SELECT 1 FROM matching_shares)
			ON CONFLICT DO NOTHING
		)
		UPDATE collections
		SET updation_time = GREATEST(updation_time + 1, $5)
		WHERE collection_id IN (SELECT collection_id FROM updated_shares)`,
		recipientID, inviterID, pq.Array(collectionIDs), accept, time.Microseconds(), savePreference, string(ente.IsInternalUser))
	return stacktrace.Propagate(err, "")
}
