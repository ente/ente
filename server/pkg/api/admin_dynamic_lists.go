package api

import (
	"errors"
	"net/http"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/pkg/controller/dynamiclists"
	"github.com/ente/museum/pkg/utils/auth"
	"github.com/ente/museum/pkg/utils/handler"
	"github.com/ente/museum/pkg/utils/time"
	"github.com/ente/stacktrace"
	"github.com/gin-contrib/requestid"
	"github.com/gin-gonic/gin"
	"github.com/sirupsen/logrus"
)

type DynamicListSyncer interface {
	StartAsyncSync(listID int, logger *logrus.Entry) error
}

func (h *AdminHandler) SyncDynamicList(c *gin.Context) {
	var req struct {
		ListID int `json:"listID" binding:"required,gt=0"`
	}
	if err := handler.BindJSON(c, &req); err != nil {
		handler.Error(c, err)
		return
	}

	reqID := requestid.Get(c)
	logger := logrus.WithFields(logrus.Fields{
		"admin_id": auth.GetUserID(c.Request.Header),
		"req_id":   reqID,
		"req_ctx":  "listmonk_dynamic_list_sync",
		"list_id":  req.ListID,
	})

	var err error
	if h.DynamicListsController == nil {
		err = dynamiclists.ErrNotConfigured
	} else {
		err = h.DynamicListsController.StartAsyncSync(req.ListID, logger)
	}
	if err != nil {
		switch {
		case errors.Is(err, dynamiclists.ErrSyncDisabled):
			c.JSON(http.StatusForbidden, gin.H{"error": dynamiclists.ErrSyncDisabled.Error()})
		case errors.Is(err, dynamiclists.ErrNotConfigured):
			handler.Error(c, stacktrace.Propagate(
				ente.NewBadRequestWithMessage("listmonk dynamic lists is not configured"),
				"",
			))
		case errors.Is(err, dynamiclists.ErrUnknownList):
			handler.Error(c, stacktrace.Propagate(
				ente.ErrNotFoundError.NewErr("unknown dynamic list"),
				"",
			))
		case errors.Is(err, dynamiclists.ErrSyncInProgress):
			c.JSON(http.StatusConflict, gin.H{
				"error": "dynamic list sync is already in progress",
			})
		default:
			handler.Error(c, stacktrace.Propagate(err, ""))
		}
		return
	}

	responsePayload := gin.H{
		"status":     "started",
		"requestID":  reqID,
		"listID":     req.ListID,
		"acceptedAt": time.Microseconds(),
	}
	logger.Info("Accepted dynamic list sync async job")
	c.JSON(http.StatusAccepted, responsePayload)
}
