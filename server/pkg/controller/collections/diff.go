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
	if err := c.shareKeysForReader(userID, acceptsPQ, collections); err != nil {
		return nil, stacktrace.Propagate(err, "")
	}
	return collections, nil
}

func (c *CollectionController) shareKeysForReader(userID int64, acceptsPQ bool, collections []ente.Collection) error {
	readerPQPublicKey := sync.OnceValues(func() (string, error) {
		return c.UserRepo.GetPQPublicKey(userID)
	})
	for i := range collections {
		collection := &collections[i]
		if collection.IsDeleted {
			collection.PQEncryptedKey = ""
			continue
		}
		sealed, err := crypto.SealedCopyForReader(acceptsPQ, collection.EncryptedKey, collection.PQEncryptedKey,
			readerPQPublicKey, crypto.PQInfoCollectionKeyWrapped, crypto.PQAAD(collection.ID))
		if err != nil {
			return err
		}
		collection.EncryptedKey = sealed.Classical
		collection.PQEncryptedKey = sealed.PQ
		collection.PQWrappedEncryptedKey = sealed.PQWrapped
	}
	return nil
}
