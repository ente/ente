package collections

import (
	"github.com/ente/museum/ente"
	"github.com/ente/museum/pkg/utils/auth"
	"github.com/ente/stacktrace"
	"github.com/gin-gonic/gin"
)

func (c *CollectionController) AcceptCollectionShareRequest(ctx *gin.Context, req ente.AcceptCollectionShareRequest) error {
	recipientID, err := validateCollectionShareRequest(ctx, req.InviterUserID, req.CollectionIDs)
	if err != nil {
		return err
	}
	return c.CollectionRepo.RespondToCollectionShareRequest(
		ctx.Request.Context(), recipientID, req.InviterUserID, req.CollectionIDs, true, req.AutoAcceptFuture,
	)
}

func (c *CollectionController) DeclineCollectionShareRequest(ctx *gin.Context, req ente.DeclineCollectionShareRequest) error {
	recipientID, err := validateCollectionShareRequest(ctx, req.InviterUserID, req.CollectionIDs)
	if err != nil {
		return err
	}
	return c.CollectionRepo.RespondToCollectionShareRequest(
		ctx.Request.Context(), recipientID, req.InviterUserID, req.CollectionIDs, false, false,
	)
}

func validateCollectionShareRequest(ctx *gin.Context, inviterID int64, collectionIDs []int64) (int64, error) {
	recipientID := auth.GetUserID(ctx.Request.Header)
	app, ok := auth.GetAuthenticatedApp(ctx)
	if !ok || recipientID <= 0 {
		return 0, stacktrace.Propagate(ente.ErrAuthenticationRequired, "")
	}
	if app != ente.Photos {
		return 0, stacktrace.Propagate(ente.ErrPermissionDenied, "")
	}
	if inviterID <= 0 || inviterID == recipientID {
		return 0, stacktrace.Propagate(ente.ErrBadRequest, "invalid inviter user ID")
	}
	if len(collectionIDs) == 0 {
		return 0, stacktrace.Propagate(ente.ErrBadRequest, "collection IDs are required")
	}
	if len(collectionIDs) > ente.MaxCollectionShareBatchSize {
		return 0, stacktrace.Propagate(ente.ErrBatchSizeTooLarge, "")
	}
	seen := make(map[int64]struct{}, len(collectionIDs))
	for _, id := range collectionIDs {
		if id <= 0 {
			return 0, stacktrace.Propagate(ente.ErrBadRequest, "invalid collection ID")
		}
		if _, exists := seen[id]; exists {
			return 0, stacktrace.Propagate(ente.ErrBadRequest, "duplicate collection ID %d", id)
		}
		seen[id] = struct{}{}
	}
	return recipientID, nil
}
