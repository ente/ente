package api

import (
	"net/http"

	"github.com/ente/museum/ente"
	model "github.com/ente/museum/ente/userentity"
	userentity "github.com/ente/museum/pkg/controller/userentity"
	"github.com/ente/museum/pkg/utils/auth"
	"github.com/ente/museum/pkg/utils/handler"
	"github.com/ente/stacktrace"
	"github.com/gin-gonic/gin"
)

type UserEntityHandler struct {
	Controller *userentity.Controller
}

func (h *UserEntityHandler) CreateKey(c *gin.Context) {
	var request model.EntityKeyRequest
	if err := handler.BindJSON(c, &request); err != nil {
		handler.Error(c, stacktrace.Propagate(err, "Request binding failed"))
		return
	}
	if err := request.Type.IsValid(); err != nil {
		handler.Error(c, stacktrace.Propagate(err, "Invalid EntityType"))
		return
	}
	err := h.Controller.CreateKey(c, request)
	if err != nil {
		handler.Error(c, stacktrace.Propagate(err, "Failed to create CreateKey"))
		return
	}
	c.Status(http.StatusOK)
}

func (h *UserEntityHandler) EnsureKey(c *gin.Context) {
	c.Header("Cache-Control", "no-store")
	app, ok := auth.GetAuthenticatedApp(c)
	if !ok {
		c.AbortWithStatusJSON(http.StatusUnauthorized, gin.H{"error": "missing authenticated app"})
		return
	}
	if app != ente.Space && !app.IsValidForCollection() {
		c.AbortWithStatusJSON(http.StatusForbidden, gin.H{"error": "invalid app for endpoint"})
		return
	}
	var request model.EntityKeyRequest
	if err := c.ShouldBindJSON(&request); err != nil {
		handler.Error(c,
			stacktrace.Propagate(ente.ErrBadRequest, "Request binding failed %s", err))
		return
	}
	if err := request.Type.IsValid(); err != nil {
		handler.Error(c, stacktrace.Propagate(err, "Invalid EntityType"))
		return
	}
	if app == ente.Space && request.Type != model.Space {
		c.AbortWithStatusJSON(http.StatusForbidden, gin.H{"error": "invalid app for endpoint"})
		return
	}
	resp, err := h.Controller.EnsureKey(c, request)
	if err != nil {
		handler.Error(c, stacktrace.Propagate(err, "Failed to ensure EntityKey"))
		return
	}
	c.JSON(http.StatusOK, resp)
}

func (h *UserEntityHandler) GetKey(c *gin.Context) {
	var request model.GetEntityKeyRequest
	if err := c.ShouldBindQuery(&request); err != nil {
		handler.Error(c,
			stacktrace.Propagate(ente.ErrBadRequest, "Request binding failed %s", err))
		return
	}
	resp, err := h.Controller.GetKey(c, request)
	if err != nil {
		handler.Error(c, stacktrace.Propagate(err, "Failed to Get EntityKey"))
		return
	}
	c.JSON(http.StatusOK, resp)
}

func (h *UserEntityHandler) CreateEntity(c *gin.Context) {
	var request model.EntityDataRequest
	if err := handler.BindJSON(c, &request); err != nil {
		handler.Error(c, stacktrace.Propagate(err, "Request binding failed"))
		return
	}
	resp, err := h.Controller.CreateEntity(c, request)
	if err != nil {
		handler.Error(c, stacktrace.Propagate(err, "Failed to create CreateEntityKey"))
		return
	}
	c.JSON(http.StatusOK, resp)
}

func (h *UserEntityHandler) UpdateEntity(c *gin.Context) {
	var request model.UpdateEntityDataRequest
	if err := handler.BindJSON(c, &request); err != nil {
		handler.Error(c, stacktrace.Propagate(err, "Request binding failed"))
		return
	}
	resp, err := h.Controller.UpdateEntity(c, request)
	if err != nil {
		handler.Error(c, stacktrace.Propagate(err, "Failed to update EntityKey"))
		return
	}
	c.JSON(http.StatusOK, resp)
}

func (h *UserEntityHandler) DeleteEntity(c *gin.Context) {
	id := c.Query("id")
	_, err := h.Controller.Delete(c, id)
	if err != nil {
		handler.Error(c, stacktrace.Propagate(err, "Failed to delete EntityKey"))
		return
	}
	c.Status(http.StatusOK)
}

func (h *UserEntityHandler) GetDiff(c *gin.Context) {
	var request model.GetEntityDiffRequest
	if err := c.ShouldBindQuery(&request); err != nil {
		handler.Error(c,
			stacktrace.Propagate(ente.ErrBadRequest, "Request binding failed %s", err))
		return
	}

	entities, err := h.Controller.GetDiff(c, request)
	if err != nil {
		handler.Error(c, stacktrace.Propagate(err, "Failed to fetch  entityData diff"))
		return
	}
	c.JSON(http.StatusOK, gin.H{
		"diff": entities,
	})
}
