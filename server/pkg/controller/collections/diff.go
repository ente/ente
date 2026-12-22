package collections

import (
	"context"
	"sync"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/pkg/utils/crypto"
	"github.com/ente/stacktrace"
)

func (c *CollectionController) GetOwnedV2(userID int64, sinceTime int64, app ente.App, limit *int64) ([]ente.Collection, error) {
	collections, err := c.CollectionRepo.GetCollectionsOwnedByUserV2(userID, sinceTime, app, limit)
	if err != nil {
		return nil, stacktrace.Propagate(err, "")
	}
	return collections, nil
}

func (c *CollectionController) GetSharedWith(userID int64, sinceTime int64, app ente.App, limit *int64, acceptsPQ bool) ([]ente.Collection, error) {
	collections, err := c.CollectionRepo.GetCollectionsSharedWithUser(userID, sinceTime, app, limit)
	if err != nil {
		return nil, stacktrace.Propagate(err, "")
	}
	readerPQPublicKey := sync.OnceValues(func() (string, error) {
		return c.UserRepo.GetPQPublicKey(userID)
	})
	for i := range collections {
		if err := shareKeyForReader(&collections[i], acceptsPQ, readerPQPublicKey); err != nil {
			return nil, stacktrace.Propagate(err, "")
		}
	}
	return collections, nil
}

func (c *CollectionController) GetPendingShares(ctx context.Context, userID int64, acceptsPQ bool) ([]ente.PendingShare, error) {
	shares, err := c.CollectionRepo.GetPendingCollectionShares(ctx, userID)
	if err != nil {
		return nil, stacktrace.Propagate(err, "")
	}
	readerPQPublicKey := sync.OnceValues(func() (string, error) {
		return c.UserRepo.GetPQPublicKey(userID)
	})
	pending := make([]ente.PendingShare, 0, len(shares))
	for i := range shares {
		share := &shares[i]
		album := &share.Collection
		if err := shareKeyForReader(album, acceptsPQ, readerPQPublicKey); err != nil {
			return nil, stacktrace.Propagate(err, "")
		}
		pending = append(pending, ente.PendingShare{
			ID:                    album.ID,
			Owner:                 ente.BasicUser{ID: album.Owner.ID, Email: album.Owner.Email},
			InvitedBy:             share.InvitedBy,
			Role:                  share.Role,
			Type:                  album.Type,
			SharedAt:              album.SharedAt,
			UpdationTime:          album.UpdationTime,
			Name:                  album.Name,
			EncryptedName:         album.EncryptedName,
			NameDecryptionNonce:   album.NameDecryptionNonce,
			EncryptedKey:          album.EncryptedKey,
			PQEncryptedKey:        album.PQEncryptedKey,
			PQWrappedEncryptedKey: album.PQWrappedEncryptedKey,
		})
	}
	return pending, nil
}

func shareKeyForReader(collection *ente.Collection, acceptsPQ bool, readerPQPublicKey func() (string, error)) error {
	if collection.IsDeleted {
		if acceptsPQ {
			collection.EncryptedKey = ""
		}
		collection.PQEncryptedKey = ""
		return nil
	}
	sealed, err := crypto.SealedCopyForReader(acceptsPQ, collection.EncryptedKey, collection.PQEncryptedKey,
		readerPQPublicKey, crypto.PQInfoCollectionKeyWrapped, crypto.PQAAD(collection.ID))
	if err != nil {
		return err
	}
	collection.EncryptedKey = sealed.Classical
	collection.PQEncryptedKey = sealed.PQ
	collection.PQWrappedEncryptedKey = sealed.PQWrapped
	return nil
}
