package collections

import (
	"context"
	"fmt"
	"slices"

	"github.com/ente/museum/pkg/controller"
	"github.com/ente/museum/pkg/controller/access"
	"github.com/ente/museum/pkg/controller/email"
	"github.com/ente/museum/pkg/controller/public"
	"github.com/ente/museum/pkg/repo/cast"
	socialrepo "github.com/ente/museum/pkg/repo/social"
	"github.com/ente/museum/pkg/utils/auth"
	"github.com/gin-gonic/gin"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/pkg/repo"
	"github.com/ente/museum/pkg/utils/time"
	"github.com/ente/stacktrace"
	log "github.com/sirupsen/logrus"
)

const (
	CollectionDiffLimit = 2500
)

type CollectionPushNotifier interface {
	NotifyAlbumShare(ctx context.Context, recipients, collectionIDs []int64)
}

type CollectionController struct {
	CollectionLinkCtrl    *public.CollectionLinkController
	EmailCtrl             *email.EmailNotificationController
	PushCtrl              CollectionPushNotifier
	AccessCtrl            access.Controller
	BillingCtrl           *controller.BillingController
	UserLookup            controller.UserLookup
	CollectionRepo        *repo.CollectionRepository
	UserRepo              *repo.UserRepository
	FileRepo              *repo.FileRepository
	QueueRepo             *repo.QueueRepository
	TrashRepo             *repo.TrashRepository
	CastRepo              *cast.Repository
	TaskRepo              *repo.TaskLockRepository
	CollectionActionsRepo *repo.CollectionActionsRepository
	CommentsRepo          *socialrepo.CommentsRepository
	ReactionsRepo         *socialrepo.ReactionsRepository
}

func (c *CollectionController) Create(collection ente.Collection, ownerID int64) (ente.Collection, error) {
	if err := validateOwnedCollectionKey(collection.EncryptedKey, collection.KeyDecryptionNonce); err != nil {
		return ente.Collection{}, err
	}
	if err := validateKEKCollectionKey(collection.KEKEncryptedKey, collection.KEKKeyDecryptionNonce); err != nil {
		return ente.Collection{}, err
	}
	if err := validateCollectionName(collection.Name, collection.EncryptedName, collection.NameDecryptionNonce); err != nil {
		return ente.Collection{}, err
	}
	// Do not allow uploads before the user has configured key attributes.
	if _, keyErr := c.UserRepo.GetKeyAttributes(ownerID); keyErr != nil {
		return ente.Collection{}, stacktrace.Propagate(keyErr, "Unable to get keyAttributes")
	}
	collectionType := collection.Type
	app := collection.App
	collection.Owner.ID = ownerID
	collection.UpdationTime = time.Microseconds()
	// [20th Dec 2022] Patch on server side untill majority of the existing mobile clients upgrade to a version higher > 0.7.0
	// https://github.com/ente/photos-app/pull/725
	if collection.Type == "CollectionType.album" {
		collection.Type = "album"
	}
	if !slices.Contains(ente.ValidCollectionTypes, collection.Type) {
		return ente.Collection{}, stacktrace.Propagate(fmt.Errorf("unexpected collection type %s", collection.Type), "")
	}
	collection, err := c.CollectionRepo.Create(collection)
	if err != nil {
		if err == ente.ErrUncategorizeCollectionAlreadyExists || err == ente.ErrFavoriteCollectionAlreadyExist {
			dbCollection, err := c.CollectionRepo.GetCollectionByType(ownerID, collectionType, app)
			if err != nil {
				return ente.Collection{}, stacktrace.Propagate(err, "")
			}
			if dbCollection.IsDeleted {
				return ente.Collection{}, stacktrace.Propagate(fmt.Errorf("special collection of type : %s is deleted", collectionType), "")
			}
			return dbCollection, nil
		}
		return ente.Collection{}, stacktrace.Propagate(err, "")
	}
	return collection, nil
}

func (c *CollectionController) GetCollection(ctx *gin.Context, userID int64, cID int64) (ente.Collection, error) {
	resp, err := c.AccessCtrl.GetCollection(ctx, &access.GetCollectionParams{
		CollectionID:   cID,
		ActorUserID:    userID,
		IncludeDeleted: true,
	})
	if err != nil {
		return ente.Collection{}, stacktrace.Propagate(err, "")
	}
	collection, err := c.CollectionRepo.WithSharingDetailsForUser(resp.Collection, userID)
	if err != nil {
		return ente.Collection{}, stacktrace.Propagate(err, "")
	}
	if resp.Role != nil && *resp.Role != ente.OWNER {
		collection.MagicMetadata = nil
		collection.PublicURLs = ente.FilterPublicURLsForRole(collection.PublicURLs, *resp.Role)
	}
	if collection.Owner.ID != userID {
		readerPQPublicKey := func() (string, error) { return c.UserRepo.GetPQPublicKey(userID) }
		if err := shareKeyForReader(&collection, auth.AcceptsPQ(ctx), readerPQPublicKey); err != nil {
			return ente.Collection{}, stacktrace.Propagate(err, "")
		}
	}
	return collection, nil
}

func (c *CollectionController) GetFile(ctx *gin.Context, collectionID int64, fileID int64, includePending bool) (*ente.File, error) {
	userID := auth.GetUserID(ctx.Request.Header)
	files, err := c.CollectionRepo.GetFile(collectionID, fileID)
	if err != nil {
		return nil, stacktrace.Propagate(err, "")
	}
	if len(files) == 0 {
		return nil, stacktrace.Propagate(&ente.ErrFileNotFoundInAlbum, "")
	}
	collection, err := c.getCollectionForApp(ctx, collectionID)
	if err != nil {
		return nil, err
	}

	file := files[0]
	if file.OwnerID != userID {
		cIDs, err := c.CollectionRepo.GetCollectionIDsSharedWithUser(userID)
		if err != nil {
			return nil, stacktrace.Propagate(err, "")
		}
		if !slices.Contains(cIDs, collectionID) {
			return nil, stacktrace.Propagate(ente.ErrPermissionDenied, "")
		}
		if file.Action != nil && (*file.Action == ente.ActionRemove || *file.Action == ente.ActionDeleteSuggested) {
			return nil, stacktrace.Propagate(&ente.ErrFileNotFoundInAlbum, "")
		}
		file.MagicMetadata = nil
		file.Action = nil
		file.ActionUserID = nil
	}
	if file.IsDeleted {
		return nil, stacktrace.Propagate(&ente.ErrFileNotFoundInAlbum, "")
	}
	if !isPendingUpload(file) {
		file.ModerationStatus, file.AnonUserID = nil, nil
		return &file, nil
	}
	if !includePending {
		return nil, stacktrace.Propagate(&ente.ErrFileNotFoundInAlbum, "")
	}
	if collection.Owner.ID != userID {
		role, err := c.CollectionRepo.GetCollectionShareeRole(collectionID, userID)
		if err != nil {
			return nil, stacktrace.Propagate(err, "")
		}
		if !canModerate(*role) {
			return nil, stacktrace.Propagate(&ente.ErrFileNotFoundInAlbum, "")
		}
	}
	return &file, nil
}

func (c *CollectionController) TrashV3(ctx *gin.Context, req ente.TrashCollectionV3Request) error {
	if req.KeepFiles == nil {
		return ente.ErrBadRequest
	}
	userID := auth.GetUserID(ctx.Request.Header)
	cID := req.CollectionID
	resp, err := c.AccessCtrl.GetCollection(ctx, &access.GetCollectionParams{
		CollectionID:   cID,
		ActorUserID:    userID,
		IncludeDeleted: true,
		VerifyOwner:    true,
	})
	if err != nil {
		return stacktrace.Propagate(err, "")
	}
	if !resp.Collection.AllowDelete() {
		return stacktrace.Propagate(ente.ErrBadRequest, "deleting albums of type %s is not allowed", resp.Collection.Type)
	}
	if resp.Collection.IsDeleted {
		log.WithFields(log.Fields{
			"c_id":    cID,
			"user_id": userID,
		}).Warning("Collection is already deleted")
		return nil
	}

	if *req.KeepFiles {
		count, err := c.CollectionRepo.GetCollectionsFilesCount(cID)
		if err != nil {
			return stacktrace.Propagate(err, "")
		}
		if count != 0 {
			return stacktrace.Propagate(&ente.ErrCollectionNotEmpty, "Collection file count %d", count)
		}

	}
	err = c.CollectionLinkCtrl.Disable(ctx, cID)
	if err != nil {
		return stacktrace.Propagate(err, "failed to disabled public share url")
	}
	err = c.CastRepo.RevokeTokenForCollection(ctx, cID)
	if err != nil {
		return stacktrace.Propagate(err, "failed to revoke cast token")
	}
	err = c.CollectionRepo.ScheduleDelete(cID)
	if err != nil {
		return stacktrace.Propagate(err, "")
	}
	return nil
}

func (c *CollectionController) Rename(ctx *gin.Context, userID int64, cID int64, encryptedName string, nameDecryptionNonce string) error {
	if err := c.verifyOwnership(ctx, cID, userID); err != nil {
		return stacktrace.Propagate(err, "")
	}
	err := c.CollectionRepo.Rename(cID, encryptedName, nameDecryptionNonce)
	if err != nil {
		return stacktrace.Propagate(err, "")
	}
	return nil
}

func (c *CollectionController) UpdateMagicMetadata(ctx *gin.Context, request ente.UpdateCollectionMagicMetadata, isPublicMetadata bool) error {
	userID := auth.GetUserID(ctx.Request.Header)
	if err := c.verifyOwnership(ctx, request.ID, userID); err != nil {
		return stacktrace.Propagate(err, "")
	}
	// todo: verify version mismatch later. We are not planning to resync collection on clients,
	// so ignore that check until then. Ideally, after file size info sync, we should enable
	expectedVersion, err := c.CollectionRepo.UpdateMagicMetadata(ctx, request.ID, request.MagicMetadata, isPublicMetadata)
	if err != nil {
		return stacktrace.Propagate(err, "")
	}
	route := "owner_private"
	if isPublicMetadata {
		route = "owner_public"
	}
	countMagicMetadataVersion(ctx, route, request.MagicMetadata.Version, expectedVersion)
	return nil
}

func (c *CollectionController) ResetUserSharingAccess(ctx context.Context, userID int64, logger *log.Entry) error {
	logger.Info("disabling shared collections with or by the user")
	sharedCollections, err := c.CollectionRepo.GetAllSharedCollections(ctx, userID)
	if err != nil {
		return stacktrace.Propagate(err, "")
	}
	logger.Info(fmt.Sprintf("shared collections count: %d", len(sharedCollections)))
	for _, shareCollection := range sharedCollections {
		logger.WithField("shared_collection", shareCollection).Info("disable shared collection")
		err = c.CollectionRepo.UnShare(shareCollection.CollectionID, shareCollection.ToUserID)
		if err != nil {
			return stacktrace.Propagate(err, "")
		}
		if cleanupErr := c.removeUserSocialActivity(ctx, shareCollection.CollectionID, shareCollection.ToUserID); cleanupErr != nil {
			return cleanupErr
		}
	}
	err = c.CastRepo.RevokeTokenForUser(ctx, userID)
	if err != nil {
		return stacktrace.Propagate(err, "failed to revoke cast token for user")
	}
	err = c.CollectionLinkCtrl.HandleAccountDeletion(ctx, userID, logger)
	return stacktrace.Propagate(err, "")
}

func (c *CollectionController) HandleAccountDeletion(ctx context.Context, userID int64, logger *log.Entry) error {
	return c.ResetUserSharingAccess(ctx, userID, logger)
}

func (c *CollectionController) getCollectionForApp(ctx *gin.Context, cID int64) (ente.Collection, error) {
	collection, err := c.CollectionRepo.Get(cID)
	if err != nil {
		return ente.Collection{}, stacktrace.Propagate(err, "")
	}
	if app, ok := auth.GetAuthenticatedApp(ctx); ok && collection.App != string(app) {
		return ente.Collection{}, stacktrace.Propagate(ente.ErrPermissionDenied, "collection app mismatch")
	}
	return collection, nil
}

func (c *CollectionController) verifyOwnership(ctx *gin.Context, cID int64, userID int64) error {
	collection, err := c.getCollectionForApp(ctx, cID)
	if err != nil {
		return stacktrace.Propagate(err, "")
	}
	if userID != collection.Owner.ID {
		return stacktrace.Propagate(ente.ErrPermissionDenied, "")
	}
	return nil
}

func (c *CollectionController) removeUserSocialActivity(ctx context.Context, collectionID int64, userID int64) error {
	if c.CommentsRepo != nil {
		if err := c.CommentsRepo.SoftDeleteByCollectionAndUser(ctx, collectionID, userID); err != nil {
			return stacktrace.Propagate(err, "")
		}
	}
	if c.ReactionsRepo != nil {
		if err := c.ReactionsRepo.SoftDeleteByCollectionAndUser(ctx, collectionID, userID); err != nil {
			return stacktrace.Propagate(err, "")
		}
	}
	return nil
}
