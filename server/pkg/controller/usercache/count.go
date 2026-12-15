package usercache

import (
	"context"
	"errors"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/pkg/repo"
	"github.com/ente/stacktrace"
	"github.com/sirupsen/logrus"
)

func (c *Controller) GetUsageAndFileCount(ctx context.Context, userID int64, app ente.App) (int64, int64, error) {
	if app != ente.Photos && app != ente.Locker {
		return 0, 0, ente.ErrInvalidApp
	}
	usage, count, ok, err := c.getStoredUsageAndFileCount(ctx, userID, app)
	if err != nil {
		return 0, 0, stacktrace.Propagate(err, "")
	}
	if ok {
		return usage, count, nil
	}

	initialized, initErr := c.UsageRepo.InitializeFileCountsWithCleanup(ctx, userID)
	if errors.Is(initErr, repo.ErrFileCountIneligible) {
		logrus.WithError(initErr).WithField("user_id", userID).Warn("File count initialization ineligible")
	} else if initErr != nil {
		logrus.WithError(initErr).WithField("user_id", userID).Error("Failed to initialize file counts")
	} else if initialized {
		logrus.WithField("user_id", userID).Info("Initialized file counts")
	}

	usage, count, ok, err = c.getStoredUsageAndFileCount(ctx, userID, app)
	if err != nil {
		return 0, 0, stacktrace.Propagate(err, "")
	}
	if ok {
		return usage, count, nil
	}

	count, err = c.FileRepo.GetFileCountForUser(userID, app)
	if err != nil {
		return 0, 0, stacktrace.Propagate(err, "")
	}
	return usage, count, nil
}

func (c *Controller) getStoredUsageAndFileCount(ctx context.Context, userID int64, app ente.App) (int64, int64, bool, error) {
	usage, photos, locker, err := c.UsageRepo.GetStoredFileCounts(ctx, userID)
	if err != nil {
		return 0, 0, false, err
	}
	switch app {
	case ente.Photos:
		return usage, photos, photos >= 0, nil
	case ente.Locker:
		return usage, locker, locker >= 0, nil
	default:
		return 0, 0, false, nil
	}
}
