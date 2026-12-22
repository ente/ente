package collections

import (
	"github.com/ente/museum/ente"
	"github.com/ente/museum/pkg/utils/auth"
	"github.com/ente/stacktrace"
	"github.com/gin-gonic/gin"
)

func (c *CollectionController) AcceptCollectionShares(ctx *gin.Context, req ente.AcceptCollectionSharesRequest) error {
	recipientID, err := validateShareRequestBatch(ctx, req.InviterUserID, req.CollectionIDs)
	if err != nil {
		return err
	}
	return c.CollectionRepo.RespondToCollectionShares(
		ctx.Request.Context(), recipientID, req.InviterUserID, req.CollectionIDs, true, req.AutoAcceptFuture,
	)
}

func (c *CollectionController) DeclineCollectionShares(ctx *gin.Context, req ente.DeclineCollectionSharesRequest) error {
	recipientID, err := validateShareRequestBatch(ctx, req.InviterUserID, req.CollectionIDs)
	if err != nil {
		return err
	}
	return c.CollectionRepo.RespondToCollectionShares(
		ctx.Request.Context(), recipientID, req.InviterUserID, req.CollectionIDs, false, false,
	)
}

func validateShareRequestBatch(ctx *gin.Context, inviterUserID int64, collectionIDs []int64) (int64, error) {
	recipientUserID := auth.GetUserID(ctx.Request.Header)
	app, ok := auth.GetAuthenticatedApp(ctx)
	if !ok || recipientUserID <= 0 {
		return 0, stacktrace.Propagate(ente.ErrAuthenticationRequired, "")
	}
	if app != ente.Photos {
		return 0, stacktrace.Propagate(ente.ErrPermissionDenied, "")
	}
	if inviterUserID <= 0 || inviterUserID == recipientUserID {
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
	return recipientUserID, nil
}
