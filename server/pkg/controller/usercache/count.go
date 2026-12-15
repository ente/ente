package usercache

import (
	"context"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/ente/cache"
	"github.com/ente/stacktrace"
	"github.com/sirupsen/logrus"
)

func (c *Controller) GetUsageAndFileCount(ctx context.Context, userID int64, app ente.App) (int64, int64, error) {
	if app != ente.Photos && app != ente.Locker {
		return 0, 0, ente.ErrInvalidApp
	}
	usage, photos, locker, err := c.UsageRepo.GetStoredFileCounts(ctx, userID)
	if err != nil {
		return 0, 0, stacktrace.Propagate(err, "")
	}
	count := photos
	if app == ente.Locker {
		count = locker
	}
	if count >= 0 {
		return usage, count, nil
	}
	if c.UsageRepo.QueueFileCountInitialization != nil {
		c.UsageRepo.QueueFileCountInitialization(userID)
	}
	if cached, ok := c.UserCache.GetFileCount(userID, app); ok {
		// Cache hit, update the cache asynchronously
		go func() {
			_, _ = c.getUserCountAndUpdateCache(userID, app, usage, cached)
		}()
		return usage, cached.Count, nil
	}
	count, err = c.getUserCountAndUpdateCache(userID, app, usage, nil)
	return usage, count, err
}

func (c *Controller) getUserCountAndUpdateCache(userID int64, app ente.App, usage int64, oldCache *cache.FileCountCache) (int64, error) {
	trashUpdatedAt, err := c.TrashRepo.GetTrashUpdatedAt(userID)
	if err != nil {
		return 0, stacktrace.Propagate(err, "")
	}
	if oldCache != nil && oldCache.Usage == usage && oldCache.TrashUpdatedAt == trashUpdatedAt && app != ente.Locker {
		logrus.Debugf("Cache hit for user %d", userID)
		return oldCache.Count, nil
	}
	count, err := c.FileRepo.GetFileCountForUser(userID, app)
	if err != nil {
		return 0, stacktrace.Propagate(err, "")
	}
	cntCache := &cache.FileCountCache{
		Count:          count,
		Usage:          usage,
		TrashUpdatedAt: trashUpdatedAt,
	}
	c.UserCache.SetFileCount(userID, cntCache, app)
	return count, nil
}
