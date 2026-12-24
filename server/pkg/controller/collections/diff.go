package collections

import (
	"context"
	"errors"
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

func (c *CollectionController) ReaderPQPublicKey(userID int64) func() (string, error) {
	return sync.OnceValues(func() (string, error) {
		return c.UserRepo.GetPQPublicKey(userID)
	})
}

func (c *CollectionController) GetSharedWith(userID int64, sinceTime int64, app ente.App, limit *int64, acceptsPQ bool, readerPQPublicKey func() (string, error)) ([]ente.Collection, error) {
	collections, err := c.CollectionRepo.GetCollectionsSharedWithUser(userID, sinceTime, app, limit)
	if err != nil {
		return nil, stacktrace.Propagate(err, "")
	}
	for i := range collections {
		if err := shareKeyForReader(&collections[i], acceptsPQ, readerPQPublicKey); err != nil {
			return nil, stacktrace.Propagate(err, "")
		}
	}
	return collections, nil
}

func (c *CollectionController) GetPendingCollectionShares(ctx context.Context, userID int64, acceptsPQ bool, readerPQPublicKey func() (string, error)) ([]ente.PendingCollectionShare, error) {
	shares, err := c.CollectionRepo.GetPendingCollectionShares(ctx, userID)
	if err != nil {
		return nil, stacktrace.Propagate(err, "")
	}
	readableShares := shares[:0]
	for _, share := range shares {
		sealed, err := crypto.SealedCopyForReader(acceptsPQ, share.EncryptedKey, share.PQEncryptedKey,
			readerPQPublicKey, crypto.PQInfoCollectionKeyWrapped, crypto.PQAAD(share.ID))
		if errors.Is(err, ente.ErrClientUpdateRequired) {
			continue
		}
		if err != nil {
			return nil, stacktrace.Propagate(err, "")
		}
		share.EncryptedKey = sealed.Classical
		share.PQEncryptedKey = sealed.PQ
		share.PQWrappedEncryptedKey = sealed.PQWrapped
		readableShares = append(readableShares, share)
	}
	return readableShares, nil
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
