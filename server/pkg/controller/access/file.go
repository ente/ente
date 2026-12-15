package access

import (
	"github.com/ente/museum/ente"
	enteArray "github.com/ente/museum/pkg/utils/array"
	"github.com/ente/stacktrace"
	"github.com/gin-contrib/requestid"
	"github.com/gin-gonic/gin"
	log "github.com/sirupsen/logrus"
)

type VerifyFileOwnershipParams struct {
	ActorUserId int64
	FileIDs     []int64
}

type CanAccessFileParams struct {
	ActorUserID int64
	FileIDs     []int64
}

func (c controllerImpl) VerifyFileOwnership(ctx *gin.Context, req *VerifyFileOwnershipParams) error {
	if enteArray.ContainsDuplicateInInt64Array(req.FileIDs) {
		return stacktrace.Propagate(ente.ErrBadRequest, "duplicate fileIDs")
	}
	ownerID := req.ActorUserId
	logger := log.WithFields(log.Fields{
		"req_id": requestid.Get(ctx),
	})
	return c.FileRepo.VerifyFileOwner(ctx, req.FileIDs, ownerID, logger)
}

func (c controllerImpl) GetAccessibleFileIDs(ctx *gin.Context, req *CanAccessFileParams) ([]int64, error) {
	if enteArray.ContainsDuplicateInInt64Array(req.FileIDs) {
		return nil, stacktrace.Propagate(ente.ErrBadRequest, "duplicate fileIDs")
	}
	return c.FileRepo.GetAccessibleFileIDs(ctx, req.ActorUserID, req.FileIDs)
}

func (c controllerImpl) CanAccessFile(ctx *gin.Context, req *CanAccessFileParams) error {
	accessible, err := c.GetAccessibleFileIDs(ctx, req)
	if err != nil {
		return stacktrace.Propagate(err, "failed to verify file access")
	}
	if len(accessible) != len(req.FileIDs) {
		return stacktrace.Propagate(ente.ErrPermissionDenied, "could not verify access to all files")
	}
	return nil
}
