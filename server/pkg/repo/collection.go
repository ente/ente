package repo

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"github.com/ente/museum/pkg/repo/public"
	"slices"
	"strconv"
	t "time"

	"github.com/prometheus/client_golang/prometheus"

	"github.com/sirupsen/logrus"

	"github.com/ente/stacktrace"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/pkg/utils/crypto"
	"github.com/ente/museum/pkg/utils/dbmetrics"
	"github.com/ente/museum/pkg/utils/time"
	"github.com/lib/pq"
)

type CollectionRepository struct {
	DB                  *sql.DB
	FileRepo            *FileRepository
	CollectionLinkRepo  *public.CollectionLinkRepo
	TrashRepo           *TrashRepository
	SecretEncryptionKey []byte
	QueueRepo           *QueueRepository
	LatencyLogger       *prometheus.HistogramVec
}

type SharedCollection struct {
	CollectionID int64
	ToUserID     int64
	FromUserID   int64
}

type CollectionShareItem struct {
	ToUserID       int64
	EncryptedKey   string
	PQEncryptedKey string
	Role           ente.CollectionParticipantRole
}

func (repo *CollectionRepository) Create(c ente.Collection) (ente.Collection, error) {

	if !ente.App(c.App).IsValidForCollection() {
		return ente.Collection{}, ente.ErrInvalidApp
	}

	err := repo.DB.QueryRow(`INSERT INTO collections(owner_id, encrypted_key, key_decryption_nonce, name, encrypted_name, name_decryption_nonce, type, attributes, updation_time, magic_metadata, pub_magic_metadata, app, kek_encrypted_key, kek_key_decryption_nonce)
        VALUES($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, NULLIF($13, ''), NULLIF($14, '')) RETURNING collection_id`,
		c.Owner.ID, c.EncryptedKey, c.KeyDecryptionNonce, c.Name, c.EncryptedName, c.NameDecryptionNonce, c.Type, c.Attributes, c.UpdationTime, c.MagicMetadata, c.PublicMagicMetadata, c.App, c.KEKEncryptedKey, c.KEKKeyDecryptionNonce).Scan(&c.ID)
	if err != nil {
		if err.Error() == "pq: duplicate key value violates unique constraint \"collections_favorites_constraint_index\"" ||
			err.Error() == "pq: duplicate key value violates unique constraint \"collections_favorites_constraint_index_v2\"" {
			return ente.Collection{}, ente.ErrFavoriteCollectionAlreadyExist
		} else if err.Error() == "pq: duplicate key value violates unique constraint \"collections_uncategorized_constraint_index_v2\"" {
			return ente.Collection{}, ente.ErrUncategorizeCollectionAlreadyExists
		}
	}
	return c, stacktrace.Propagate(err, "")
}

func (repo *CollectionRepository) Get(collectionID int64) (ente.Collection, error) {
	row := repo.DB.QueryRow(`SELECT collection_id, app, owner_id, encrypted_key, key_decryption_nonce, name, encrypted_name, name_decryption_nonce, type, attributes, updation_time, is_deleted, magic_metadata, pub_magic_metadata, COALESCE(kek_encrypted_key, ''), COALESCE(kek_key_decryption_nonce, '')
		FROM collections
		WHERE collection_id = $1`, collectionID)
	var c ente.Collection
	var name, encryptedName, nameDecryptionNonce sql.NullString
	if err := row.Scan(&c.ID, &c.App, &c.Owner.ID, &c.EncryptedKey, &c.KeyDecryptionNonce, &name, &encryptedName, &nameDecryptionNonce, &c.Type, &c.Attributes, &c.UpdationTime, &c.IsDeleted, &c.MagicMetadata, &c.PublicMagicMetadata, &c.KEKEncryptedKey, &c.KEKKeyDecryptionNonce); err != nil {
		return c, stacktrace.Propagate(err, "")
	}
	if name.Valid && len(name.String) > 0 {
		c.Name = name.String
	} else {
		c.EncryptedName = encryptedName.String
		c.NameDecryptionNonce = nameDecryptionNonce.String
	}
	app := ente.Photos
	if len(c.App) > 0 && ente.App(c.App).IsValid() {
		app = ente.App(c.App)
	}
	urlMap, err := repo.CollectionLinkRepo.GetCollectionToActivePublicURLMap(context.Background(), []int64{collectionID}, app)
	if err != nil {
		return ente.Collection{}, stacktrace.Propagate(err, "failed to get publicURL info")
	}
	if publicUrls, ok := urlMap[collectionID]; ok {
		c.PublicURLs = publicUrls
	}
	return c, nil
}

func (repo *CollectionRepository) WithSharingDetailsForUser(c ente.Collection, actorUserID int64, includePending bool) (ente.Collection, error) {
	sharees, err := repo.GetSharees(c.ID, includePending)
	if err != nil {
		return ente.Collection{}, stacktrace.Propagate(err, "failed to get sharees info")
	}
	c.Sharees = sharees

	var encryptedEmail, nonce []byte
	err = repo.DB.QueryRow(`SELECT encrypted_email, email_decryption_nonce FROM users WHERE user_id = $1`, c.Owner.ID).
		Scan(&encryptedEmail, &nonce)
	if err != nil {
		if err == sql.ErrNoRows {
			return c, nil
		}
		return ente.Collection{}, stacktrace.Propagate(err, "failed to fetch owner email")
	}
	if len(encryptedEmail) > 0 && len(nonce) > 0 {
		email, err := crypto.Decrypt(encryptedEmail, repo.SecretEncryptionKey, nonce)
		if err != nil {
			return ente.Collection{}, stacktrace.Propagate(err, "failed to decrypt owner email")
		}
		c.Owner.Email = email
	}
	if actorUserID != c.Owner.ID {
		var encryptedKey, pqEncryptedKey sql.NullString
		var sharedAt sql.NullInt64
		err := repo.DB.QueryRow(`SELECT encrypted_key, pq_encrypted_key, magic_metadata, shared_at
			FROM collection_shares
			WHERE collection_id = $1 AND to_user_id = $2 AND NOT is_deleted AND acceptance_status = 'ACCEPTED'`,
			c.ID, actorUserID).Scan(&encryptedKey, &pqEncryptedKey, &c.SharedMagicMetadata, &sharedAt)
		if err != nil {
			return ente.Collection{}, stacktrace.Propagate(err, "failed to fetch sharee encrypted key")
		}
		if !encryptedKey.Valid && !pqEncryptedKey.Valid {
			return ente.Collection{}, stacktrace.Propagate(fmt.Errorf("share key missing for user %d collection %d", actorUserID, c.ID), "")
		}
		c.EncryptedKey = encryptedKey.String
		c.PQEncryptedKey = pqEncryptedKey.String
		c.KEKEncryptedKey = ""
		c.KEKKeyDecryptionNonce = ""
		if sharedAt.Valid {
			c.SharedAt = &sharedAt.Int64
		}
	}
	return c, nil
}
func (repo *CollectionRepository) GetCollectionByType(userID int64, collectionType string, app string) (ente.Collection, error) {
	row := repo.DB.QueryRow(`SELECT collection_id, owner_id, encrypted_key, key_decryption_nonce, name, encrypted_name, name_decryption_nonce, type, attributes, updation_time, is_deleted, magic_metadata, COALESCE(kek_encrypted_key, ''), COALESCE(kek_key_decryption_nonce, '')
        FROM collections
        WHERE owner_id = $1 and type = $2 and app = $3`, userID, collectionType, app)
	var c ente.Collection
	var name, encryptedName, nameDecryptionNonce sql.NullString
	if err := row.Scan(&c.ID, &c.Owner.ID, &c.EncryptedKey, &c.KeyDecryptionNonce, &name, &encryptedName, &nameDecryptionNonce, &c.Type, &c.Attributes, &c.UpdationTime, &c.IsDeleted, &c.MagicMetadata, &c.KEKEncryptedKey, &c.KEKKeyDecryptionNonce); err != nil {
		return c, stacktrace.Propagate(err, "")
	}
	if name.Valid && len(name.String) > 0 {
		c.Name = name.String
	} else {
		c.EncryptedName = encryptedName.String
		c.NameDecryptionNonce = nameDecryptionNonce.String
	}
	return c, nil
}

func (repo *CollectionRepository) GetCollectionsOwnedByUserV2(userID int64, updationTime int64, app ente.App, limit *int64) ([]ente.Collection, error) {
	query := `
		SELECT 
c.collection_id, c.owner_id, c.encrypted_key,c.key_decryption_nonce, c.name, c.encrypted_name, c.name_decryption_nonce, c.type, c.app, c.attributes, c.updation_time, c.is_deleted, c.magic_metadata, c.pub_magic_metadata,
COALESCE(c.kek_encrypted_key, ''), COALESCE(c.kek_key_decryption_nonce, ''),
users.user_id, users.encrypted_email, users.email_decryption_nonce, cs.role_type,
pct.access_token, pct.valid_till, pct.device_limit, pct.created_at, pct.updated_at, pct.pw_hash, pct.pw_nonce, pct.mem_limit, pct.ops_limit, pct.enable_download, pct.enable_collect, pct.enable_comment, pct.enable_join, pct.require_approval, pct.min_role
    FROM collections c
    LEFT JOIN collection_shares cs
    ON (cs.collection_id = c.collection_id AND cs.is_deleted = false)
    LEFT JOIN users 
    ON (cs.to_user_id = users.user_id AND users.encrypted_email IS NOT NULL)
    LEFT JOIN public_collection_tokens pct
    ON (pct.collection_id = c.collection_id and pct.is_disabled=FALSE)
    WHERE c.owner_id = $1 AND c.updation_time > $2 and c.app = $3`
	args := []any{userID, updationTime, string(app)}

	if limit != nil {
		query += " ORDER BY c.updation_time ASC LIMIT $4"
		args = append(args, *limit)
	}
	rows, err := repo.DB.Query(query, args...)
	if err != nil {
		return nil, stacktrace.Propagate(err, "")
	}
	defer rows.Close()
	collectionIDToValMap := map[int64]*ente.Collection{}
	addPublicUrlMap := map[string]bool{}
	result := make([]ente.Collection, 0)
	for rows.Next() {
		var c ente.Collection
		var name, encryptedName, nameDecryptionNonce sql.NullString
		var pctDeviceLimit sql.NullInt32
		var pctEnableDownload, pctEnableCollect, pctEnableComment, pctEnableJoin, pctRequireApproval sql.NullBool
		var shareUserID, pctValidTill, pctCreatedAt, pctUpdatedAt, pctMemLimit, pctOpsLimit sql.NullInt64
		var encryptedEmail, nonce []byte
		var shareeRoleType, pctToken, pctPwHash, pctPwNonce, pctMinRole sql.NullString

		if err := rows.Scan(&c.ID, &c.Owner.ID, &c.EncryptedKey, &c.KeyDecryptionNonce, &name, &encryptedName, &nameDecryptionNonce, &c.Type, &c.App, &c.Attributes, &c.UpdationTime, &c.IsDeleted, &c.MagicMetadata, &c.PublicMagicMetadata,
			&c.KEKEncryptedKey, &c.KEKKeyDecryptionNonce,
			&shareUserID, &encryptedEmail, &nonce, &shareeRoleType,
			&pctToken, &pctValidTill, &pctDeviceLimit, &pctCreatedAt, &pctUpdatedAt, &pctPwHash, &pctPwNonce, &pctMemLimit, &pctOpsLimit, &pctEnableDownload, &pctEnableCollect, &pctEnableComment, &pctEnableJoin, &pctRequireApproval, &pctMinRole); err != nil {
			return nil, stacktrace.Propagate(err, "")
		}

		if _, ok := collectionIDToValMap[c.ID]; !ok {
			if name.Valid && len(name.String) > 0 {
				c.Name = name.String
			} else {
				c.EncryptedName = encryptedName.String
				c.NameDecryptionNonce = nameDecryptionNonce.String
			}
			c.Sharees = make([]ente.CollectionUser, 0)
			c.PublicURLs = make([]ente.PublicURL, 0)
			collectionIDToValMap[c.ID] = &c

		}
		currentCollection := collectionIDToValMap[c.ID]
		if shareUserID.Valid {
			sharedUser := ente.CollectionUser{
				ID:   shareUserID.Int64,
				Role: ente.ConvertStringToCollectionParticipantRole(shareeRoleType.String),
			}
			email, err := crypto.Decrypt(encryptedEmail, repo.SecretEncryptionKey, nonce)
			if err != nil {
				return nil, stacktrace.Propagate(err, "")
			}
			sharedUser.Email = email
			currentCollection.Sharees = append(currentCollection.Sharees, sharedUser)
		}

		if pctToken.Valid {
			if _, ok := addPublicUrlMap[pctToken.String]; !ok {
				addPublicUrlMap[pctToken.String] = true
				url := ente.PublicURL{
					URL:             repo.CollectionLinkRepo.GetAlbumUrl(app, pctToken.String),
					DeviceLimit:     int(pctDeviceLimit.Int32),
					ValidTill:       pctValidTill.Int64,
					EnableDownload:  pctEnableDownload.Bool,
					EnableCollect:   pctEnableCollect.Bool,
					EnableComment:   pctEnableComment.Bool,
					PasswordEnabled: pctPwNonce.Valid,
					EnableJoin:      pctEnableJoin.Bool,
					RequireApproval: pctRequireApproval.Bool,
				}
				if pctPwNonce.Valid {
					url.Nonce = &pctPwNonce.String
					url.MemLimit = &pctMemLimit.Int64
					url.OpsLimit = &pctOpsLimit.Int64
				}
				if pctMinRole.Valid {
					role := ente.ConvertStringToCollectionParticipantRole(pctMinRole.String)
					rolePtr := role
					url.MinRole = &rolePtr
				}
				currentCollection.PublicURLs = append(currentCollection.PublicURLs, url)
			}
		}
	}
	for _, collection := range collectionIDToValMap {
		result = append(result, *collection)
	}
	return result, nil
}

func (repo *CollectionRepository) GetCollectionsSharedWithUser(userID int64, updationTime int64, app ente.App, limit *int64) ([]ente.Collection, error) {
	query := `
		SELECT collections.collection_id, collections.owner_id,
			CASE WHEN collection_shares.is_deleted THEN NULL ELSE users.encrypted_email END,
			CASE WHEN collection_shares.is_deleted THEN NULL ELSE users.email_decryption_nonce END,
			collection_shares.encrypted_key,
			collection_shares.pq_encrypted_key,
			CASE WHEN collection_shares.is_deleted THEN NULL ELSE collections.name END,
			CASE WHEN collection_shares.is_deleted THEN NULL ELSE collections.encrypted_name END,
			CASE WHEN collection_shares.is_deleted THEN NULL ELSE collections.name_decryption_nonce END,
			collections.type,
			CASE WHEN collection_shares.is_deleted THEN NULL ELSE collections.app::text END,
			CASE WHEN collection_shares.is_deleted THEN NULL ELSE collections.pub_magic_metadata END,
			CASE WHEN collection_shares.is_deleted THEN NULL ELSE collection_shares.magic_metadata END,
			CASE WHEN collection_shares.is_deleted OR collection_shares.acceptance_status <> 'ACCEPTED'
				THEN collection_shares.updation_time
				ELSE GREATEST(collection_shares.updation_time, collections.updation_time) END AS effective_updation_time,
			collection_shares.is_deleted OR collections.is_deleted,
			CASE WHEN collection_shares.is_deleted THEN NULL ELSE collection_shares.role_type END,
			CASE WHEN collection_shares.is_deleted THEN NULL ELSE collection_shares.shared_at END,
			collection_shares.acceptance_status = 'ACCEPTED'
		FROM collections
		INNER JOIN users
			ON collections.owner_id = users.user_id
		INNER JOIN collection_shares
			ON collections.collection_id = collection_shares.collection_id
		WHERE collection_shares.to_user_id = $1
			AND collections.app = $3
			AND (
				(collection_shares.is_deleted = FALSE AND collection_shares.acceptance_status = 'ACCEPTED'
					AND (collections.is_deleted OR users.encrypted_email IS NOT NULL)
					AND (collection_shares.updation_time > $2 OR collections.updation_time > $2))
				OR ((collection_shares.is_deleted OR collection_shares.acceptance_status <> 'ACCEPTED')
					AND collection_shares.updation_time > $2)
			)`
	args := []any{userID, updationTime, string(app)}
	if limit != nil {
		query += " ORDER BY effective_updation_time ASC LIMIT $4"
		args = append(args, *limit)
	}

	rows, err := repo.DB.Query(query, args...)
	if err != nil {
		return nil, stacktrace.Propagate(err, "")
	}
	defer rows.Close()

	collections := make([]ente.Collection, 0)
	shareeRoleByCollection := make(map[int64]ente.CollectionParticipantRole)
	for rows.Next() {
		var c ente.Collection
		var collectionName, encryptedName, nameDecryptionNonce sql.NullString
		var encryptedEmail, emailDecryptionNonce []byte
		var collectionApp, roleType, encryptedKey, pqEncryptedKey sql.NullString
		var sharedAt sql.NullInt64
		var accepted bool
		if err := rows.Scan(&c.ID, &c.Owner.ID, &encryptedEmail, &emailDecryptionNonce, &encryptedKey, &pqEncryptedKey, &collectionName, &encryptedName, &nameDecryptionNonce, &c.Type, &collectionApp, &c.PublicMagicMetadata, &c.SharedMagicMetadata, &c.UpdationTime, &c.IsDeleted, &roleType, &sharedAt, &accepted); err != nil {
			return collections, stacktrace.Propagate(err, "")
		}
		if !accepted {
			collections = append(collections, ente.Collection{
				ID: c.ID, Owner: c.Owner, Type: c.Type, UpdationTime: c.UpdationTime,
				IsDeleted: true, Sharees: []ente.CollectionUser{},
			})
			continue
		}
		c.App = collectionApp.String
		c.EncryptedKey = encryptedKey.String
		c.PQEncryptedKey = pqEncryptedKey.String
		if sharedAt.Valid {
			sharedAtValue := sharedAt.Int64
			c.SharedAt = &sharedAtValue
		}
		if collectionName.Valid && len(collectionName.String) > 0 {
			c.Name = collectionName.String
		} else {
			c.EncryptedName = encryptedName.String
			c.NameDecryptionNonce = nameDecryptionNonce.String
		}
		// Unshared collections appear deleted, and their former owner's email may
		// no longer be decryptable.
		if c.IsDeleted {
			c.Owner.Email = ""
		} else {
			email, err := crypto.Decrypt(encryptedEmail, repo.SecretEncryptionKey, emailDecryptionNonce)
			if err != nil {
				return collections, stacktrace.Propagate(err, "failed to decrypt email")
			}
			c.Owner.Email = email
		}
		c.Sharees = make([]ente.CollectionUser, 0)
		role := ente.ConvertStringToCollectionParticipantRole(roleType.String)
		if role == ente.UNKNOWN {
			role = ente.VIEWER
		}
		shareeRoleByCollection[c.ID] = role
		collections = append(collections, c)
	}

	collectionIDs := make([]int64, 0, len(collections))
	var adminCollectionIDs []int64
	for _, collection := range collections {
		if collection.IsDeleted {
			continue
		}
		collectionIDs = append(collectionIDs, collection.ID)
		if shareeRoleByCollection[collection.ID] == ente.ADMIN {
			adminCollectionIDs = append(adminCollectionIDs, collection.ID)
		}
	}
	if len(collectionIDs) > 0 {
		shareesByCollection, err := repo.getShareesForCollections(collectionIDs, adminCollectionIDs)
		if err != nil {
			return collections, stacktrace.Propagate(err, "failed to get sharees")
		}
		urlMap, err := repo.CollectionLinkRepo.GetCollectionToActivePublicURLMap(context.Background(), collectionIDs, app)
		if err != nil {
			return nil, stacktrace.Propagate(err, "failed to get public URLs")
		}
		for idx := range collections {
			if collections[idx].IsDeleted {
				collections[idx].PublicURLs = []ente.PublicURL{}
				continue
			}
			collections[idx].Sharees = shareesByCollection[collections[idx].ID]
			role := shareeRoleByCollection[collections[idx].ID]
			collections[idx].PublicURLs = ente.FilterPublicURLsForRole(urlMap[collections[idx].ID], role)
		}
	} else {
		for idx := range collections {
			collections[idx].PublicURLs = []ente.PublicURL{}
		}
	}
	return collections, nil
}

func (repo *CollectionRepository) GetCollectionIDsSharedWithUser(userID int64) ([]int64, error) {
	rows, err := repo.DB.Query(`
		SELECT collection_id
		FROM collection_shares
		WHERE to_user_id = $1 AND NOT is_deleted AND acceptance_status = 'ACCEPTED'`, userID)
	if err != nil {
		return nil, stacktrace.Propagate(err, "")
	}
	defer rows.Close()

	cIDs := make([]int64, 0)
	for rows.Next() {
		var cID int64
		if err := rows.Scan(&cID); err != nil {
			return cIDs, stacktrace.Propagate(err, "")
		}
		cIDs = append(cIDs, cID)
	}
	return cIDs, nil
}

func (repo *CollectionRepository) FilterNonDeletedCollectionIDs(collectionIDs []int64, app ente.App) ([]int64, error) {
	if len(collectionIDs) == 0 {
		return nil, nil
	}
	rows, err := repo.DB.Query(`
		SELECT collection_id
		FROM collections
		WHERE collection_id = ANY($1)
		  AND is_deleted = FALSE
		  AND app = $2
	`, pq.Array(collectionIDs), app)
	if err != nil {
		return nil, stacktrace.Propagate(err, "")
	}
	defer rows.Close()

	result := make([]int64, 0, len(collectionIDs))
	for rows.Next() {
		var collectionID int64
		if err := rows.Scan(&collectionID); err != nil {
			return nil, stacktrace.Propagate(err, "")
		}
		result = append(result, collectionID)
	}
	if err := rows.Err(); err != nil {
		return nil, stacktrace.Propagate(err, "")
	}
	return result, nil
}

func (repo *CollectionRepository) GetCollectionsSharedWithOrByUser(userID int64) ([]int64, error) {
	rows, err := repo.DB.Query(`
		SELECT collection_id
		FROM collection_shares
		WHERE NOT is_deleted
			AND (from_user_id = $1 OR (to_user_id = $1 AND acceptance_status = 'ACCEPTED'))`, userID)
	if err != nil {
		return nil, stacktrace.Propagate(err, "")
	}
	defer rows.Close()

	cIDs := make([]int64, 0)
	for rows.Next() {
		var cID int64
		if err := rows.Scan(&cID); err != nil {
			return cIDs, stacktrace.Propagate(err, "")
		}
		cIDs = append(cIDs, cID)
	}
	return cIDs, nil

}

func (repo *CollectionRepository) GetCollectionIDsOwnedByUser(userID int64) (map[int64]bool, error) {
	rows, err := repo.DB.Query(`
		SELECT collection_id, is_deleted
		FROM collections
		WHERE owner_id = $1
		AND is_deleted = $2`, userID, false)
	if err != nil {
		return nil, stacktrace.Propagate(err, "")
	}
	defer rows.Close()

	result := make(map[int64]bool, 0)

	for rows.Next() {
		var cID int64
		var isDeleted bool
		if err := rows.Scan(&cID, &isDeleted); err != nil {
			return result, stacktrace.Propagate(err, "")
		}
		result[cID] = isDeleted
	}
	return result, nil
}

func (repo *CollectionRepository) GetAllSharedCollections(ctx context.Context, userID int64) ([]SharedCollection, error) {
	rows, err := repo.DB.QueryContext(ctx, `SELECT collection_id, to_user_id, from_user_id
		FROM collection_shares
		WHERE (to_user_id = $1 or from_user_id = $1)
		AND is_deleted = $2`, userID, false)
	if err != nil {
		return nil, stacktrace.Propagate(err, "")
	}
	defer rows.Close()
	result := make([]SharedCollection, 0)
	for rows.Next() {
		logrus.Info("reading row")
		var sharedCollection SharedCollection
		if err := rows.Scan(&sharedCollection.CollectionID, &sharedCollection.ToUserID, &sharedCollection.FromUserID); err != nil {
			logrus.WithError(err).Info("failed to scan")
			return result, stacktrace.Propagate(err, "")
		}
		result = append(result, sharedCollection)
	}
	if err := rows.Err(); err != nil {
		return nil, stacktrace.Propagate(err, "failed to read collection shares for access reset")
	}
	return result, nil
}

func (repo *CollectionRepository) GetCollectionShareeRole(cID int64, userID int64) (*ente.CollectionParticipantRole, error) {
	var role *ente.CollectionParticipantRole
	err := repo.DB.QueryRow(`SELECT role_type FROM collection_shares
		WHERE collection_id = $1 AND to_user_id = $2 AND NOT is_deleted AND acceptance_status = 'ACCEPTED'`,
		cID, userID).Scan(&role)
	return role, stacktrace.Propagate(err, "")
}

func (repo *CollectionRepository) GetOwnerID(collectionID int64) (int64, error) {
	row := repo.DB.QueryRow(`SELECT owner_id FROM collections WHERE collection_id = $1`, collectionID)
	var ownerID int64
	err := row.Scan(&ownerID)
	return ownerID, stacktrace.Propagate(err, "failed to get collection owner")
}

func (repo *CollectionRepository) Share(
	collectionID int64,
	fromUserID int64,
	toUserID int64,
	encryptedKey string,
	pqEncryptedKey string,
	role ente.CollectionParticipantRole,
	updationTime int64,
	inviterID int64,
	checkInviterTrust bool,
	viaLink bool) (bool, error) {
	if role != ente.VIEWER && role != ente.COLLABORATOR && role != ente.ADMIN {
		return false, stacktrace.Propagate(ente.NewBadRequestError(nil), "invalid share role")
	}
	context := context.Background()
	tx, err := repo.DB.BeginTx(context, nil)
	if err != nil {
		return false, stacktrace.Propagate(err, "")
	}
	defer tx.Rollback()
	status := "ACCEPTED"
	if checkInviterTrust {
		pendingRecipientIDs, err := getRecipientsRequiringAcceptance(context, tx, inviterID, []int64{toUserID})
		if err != nil {
			return false, stacktrace.Propagate(err, "")
		}
		if len(pendingRecipientIDs) > 0 {
			status = "PENDING"
		}
	}
	var accepted bool
	err = tx.QueryRowContext(context, `INSERT INTO collection_shares AS cs
			(collection_id, from_user_id, to_user_id, encrypted_key, pq_encrypted_key,
			 role_type, updation_time, shared_at, inviter_user_id, acceptance_status)
		VALUES ($1, $2, $3, NULLIF($4, ''), NULLIF($5, ''), $6, $7, $7, $8, $9)
		ON CONFLICT (collection_id, from_user_id, to_user_id)
		DO UPDATE SET
			is_deleted = FALSE,
			updation_time = EXCLUDED.updation_time,
			role_type = CASE WHEN $10 AND NOT cs.is_deleted
				THEN GREATEST(cs.role_type, EXCLUDED.role_type) ELSE EXCLUDED.role_type END,
			shared_at = CASE WHEN cs.is_deleted OR ($10 AND cs.acceptance_status = 'PENDING')
				THEN EXCLUDED.shared_at ELSE cs.shared_at END,
			inviter_user_id = CASE WHEN cs.is_deleted OR ($10 AND cs.acceptance_status = 'PENDING')
				THEN EXCLUDED.inviter_user_id ELSE cs.inviter_user_id END,
			acceptance_status = CASE WHEN cs.is_deleted OR $10 THEN EXCLUDED.acceptance_status ELSE cs.acceptance_status END
		RETURNING acceptance_status = 'ACCEPTED'`,
		collectionID, fromUserID, toUserID, encryptedKey, pqEncryptedKey, role, updationTime, inviterID, status, viaLink).Scan(&accepted)
	if err != nil {
		return false, stacktrace.Propagate(err, "")
	}
	result, err := tx.ExecContext(context, `UPDATE collections SET updation_time = $1
		WHERE collection_id = $2 AND is_deleted = FALSE`, updationTime, collectionID)
	if err != nil {
		return false, stacktrace.Propagate(err, "")
	}
	updated, err := result.RowsAffected()
	if err != nil {
		return false, stacktrace.Propagate(err, "")
	}
	if updated == 0 {
		return false, stacktrace.Propagate(ente.ErrCollectionDeleted, "")
	}
	if err := tx.Commit(); err != nil {
		return false, stacktrace.Propagate(err, "")
	}
	return accepted, nil
}

func (repo *CollectionRepository) BatchShare(
	ctx context.Context,
	collectionID int64,
	fromUserID int64,
	shares []CollectionShareItem,
	updationTime int64,
	inviterID int64,
	checkInviterTrust bool,
) ([]int64, error) {
	toUserIDs := make([]int64, len(shares))
	encryptedKeys := make([]string, len(shares))
	pqEncryptedKeys := make([]string, len(shares))
	roles := make([]string, len(shares))
	for index, share := range shares {
		toUserIDs[index] = share.ToUserID
		encryptedKeys[index] = share.EncryptedKey
		pqEncryptedKeys[index] = share.PQEncryptedKey
		roles[index] = string(share.Role)
	}

	tx, err := repo.DB.BeginTx(ctx, nil)
	if err != nil {
		return nil, stacktrace.Propagate(err, "")
	}
	defer tx.Rollback()

	var pendingRecipientIDs []int64
	if checkInviterTrust {
		pendingRecipientIDs, err = getRecipientsRequiringAcceptance(ctx, tx, inviterID, toUserIDs)
		if err != nil {
			return nil, stacktrace.Propagate(err, "")
		}
	}
	var acceptedRecipientIDs pq.Int64Array
	err = tx.QueryRowContext(ctx, `WITH saved AS (
		INSERT INTO collection_shares AS cs
			(collection_id, from_user_id, to_user_id, encrypted_key, pq_encrypted_key,
			 role_type, updation_time, shared_at, inviter_user_id, acceptance_status)
		SELECT $1, $2, input.to_user_id, NULLIF(input.encrypted_key, ''), NULLIF(input.pq_encrypted_key, ''),
			input.role, $3, $3, $8,
			(CASE WHEN input.to_user_id = ANY($9) THEN 'PENDING' ELSE 'ACCEPTED' END)::share_acceptance_status
		FROM unnest($4::bigint[], $5::text[], $6::role_enum[], $7::text[])
			AS input(to_user_id, encrypted_key, role, pq_encrypted_key)
		ORDER BY input.to_user_id
		ON CONFLICT (collection_id, from_user_id, to_user_id)
		DO UPDATE SET
			is_deleted = FALSE,
			updation_time = EXCLUDED.updation_time,
			role_type = EXCLUDED.role_type,
			shared_at = CASE WHEN cs.is_deleted THEN EXCLUDED.shared_at ELSE cs.shared_at END,
			inviter_user_id = CASE WHEN cs.is_deleted THEN EXCLUDED.inviter_user_id ELSE cs.inviter_user_id END,
			acceptance_status = CASE WHEN cs.is_deleted THEN EXCLUDED.acceptance_status ELSE cs.acceptance_status END
		RETURNING to_user_id, acceptance_status
	)
	SELECT ARRAY(SELECT to_user_id FROM saved WHERE acceptance_status = 'ACCEPTED')`,
		collectionID,
		fromUserID,
		updationTime,
		pq.Array(toUserIDs),
		pq.Array(encryptedKeys),
		pq.Array(roles),
		pq.Array(pqEncryptedKeys),
		inviterID,
		pq.Array(pendingRecipientIDs),
	).Scan(&acceptedRecipientIDs)
	if err != nil {
		return nil, stacktrace.Propagate(err, "")
	}

	result, err := tx.ExecContext(ctx, `UPDATE collections SET updation_time = $1
		WHERE collection_id = $2 AND is_deleted = FALSE`, updationTime, collectionID)
	if err != nil {
		return nil, stacktrace.Propagate(err, "")
	}
	updated, err := result.RowsAffected()
	if err != nil {
		return nil, stacktrace.Propagate(err, "")
	}
	if updated == 0 {
		return nil, stacktrace.Propagate(ente.ErrCollectionDeleted, "")
	}
	if err := tx.Commit(); err != nil {
		return nil, stacktrace.Propagate(err, "")
	}
	return acceptedRecipientIDs, nil
}

// ShareAutomatically creates a share without modifying a prior share.
func (repo *CollectionRepository) ShareAutomatically(
	ctx context.Context,
	collectionID int64,
	fromUserID int64,
	toUserID int64,
	encryptedKey string,
	pqEncryptedKey string,
	role ente.CollectionParticipantRole,
	updationTime int64,
) (ente.CollectionShareStatus, error) {
	if role != ente.VIEWER && role != ente.COLLABORATOR && role != ente.ADMIN {
		return "", stacktrace.Propagate(fmt.Errorf("invalid role %s", role), "")
	}
	tx, err := repo.DB.BeginTx(ctx, nil)
	if err != nil {
		return "", stacktrace.Propagate(err, "")
	}
	defer tx.Rollback()

	result, err := tx.ExecContext(ctx, `INSERT INTO collection_shares(
			collection_id, from_user_id, to_user_id, encrypted_key, pq_encrypted_key, updation_time,
			role_type, shared_at, inviter_user_id, acceptance_status
		) VALUES($1, $2, $3, NULLIF($4, ''), NULLIF($8, ''), $5, $6, $7, $2, 'ACCEPTED')
		ON CONFLICT (collection_id, from_user_id, to_user_id)
		DO NOTHING
	`, collectionID, fromUserID, toUserID, encryptedKey, updationTime, role, updationTime, pqEncryptedKey)
	if err != nil {
		return "", stacktrace.Propagate(err, "")
	}
	affected, err := result.RowsAffected()
	if err != nil {
		return "", stacktrace.Propagate(err, "")
	}
	if affected == 0 {
		var isDeleted bool
		err := tx.QueryRowContext(ctx, `SELECT is_deleted
			FROM collection_shares
			WHERE collection_id = $1 AND from_user_id = $2 AND to_user_id = $3`,
			collectionID, fromUserID, toUserID).
			Scan(&isDeleted)
		if err != nil {
			return "", stacktrace.Propagate(err, "")
		}
		if isDeleted {
			return ente.CollectionBlockedPriorRemoval, nil
		}
		return ente.CollectionAlreadyShared, nil
	}

	result, err = tx.ExecContext(ctx, `UPDATE collections SET updation_time = $1 WHERE collection_id = $2 AND is_deleted = FALSE`, updationTime, collectionID)
	if err != nil {
		return "", stacktrace.Propagate(err, "")
	}
	updated, err := result.RowsAffected()
	if err != nil {
		return "", stacktrace.Propagate(err, "")
	}
	if updated == 0 {
		return "", stacktrace.Propagate(ente.ErrCollectionDeleted, "")
	}
	if err := tx.Commit(); err != nil {
		return "", stacktrace.Propagate(err, "")
	}
	return ente.CollectionShared, nil
}

func (repo *CollectionRepository) UpdateShareeMetadata(
	collectionID int64,
	ownerUserID int64,
	shareeUserID int64,
	metadata ente.MagicMetadata,
	updationTime int64) (expectedVersion int64, err error) {
	context := context.Background()
	tx, err := repo.DB.BeginTx(context, nil)
	if err != nil {
		return 0, stacktrace.Propagate(err, "")
	}
	defer tx.Rollback()
	err = tx.QueryRowContext(context, `SELECT COALESCE((magic_metadata->>'version')::bigint, 1) FROM collection_shares
		WHERE collection_id = $1 AND from_user_id = $2 AND to_user_id = $3 AND is_deleted = $4 FOR NO KEY UPDATE`,
		collectionID, ownerUserID, shareeUserID, false).Scan(&expectedVersion)
	if errors.Is(err, sql.ErrNoRows) {
		return 0, stacktrace.Propagate(fmt.Errorf("invalid number of rows affected %d", 0), "")
	}
	if err != nil {
		return 0, stacktrace.Propagate(err, "")
	}
	_, err = tx.ExecContext(context, `UPDATE collection_shares SET magic_metadata = $1, updation_time = $2  WHERE collection_id = $3 AND from_user_id = $4 AND to_user_id = $5 AND is_deleted = $6`,
		metadata, updationTime, collectionID, ownerUserID, shareeUserID, false)
	if err != nil {
		return 0, stacktrace.Propagate(err, "")
	}

	_, err = tx.ExecContext(context, `UPDATE collections SET updation_time = $1 WHERE collection_id = $2`, updationTime, collectionID)
	if err != nil {
		return 0, stacktrace.Propagate(err, "")
	}
	return expectedVersion, stacktrace.Propagate(tx.Commit(), "")
}

func (repo *CollectionRepository) UnShare(collectionID int64, toUserID int64) error {
	_, err := repo.UnShareContext(context.Background(), collectionID, toUserID)
	return err
}

func (repo *CollectionRepository) RepairDeletedCollectionShare(ctx context.Context, collectionID, toUserID int64) (int64, error) {
	result, err := repo.DB.ExecContext(ctx, `UPDATE collection_shares AS cs
		SET is_deleted = TRUE,
			updation_time = GREATEST(cs.updation_time, c.updation_time, $3) + 1
		FROM collections AS c
		WHERE cs.collection_id = c.collection_id
			AND cs.collection_id = $1 AND cs.to_user_id = $2
			AND c.is_deleted = TRUE AND cs.is_deleted = FALSE`,
		collectionID, toUserID, time.Microseconds())
	if err != nil {
		return 0, stacktrace.Propagate(err, "")
	}
	updated, err := result.RowsAffected()
	return updated, stacktrace.Propagate(err, "")
}

func (repo *CollectionRepository) UnShareContext(
	ctx context.Context,
	collectionID int64,
	toUserID int64,
) (ente.CollectionShareStatus, error) {
	updationTime := time.Microseconds()
	tx, err := repo.DB.BeginTx(ctx, nil)
	if err != nil {
		return "", stacktrace.Propagate(err, "")
	}
	defer tx.Rollback()

	status := ente.CollectionAlreadyUnshared
	var isDeleted bool
	err = tx.QueryRowContext(ctx, `SELECT is_deleted
		FROM collection_shares
		WHERE collection_id = $1 AND to_user_id = $2
		FOR UPDATE`, collectionID, toUserID).Scan(&isDeleted)
	if errors.Is(err, sql.ErrNoRows) {
		return ente.CollectionNotShared, nil
	}
	if err != nil {
		return "", stacktrace.Propagate(err, "")
	}
	if !isDeleted {
		status = ente.CollectionUnshared
	}
	_, err = tx.ExecContext(ctx, `UPDATE collection_shares
		SET is_deleted = TRUE, updation_time = $1
		WHERE collection_id = $2 AND to_user_id = $3 AND is_deleted = FALSE`,
		updationTime, collectionID, toUserID)
	if err != nil {
		return "", stacktrace.Propagate(err, "")
	}

	removedIDs, err := queryInt64s(ctx, tx, `UPDATE collection_files
		SET is_deleted = TRUE, updation_time = $1
		WHERE collection_id = $2 AND f_owner_id = $3 AND is_deleted = FALSE
		RETURNING file_id`,
		updationTime, collectionID, toUserID)
	if err != nil {
		return "", stacktrace.Propagate(err, "")
	}
	if _, err := advanceCollectionsUpdationTime(
		ctx, tx, []int64{collectionID}, collectionFileKeys(collectionID, removedIDs), updationTime,
	); err != nil {
		return "", stacktrace.Propagate(err, "")
	}
	if err := tx.Commit(); err != nil {
		return "", stacktrace.Propagate(err, "")
	}
	return status, nil
}

func (repo *CollectionRepository) AddFiles(
	ctx context.Context,
	collectionID int64,
	collectionOwnerID int64,
	files []ente.CollectionFileItem,
	fileOwnerID int64,
) error {
	finishPhase := dbmetrics.Start(dbmetrics.CollectionAddFiles, "begin_with_checkout")
	tx, err := repo.DB.BeginTx(ctx, nil)
	finishPhase(err)
	if err != nil {
		return stacktrace.Propagate(err, "")
	}
	defer tx.Rollback()

	fileIDs := make([]int64, 0, len(files))
	for _, file := range files {
		fileIDs = append(fileIDs, file.ID)
	}
	finishPhase = dbmetrics.Start(dbmetrics.CollectionAddFiles, "lock_files")
	err = lockFiles(ctx, tx, fileOwnerID, fileIDs)
	finishPhase(err)
	if err != nil {
		return stacktrace.Propagate(err, "")
	}
	updationTime := time.Microseconds()
	finishPhase = dbmetrics.Start(dbmetrics.CollectionAddFiles, "check_trash")
	trashedOrDeletedFileIDs, err := repo.TrashRepo.getFilesInTrashOrDeleted(ctx, tx, fileOwnerID, fileIDs)
	finishPhase(err)
	if err != nil {
		return stacktrace.Propagate(err, "failed to check trash state")
	}
	if len(trashedOrDeletedFileIDs) > 0 {
		return stacktrace.Propagate(&ente.ErrFileInTrash, "")
	}
	finishPhase = dbmetrics.Start(dbmetrics.CollectionAddFiles, "check_app")
	app, dbCollectionOwnerID, err := validateCollectionFilesApp(ctx, tx, collectionID, fileIDs)
	finishPhase(err)
	if err != nil {
		return stacktrace.Propagate(err, "failed to validate collection app")
	}
	var filesBecomingActive int64
	if dbCollectionOwnerID == fileOwnerID && len(fileIDs) > 0 {
		finishPhase = dbmetrics.Start(dbmetrics.CollectionAddFiles, "check_file_counts")
		filesBecomingActive, err = inactiveOwnedFileCount(ctx, tx, fileOwnerID, fileIDs)
		finishPhase(err)
		if err != nil {
			return stacktrace.Propagate(err, "failed to calculate file count transition")
		}
	}
	finishPhase = dbmetrics.Start(dbmetrics.CollectionAddFiles, "upsert_memberships")
	err = upsertCollectionFiles(ctx, tx, collectionID, collectionOwnerID, files, fileOwnerID, updationTime)
	finishPhase(err)
	if err != nil {
		return stacktrace.Propagate(err, "")
	}
	finishPhase = dbmetrics.Start(dbmetrics.CollectionAddFiles, "update_collection")
	_, err = advanceCollectionsUpdationTime(ctx, tx, []int64{collectionID}, collectionFileKeys(collectionID, fileIDs), updationTime)
	finishPhase(err)
	if err != nil {
		return stacktrace.Propagate(err, "")
	}
	if filesBecomingActive != 0 {
		photosFileDelta, lockerFileDelta, ok := fileCountDelta(app, filesBecomingActive)
		if !ok {
			return stacktrace.Propagate(ente.ErrInvalidApp, "unsupported collection app %s", app)
		}
		finishPhase = dbmetrics.Start(dbmetrics.CollectionAddFiles, "update_usage")
		_, err = applyUsageChange(ctx, tx, fileOwnerID, usageChange{
			PhotosFileDelta: photosFileDelta,
			LockerFileDelta: lockerFileDelta,
		})
		finishPhase(err)
		if err != nil {
			return stacktrace.Propagate(err, "failed to update file counts")
		}
	}
	finishPhase = dbmetrics.Start(dbmetrics.CollectionAddFiles, "commit")
	err = tx.Commit()
	finishPhase(err)
	return stacktrace.Propagate(err, "")
}

func upsertCollectionFiles(
	ctx context.Context,
	tx *sql.Tx,
	collectionID int64,
	collectionOwnerID int64,
	files []ente.CollectionFileItem,
	fileOwnerID int64,
	updationTime int64,
) error {
	if len(files) == 0 {
		return nil
	}

	fileIDs := make([]int64, 0, len(files))
	encryptedKeys := make([]string, 0, len(files))
	keyDecryptionNonces := make([]string, 0, len(files))
	seenFileIDs := make(map[int64]struct{}, len(files))
	for _, file := range files {
		if _, ok := seenFileIDs[file.ID]; ok {
			continue
		}
		seenFileIDs[file.ID] = struct{}{}
		fileIDs = append(fileIDs, file.ID)
		encryptedKeys = append(encryptedKeys, file.EncryptedKey)
		keyDecryptionNonces = append(keyDecryptionNonces, file.KeyDecryptionNonce)
	}

	_, err := tx.ExecContext(ctx, `INSERT INTO collection_files
			(collection_id, file_id, encrypted_key, key_decryption_nonce, is_deleted, updation_time, c_owner_id, f_owner_id)
		SELECT $1, input.file_id, input.encrypted_key, input.key_decryption_nonce, FALSE, $2, $3, $4
		FROM unnest($5::bigint[], $6::text[], $7::text[])
			AS input(file_id, encrypted_key, key_decryption_nonce)
		ORDER BY input.file_id
		ON CONFLICT ON CONSTRAINT unique_collection_files_cid_fid
		DO UPDATE SET
			is_deleted = EXCLUDED.is_deleted,
			updation_time = EXCLUDED.updation_time,
			action_user = NULL,
			action = NULL,
			created_at = CASE
				WHEN collection_files.is_deleted = TRUE AND EXCLUDED.is_deleted = FALSE
					THEN now_utc_micro_seconds()
				ELSE collection_files.created_at
			END`,
		collectionID,
		updationTime,
		collectionOwnerID,
		fileOwnerID,
		pq.Array(fileIDs),
		pq.Array(encryptedKeys),
		pq.Array(keyDecryptionNonces),
	)
	return stacktrace.Propagate(err, "")
}

func validateCollectionFilesApp(ctx context.Context, tx *sql.Tx, collectionID int64, fileIDs []int64) (ente.App, int64, error) {
	var app ente.App
	var ownerID int64
	err := tx.QueryRowContext(ctx, `SELECT app, owner_id FROM collections WHERE collection_id = $1`, collectionID).Scan(&app, &ownerID)
	if errors.Is(err, sql.ErrNoRows) {
		return "", 0, stacktrace.Propagate(ente.ErrNotFound, "collection %d not found", collectionID)
	}
	if err != nil {
		return "", 0, stacktrace.Propagate(err, "")
	}
	if err := validateFilesForApp(ctx, tx, app, fileIDs); err != nil {
		return "", 0, err
	}
	return app, ownerID, nil
}

func validateFilesForApp(ctx context.Context, tx *sql.Tx, app ente.App, fileIDs []int64) error {
	if !app.IsValidForCollection() {
		return stacktrace.Propagate(ente.ErrInvalidApp, "unsupported collection app %s", app)
	}
	if len(fileIDs) == 0 {
		return nil
	}
	var hasMismatch bool
	err := tx.QueryRowContext(ctx, `SELECT EXISTS (
			SELECT 1 FROM files
			WHERE file_id = ANY($1) AND COALESCE(app, $3) <> $2
		)`, pq.Array(fileIDs), app, ente.Photos).Scan(&hasMismatch)
	if err != nil {
		return stacktrace.Propagate(err, "")
	}
	if hasMismatch {
		return stacktrace.Propagate(ente.ErrInvalidApp, "files do not match collection app %s", app)
	}
	return nil
}

func (repo *CollectionRepository) RestoreFiles(ctx context.Context, userID int64, collectionID int64, newCollectionFiles []ente.CollectionFileItem) error {
	fileIDs := make([]int64, 0, len(newCollectionFiles))
	for _, newFile := range newCollectionFiles {
		fileIDs = append(fileIDs, newFile.ID)
	}

	tx, err := repo.DB.BeginTx(ctx, nil)
	if err != nil {
		return stacktrace.Propagate(err, "")
	}
	defer tx.Rollback()
	if err := lockFiles(ctx, tx, userID, fileIDs); err != nil {
		return stacktrace.Propagate(err, "")
	}
	updationTime := time.Microseconds()
	_, canRestoreAllFiles, err := repo.TrashRepo.getFilesInTrashState(ctx, tx, userID, fileIDs)
	if err != nil {
		return stacktrace.Propagate(err, "")
	}
	if !canRestoreAllFiles {
		return stacktrace.Propagate(ente.ErrBadRequest, "some fileIDs are not restorable")
	}
	filesBecomingActive, err := inactiveOwnedFileCount(ctx, tx, userID, fileIDs)
	if err != nil {
		return stacktrace.Propagate(err, "failed to calculate file count transition")
	}

	if err := upsertCollectionFiles(ctx, tx, collectionID, userID, newCollectionFiles, userID, updationTime); err != nil {
		return stacktrace.Propagate(err, "")
	}
	// Match SuggestAction's membership-before-collection lock order.
	var app ente.App
	var committedTime int64
	if err := tx.QueryRowContext(ctx, `UPDATE collections
		SET updation_time = GREATEST(updation_time + 1, $1)
		WHERE collection_id = $2 AND owner_id = $3 AND is_deleted = FALSE
		RETURNING app, updation_time`, updationTime, collectionID, userID).Scan(&app, &committedTime); err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return stacktrace.Propagate(ente.ErrPermissionDenied, "restore destination is not an active owned collection")
		}
		return stacktrace.Propagate(err, "")
	}
	if committedTime != updationTime && len(fileIDs) > 0 {
		if _, err := tx.ExecContext(ctx, `UPDATE collection_files
			SET updation_time = $1 WHERE collection_id = $2 AND file_id = ANY($3)`,
			committedTime, collectionID, pq.Array(fileIDs)); err != nil {
			return stacktrace.Propagate(err, "failed to reconcile restored collection_files updation_time")
		}
	}

	if err := validateFilesForApp(ctx, tx, app, fileIDs); err != nil {
		return stacktrace.Propagate(err, "failed to validate restore collection app")
	}

	_, err = tx.ExecContext(ctx, `UPDATE trash SET is_restored = true
		 WHERE user_id = $1 and file_id = ANY ($2)`, userID, pq.Array(fileIDs))
	if err != nil {
		return stacktrace.Propagate(err, "")
	}
	if filesBecomingActive != 0 {
		photosFileDelta, lockerFileDelta, ok := fileCountDelta(app, filesBecomingActive)
		if !ok {
			return stacktrace.Propagate(ente.ErrInvalidApp, "unsupported collection app %s", app)
		}
		if _, err := applyUsageChange(ctx, tx, userID, usageChange{
			PhotosFileDelta: photosFileDelta,
			LockerFileDelta: lockerFileDelta,
		}); err != nil {
			return stacktrace.Propagate(err, "failed to update file counts")
		}
	}
	return stacktrace.Propagate(tx.Commit(), "")
}

func (repo *CollectionRepository) RemoveFilesV3(context context.Context, collectionID int64, collectionOwnerID int64, fileIDs []int64) error {
	ownerToFileIDs, err := repo.FileRepo.GetOwnerToFileIDsMap(context, fileIDs)
	if err != nil {
		return stacktrace.Propagate(err, "")
	}
	if _, ok := ownerToFileIDs[collectionOwnerID]; ok {
		return errors.New("can not remove files owned by album owner")
	}

	tx, err := repo.DB.BeginTx(context, nil)
	if err != nil {
		return stacktrace.Propagate(err, "")
	}
	defer tx.Rollback()
	if err := removeCollectionFiles(context, tx, collectionID, fileIDs, nil, time.Microseconds()); err != nil {
		return err
	}
	return stacktrace.Propagate(tx.Commit(), "")
}

type collectionFileKey struct {
	collectionID int64
	fileID       int64
}

func advanceCollectionsUpdationTime(
	ctx context.Context,
	tx *sql.Tx,
	collectionIDs []int64,
	updatedFiles []collectionFileKey,
	candidateTime int64,
) (int64, error) {
	if len(collectionIDs) == 0 {
		return candidateTime, nil
	}
	uniqueIDs := slices.Clone(collectionIDs)
	slices.Sort(uniqueIDs)
	uniqueIDs = slices.Compact(uniqueIDs)
	// Lock collections in ascending ID order so concurrent writers cannot deadlock
	// or backdate collections.updation_time. FOR NO KEY UPDATE avoids conflicting
	// with foreign-key KEY SHARE locks held by concurrent collection_files inserts.
	// Advance each collection independently so an ahead-of-clock timestamp on one
	// collection cannot propagate into another user's account-wide sync cursor.
	rows, err := tx.QueryContext(ctx, `WITH locked AS (
			SELECT collection_id
			FROM collections
			WHERE collection_id = ANY($1)
			ORDER BY collection_id
			FOR NO KEY UPDATE
		)
		UPDATE collections c
		SET updation_time = GREATEST(c.updation_time + 1, $2)
		FROM locked
		WHERE c.collection_id = locked.collection_id
		RETURNING c.collection_id, c.updation_time`, pq.Array(uniqueIDs), candidateTime)
	if err != nil {
		return 0, stacktrace.Propagate(err, "failed to advance collections updation_time")
	}
	defer rows.Close()
	maxCommitted := candidateTime
	bumpedTimes := make(map[int64]int64)
	for rows.Next() {
		var cID, committedTime int64
		if err := rows.Scan(&cID, &committedTime); err != nil {
			return 0, stacktrace.Propagate(err, "failed to scan collection updation_time")
		}
		if committedTime > maxCommitted {
			maxCommitted = committedTime
		}
		if committedTime != candidateTime {
			bumpedTimes[cID] = committedTime
		}
	}
	if err := rows.Err(); err != nil {
		return 0, stacktrace.Propagate(err, "failed to iterate collection updation_time rows")
	}
	if err := rows.Close(); err != nil {
		return 0, stacktrace.Propagate(err, "failed to close collection updation_time rows")
	}
	if len(updatedFiles) > 0 && len(bumpedTimes) > 0 {
		seen := make(map[collectionFileKey]struct{}, len(updatedFiles))
		var pairCIDs, pairFIDs, pairTimes []int64
		for _, pair := range updatedFiles {
			committedTime, ok := bumpedTimes[pair.collectionID]
			if !ok {
				continue
			}
			if _, dup := seen[pair]; dup {
				continue
			}
			seen[pair] = struct{}{}
			pairCIDs = append(pairCIDs, pair.collectionID)
			pairFIDs = append(pairFIDs, pair.fileID)
			pairTimes = append(pairTimes, committedTime)
		}
		if len(pairCIDs) > 0 {
			if _, err := tx.ExecContext(ctx, `UPDATE collection_files cf
				SET updation_time = input.updation_time
				FROM unnest($1::bigint[], $2::bigint[], $3::bigint[]) AS input(collection_id, file_id, updation_time)
				WHERE cf.collection_id = input.collection_id AND cf.file_id = input.file_id`,
				pq.Array(pairCIDs), pq.Array(pairFIDs), pq.Array(pairTimes)); err != nil {
				return 0, stacktrace.Propagate(err, "failed to reconcile collection_files updation_time")
			}
		}
	}
	return maxCommitted, nil
}

func queryInt64s(ctx context.Context, tx *sql.Tx, query string, args ...any) ([]int64, error) {
	rows, err := tx.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	values := make([]int64, 0)
	for rows.Next() {
		var v int64
		if err := rows.Scan(&v); err != nil {
			return nil, err
		}
		values = append(values, v)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	if err := rows.Close(); err != nil {
		return nil, err
	}
	return values, nil
}

func queryCollectionFileKeys(ctx context.Context, tx *sql.Tx, query string, args ...any) ([]collectionFileKey, error) {
	rows, err := tx.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	keys := make([]collectionFileKey, 0)
	for rows.Next() {
		var k collectionFileKey
		if err := rows.Scan(&k.collectionID, &k.fileID); err != nil {
			return nil, err
		}
		keys = append(keys, k)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	if err := rows.Close(); err != nil {
		return nil, err
	}
	return keys, nil
}

func collectionFileKeys(collectionID int64, fileIDs []int64) []collectionFileKey {
	keys := make([]collectionFileKey, 0, len(fileIDs))
	for _, fID := range fileIDs {
		keys = append(keys, collectionFileKey{collectionID: collectionID, fileID: fID})
	}
	return keys
}

func advanceUpdatedCollectionFiles(
	ctx context.Context,
	tx *sql.Tx,
	updatedFiles []collectionFileKey,
	candidateTime int64,
) (int64, error) {
	if len(updatedFiles) == 0 {
		return candidateTime, nil
	}
	collectionIDs := make([]int64, len(updatedFiles))
	for i, pair := range updatedFiles {
		collectionIDs[i] = pair.collectionID
	}
	return advanceCollectionsUpdationTime(ctx, tx, collectionIDs, updatedFiles, candidateTime)
}

func removeCollectionFiles(ctx context.Context, tx *sql.Tx, collectionID int64, fileIDs []int64, extraUpdatedFileIDs []int64, updationTime int64) error {
	updatedFiles := collectionFileKeys(collectionID, extraUpdatedFileIDs)
	if len(fileIDs) > 0 {
		removedIDs, err := queryInt64s(ctx, tx, `UPDATE collection_files
            SET is_deleted = true, updation_time = $1 WHERE collection_id = $2 AND file_id = ANY($3)
            RETURNING file_id`,
			updationTime, collectionID, pq.Array(fileIDs))
		if err != nil {
			return stacktrace.Propagate(err, "")
		}
		updatedFiles = append(updatedFiles, collectionFileKeys(collectionID, removedIDs)...)
	}
	_, err := advanceCollectionsUpdationTime(ctx, tx, []int64{collectionID}, updatedFiles, updationTime)
	return stacktrace.Propagate(err, "")
}

func (repo *CollectionRepository) MoveFiles(ctx context.Context,
	toCollectionID int64, fromCollectionID int64,
	fileItems []ente.CollectionFileItem,
	collectionOwner int64,
	fileOwner int64,
) error {
	if collectionOwner != fileOwner {
		return fmt.Errorf("move is not supported when collection and file onwer are different")
	}
	if toCollectionID == fromCollectionID {
		return fmt.Errorf("source and destination collections must differ")
	}
	tx, err := repo.DB.BeginTx(ctx, nil)
	if err != nil {
		return stacktrace.Propagate(err, "")
	}
	defer tx.Rollback()
	fileIDs := make([]int64, 0, len(fileItems))
	for _, file := range fileItems {
		fileIDs = append(fileIDs, file.ID)
	}
	if err := lockFiles(ctx, tx, fileOwner, fileIDs); err != nil {
		return stacktrace.Propagate(err, "")
	}
	updationTime := time.Microseconds()
	trashedOrDeletedFileIDs, err := repo.TrashRepo.getFilesInTrashOrDeleted(ctx, tx, fileOwner, fileIDs)
	if err != nil {
		return stacktrace.Propagate(err, "failed to check trash state")
	}
	if len(trashedOrDeletedFileIDs) > 0 {
		return stacktrace.Propagate(&ente.ErrFileInTrash, "")
	}
	app, toCollectionOwnerID, err := validateCollectionFilesApp(ctx, tx, toCollectionID, fileIDs)
	if err != nil {
		return stacktrace.Propagate(err, "failed to validate destination collection app")
	}
	var filesBecomingActive int64
	if toCollectionOwnerID == fileOwner && len(fileIDs) > 0 {
		filesBecomingActive, err = inactiveOwnedFileCount(ctx, tx, fileOwner, fileIDs)
		if err != nil {
			return stacktrace.Propagate(err, "failed to calculate file count transition")
		}
	}
	if err := upsertCollectionFiles(ctx, tx, toCollectionID, collectionOwner, fileItems, fileOwner, updationTime); err != nil {
		return stacktrace.Propagate(err, "")
	}
	updatedFiles := collectionFileKeys(toCollectionID, fileIDs)
	removedIDs, err := queryInt64s(ctx, tx, `UPDATE collection_files 
		SET is_deleted = $1, updation_time = $2 WHERE collection_id = $3 AND file_id = ANY($4)
		RETURNING file_id`,
		true, updationTime, fromCollectionID, pq.Array(fileIDs))
	if err != nil {
		return stacktrace.Propagate(err, "")
	}
	updatedFiles = append(updatedFiles, collectionFileKeys(fromCollectionID, removedIDs)...)
	if _, err := advanceCollectionsUpdationTime(ctx, tx, []int64{toCollectionID, fromCollectionID}, updatedFiles, updationTime); err != nil {
		return stacktrace.Propagate(err, "")
	}
	if filesBecomingActive != 0 {
		photosFileDelta, lockerFileDelta, ok := fileCountDelta(app, filesBecomingActive)
		if !ok {
			return stacktrace.Propagate(ente.ErrInvalidApp, "unsupported collection app %s", app)
		}
		if _, err := applyUsageChange(ctx, tx, fileOwner, usageChange{
			PhotosFileDelta: photosFileDelta,
			LockerFileDelta: lockerFileDelta,
		}); err != nil {
			return stacktrace.Propagate(err, "failed to update file counts")
		}
	}
	return stacktrace.Propagate(tx.Commit(), "")
}

func (repo *CollectionRepository) GetDiff(collectionID int64, sinceTime int64, limit int, includePending bool) ([]ente.File, error) {
	startTime := t.Now()
	defer func() {
		repo.LatencyLogger.WithLabelValues("CollectionRepo.GetDiff").
			Observe(float64(t.Since(startTime).Milliseconds()))
	}()
	rows, err := repo.DB.Query(`
        SELECT files.file_id, files.owner_id, collection_files.collection_id, collection_files.c_owner_id,
            collection_files.encrypted_key, collection_files.key_decryption_nonce,
            files.file_decryption_header, files.thumbnail_decryption_header,
            files.metadata_decryption_header, files.encrypted_metadata, files.magic_metadata, files.pub_magic_metadata, 
            files.info, collection_files.action_user, collection_files.action, collection_files.is_deleted, collection_files.updation_time, collection_files.created_at,
            collection_files.moderation_status, collection_files.anon_user_id
        FROM files
        INNER JOIN collection_files
        ON collection_files.file_id = files.file_id
            AND collection_files.collection_id = $1
            AND collection_files.updation_time > $2
            AND (NOT $4 OR (collection_files.moderation_status = $5 AND NOT collection_files.is_deleted))
        ORDER BY collection_files.updation_time LIMIT $3`,
		collectionID, sinceTime, limit, includePending, ente.ModerationPending)
	if err != nil {
		return nil, stacktrace.Propagate(err, "")
	}
	return convertRowsToFiles(rows)
}

func (repo *CollectionRepository) GetFilesWithVersion(collectionID int64, updateAtTime int64, includePending bool) ([]ente.File, error) {
	startTime := t.Now()
	defer func() {
		repo.LatencyLogger.WithLabelValues("CollectionRepo.GetFilesWithVersion").
			Observe(float64(t.Since(startTime).Milliseconds()))
	}()
	rows, err := repo.DB.Query(`
        SELECT files.file_id, files.owner_id, collection_files.collection_id, collection_files.c_owner_id,
            collection_files.encrypted_key, collection_files.key_decryption_nonce,
            files.file_decryption_header, files.thumbnail_decryption_header,
            files.metadata_decryption_header, files.encrypted_metadata, files.magic_metadata, files.pub_magic_metadata,
            files.info, collection_files.action_user, collection_files.action, collection_files.is_deleted, collection_files.updation_time, collection_files.created_at,
            collection_files.moderation_status, collection_files.anon_user_id
        FROM files
        INNER JOIN collection_files
        ON collection_files.file_id = files.file_id
            AND collection_files.collection_id = $1
            AND collection_files.updation_time = $2
            AND (NOT $3 OR (collection_files.moderation_status = $4 AND NOT collection_files.is_deleted))`,
		collectionID, updateAtTime, includePending, ente.ModerationPending)
	if err != nil {
		return nil, stacktrace.Propagate(err, "")
	}
	return convertRowsToFiles(rows)
}

func (repo *CollectionRepository) GetFile(collectionID int64, fileID int64) ([]ente.File, error) {
	rows, err := repo.DB.Query(`
        SELECT files.file_id, files.owner_id, collection_files.collection_id, collection_files.c_owner_id,
            collection_files.encrypted_key, collection_files.key_decryption_nonce,
            files.file_decryption_header, files.thumbnail_decryption_header,
            files.metadata_decryption_header, files.encrypted_metadata, files.magic_metadata, files.pub_magic_metadata,
            files.info, collection_files.action_user, collection_files.action, collection_files.is_deleted, collection_files.updation_time, collection_files.created_at,
            collection_files.moderation_status, collection_files.anon_user_id
        FROM files
        INNER JOIN collection_files
        ON collection_files.file_id = files.file_id
            AND collection_files.collection_id = $1
            AND collection_files.file_id = $2`,
		collectionID, fileID)
	if err != nil {
		return nil, stacktrace.Propagate(err, "")
	}
	files, err := convertRowsToFiles(rows)
	if err != nil {
		return nil, stacktrace.Propagate(err, "")
	}
	return files, nil
}

func (repo *CollectionRepository) GetPhotoActivityRecipients(ctx context.Context, collectionID, actorID int64) ([]int64, error) {
	var recipients pq.Int64Array
	err := repo.DB.QueryRowContext(ctx, `
		SELECT ARRAY(
			SELECT c.owner_id WHERE c.owner_id <> $2
			UNION
			SELECT to_user_id FROM collection_shares
			WHERE collection_id = c.collection_id AND NOT is_deleted AND to_user_id <> $2 AND acceptance_status = 'ACCEPTED'
		)
		FROM collections c
		WHERE c.collection_id = $1 AND NOT c.is_deleted AND c.app = 'photos'
	`, collectionID, actorID).Scan(&recipients)
	if err == sql.ErrNoRows {
		return nil, nil
	}
	return recipients, stacktrace.Propagate(err, "")
}

func (repo *CollectionRepository) getShareesForCollections(collectionIDs, includePendingForCollectionIDs []int64) (map[int64][]ente.CollectionUser, error) {
	rows, err := repo.DB.Query(`
		SELECT collection_shares.collection_id, users.user_id, users.encrypted_email, users.email_decryption_nonce, collection_shares.role_type
		FROM users
		INNER JOIN collection_shares ON collection_shares.to_user_id = users.user_id
		WHERE collection_shares.collection_id = ANY($1) AND collection_shares.is_deleted = FALSE AND users.encrypted_email IS NOT NULL
			AND (collection_shares.acceptance_status = 'ACCEPTED' OR collection_shares.collection_id = ANY($2))`,
		pq.Array(collectionIDs), pq.Array(includePendingForCollectionIDs))
	if err != nil {
		return nil, stacktrace.Propagate(err, "")
	}
	defer rows.Close()

	sharees := make(map[int64][]ente.CollectionUser, len(collectionIDs))
	for _, id := range collectionIDs {
		sharees[id] = make([]ente.CollectionUser, 0)
	}
	for rows.Next() {
		var collectionID int64
		var user ente.CollectionUser
		var encryptedEmail, nonce []byte
		if err := rows.Scan(&collectionID, &user.ID, &encryptedEmail, &nonce, &user.Role); err != nil {
			return nil, stacktrace.Propagate(err, "")
		}
		user.Email, err = crypto.Decrypt(encryptedEmail, repo.SecretEncryptionKey, nonce)
		if err != nil {
			return nil, stacktrace.Propagate(err, "")
		}
		sharees[collectionID] = append(sharees[collectionID], user)
	}
	if err := rows.Err(); err != nil {
		return nil, stacktrace.Propagate(err, "")
	}
	return sharees, nil
}

func (repo *CollectionRepository) GetSharees(cID int64, includePending bool) ([]ente.CollectionUser, error) {
	var includePendingForCollectionIDs []int64
	if includePending {
		includePendingForCollectionIDs = []int64{cID}
	}
	shareesByCollection, err := repo.getShareesForCollections([]int64{cID}, includePendingForCollectionIDs)
	if err != nil {
		return nil, stacktrace.Propagate(err, "")
	}
	return shareesByCollection[cID], nil
}

func convertRowsToFileId(rows *sql.Rows) ([]int64, error) {
	fileIDs := make([]int64, 0)
	defer rows.Close()
	for rows.Next() {
		var fileID int64
		if err := rows.Scan(&fileID); err != nil {
			return fileIDs, stacktrace.Propagate(err, "")
		}
		fileIDs = append(fileIDs, fileID)
	}
	return fileIDs, rows.Err()
}

func (repo *CollectionRepository) TrashV3(ctx context.Context, collectionID int64) error {
	log := logrus.WithFields(logrus.Fields{
		"deleting_collection": collectionID,
	})
	collection, err := repo.Get(collectionID)
	if err != nil {
		log.WithError(err).Error("failed to get collection")
		return stacktrace.Propagate(err, "")
	}
	ownerID := collection.Owner.ID
	fileIDs, err := repo.GetCollectionFileIDs(collectionID, ownerID)
	if err != nil {
		log.WithError(err).Error("failed to get fileIDs")
		return stacktrace.Propagate(err, "")
	}
	log.WithField("file_count", len(fileIDs)).Info("Fetched fileIDs")
	batchSize := 2000
	for i := 0; i < len(fileIDs); i += batchSize {
		end := min(i+batchSize, len(fileIDs))
		batch := fileIDs[i:end]
		err := repo.FileRepo.VerifyFileOwner(ctx, batch, ownerID, log)
		if err != nil {
			return stacktrace.Propagate(err, "")
		}
		items := make([]ente.TrashItemRequest, 0)
		for _, fileID := range batch {
			items = append(items, ente.TrashItemRequest{
				FileID:       fileID,
				CollectionID: collectionID,
			})
		}
		err = repo.TrashRepo.TrashFiles(ctx, ownerID, ente.TrashRequest{OwnerID: ownerID, TrashItems: items}, ente.ModerationRejected)
		if err != nil {
			log.WithError(err).Error("failed to trash file")
			return stacktrace.Propagate(err, "")
		}
	}
	count, err := repo.GetCollectionsFilesCount(collectionID)
	if err != nil {
		return stacktrace.Propagate(err, "")
	}
	if count != 0 {
		removedFiles, removeErr := repo.removeAllFilesAddedByOthers(collectionID, ownerID)
		if removeErr != nil {
			return stacktrace.Propagate(removeErr, "")
		}
		if count != removedFiles {
			return fmt.Errorf("investigate: collection %d still has %d files which are not deleted", collectionID, removedFiles-count)
		} else {
			logrus.WithField("collection_id", collectionID).
				WithField("file_count", count).
				WithField("removed_files", removedFiles).
				Info("All files are removed from the collection")
			return nil
		}
	}
	return nil
}

func (repo *CollectionRepository) removeAllFilesAddedByOthers(collectionID int64, cOwnerID int64) (int64, error) {
	var fileIDs []int64
	rows, err := repo.DB.Query(`SELECT file_id FROM collection_files WHERE collection_id = $1 AND is_deleted=false AND f_owner_id IS NOT NULL AND c_owner_id IS NOT NULL AND f_owner_id <> c_owner_id`, collectionID)
	if err != nil {
		return 0, stacktrace.Propagate(err, "")
	}
	defer rows.Close()
	for rows.Next() {
		var fileID int64
		if err := rows.Scan(&fileID); err != nil {
			return 0, stacktrace.Propagate(err, "")
		}
		fileIDs = append(fileIDs, fileID)
	}
	if len(fileIDs) == 0 {
		return 0, nil
	}
	removeErr := repo.RemoveFilesV3(context.Background(), collectionID, cOwnerID, fileIDs)
	if removeErr != nil {
		return 0, stacktrace.Propagate(removeErr, "")
	}
	return int64(len(fileIDs)), nil
}

func (repo *CollectionRepository) ScheduleDelete(collectionID int64) error {
	updationTime := time.Microseconds()
	ctx := context.Background()
	tx, err := repo.DB.BeginTx(ctx, nil)
	if err != nil {
		return stacktrace.Propagate(err, "")
	}
	defer tx.Rollback()
	_, err = tx.ExecContext(ctx, `UPDATE collection_shares 
		SET is_deleted = $1, updation_time = $2 
		WHERE collection_id = $3`, true, updationTime, collectionID)
	if err != nil {
		return stacktrace.Propagate(err, "")
	}
	_, err = tx.ExecContext(ctx, `UPDATE collections 
		SET is_deleted = $1, updation_time = $2 
		WHERE collection_id = $3`, true, updationTime, collectionID)
	if err != nil {
		return stacktrace.Propagate(err, "")
	}
	err = repo.QueueRepo.AddItems(ctx, tx, TrashCollectionQueueV3, []string{strconv.FormatInt(collectionID, 10)})
	if err != nil {
		return stacktrace.Propagate(err, "")
	}
	err = tx.Commit()
	return stacktrace.Propagate(err, "")
}

func (repo *CollectionRepository) Rename(collectionID int64, encryptedName string, nameDecryptionNonce string) error {
	updationTime := time.Microseconds()
	_, err := repo.DB.Exec(`UPDATE collections 
				SET encrypted_name = $1,
					name_decryption_nonce=$2,
					name = NULL,
					updation_time=$3
				WHERE collection_id = $4`,
		encryptedName, nameDecryptionNonce, updationTime, collectionID)
	return stacktrace.Propagate(err, "")
}

func (repo *CollectionRepository) UpdateMagicMetadata(ctx context.Context,
	collectionID int64,
	magicMetadata ente.MagicMetadata,
	isPublicMetadata bool,
) (expectedVersion int64, err error) {
	column := "magic_metadata"
	if isPublicMetadata {
		column = "pub_magic_metadata"
	}
	tx, err := repo.DB.BeginTx(ctx, nil)
	if err != nil {
		return 0, stacktrace.Propagate(err, "")
	}
	defer tx.Rollback()
	err = tx.QueryRowContext(ctx, `SELECT COALESCE((`+column+`->>'version')::bigint, 1)
		FROM collections WHERE collection_id = $1 FOR NO KEY UPDATE`,
		collectionID).Scan(&expectedVersion)
	if err != nil {
		return 0, stacktrace.Propagate(err, "")
	}
	magicMetadata.Version = magicMetadata.Version + 1
	_, err = tx.ExecContext(ctx, `UPDATE collections SET `+column+` = $1, updation_time = $2 WHERE collection_id = $3`,
		magicMetadata, time.Microseconds(), collectionID)
	if err != nil {
		return 0, stacktrace.Propagate(err, "")
	}
	return expectedVersion, stacktrace.Propagate(tx.Commit(), "")
}
