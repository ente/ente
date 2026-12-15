package collections

import (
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
