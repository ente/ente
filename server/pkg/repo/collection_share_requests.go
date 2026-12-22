package repo

import (
	"context"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/pkg/utils/crypto"
	"github.com/ente/stacktrace"
)

type PendingCollectionShare struct {
	Collection ente.Collection
	InvitedBy  ente.BasicUser
	Role       ente.CollectionParticipantRole
}

func (repo *CollectionRepository) GetPendingCollectionShares(ctx context.Context, recipientID int64) ([]PendingCollectionShare, error) {
	rows, err := repo.DB.QueryContext(ctx, `
		SELECT c.collection_id, c.type, COALESCE(c.name, ''), COALESCE(c.encrypted_name, ''), COALESCE(c.name_decryption_nonce, ''),
			COALESCE(cs.encrypted_key, ''), COALESCE(cs.pq_encrypted_key, ''), cs.role_type, cs.shared_at,
			GREATEST(cs.updation_time, c.updation_time),
			c.owner_id, owner.encrypted_email, owner.email_decryption_nonce,
			inviter.user_id, inviter.encrypted_email, inviter.email_decryption_nonce
		FROM collection_shares cs
		JOIN collections c ON c.collection_id = cs.collection_id
		JOIN users owner ON owner.user_id = c.owner_id
		JOIN users inviter ON inviter.user_id = cs.invited_by_user_id
		WHERE cs.to_user_id = $1 AND cs.acceptance_status = 'PENDING' AND NOT cs.is_deleted
			AND c.app = 'photos' AND NOT c.is_deleted
			AND owner.encrypted_email IS NOT NULL AND inviter.encrypted_email IS NOT NULL`, recipientID)
	if err != nil {
		return nil, stacktrace.Propagate(err, "")
	}
	defer rows.Close()

	shares := make([]PendingCollectionShare, 0)
	for rows.Next() {
		var share PendingCollectionShare
		c := &share.Collection
		var ownerEmail, ownerNonce, inviterEmail, inviterNonce []byte
		if err := rows.Scan(&c.ID, &c.Type, &c.Name, &c.EncryptedName, &c.NameDecryptionNonce,
			&c.EncryptedKey, &c.PQEncryptedKey, &share.Role, &c.SharedAt, &c.UpdationTime,
			&c.Owner.ID, &ownerEmail, &ownerNonce, &share.InvitedBy.ID, &inviterEmail, &inviterNonce); err != nil {
			return nil, stacktrace.Propagate(err, "")
		}
		c.Owner.Email, err = crypto.Decrypt(ownerEmail, repo.SecretEncryptionKey, ownerNonce)
		if err != nil {
			return nil, stacktrace.Propagate(err, "failed to decrypt owner email")
		}
		share.InvitedBy.Email, err = crypto.Decrypt(inviterEmail, repo.SecretEncryptionKey, inviterNonce)
		if err != nil {
			return nil, stacktrace.Propagate(err, "failed to decrypt inviter email")
		}
		shares = append(shares, share)
	}
	if err := rows.Err(); err != nil {
		return nil, stacktrace.Propagate(err, "")
	}
	return shares, nil
}
