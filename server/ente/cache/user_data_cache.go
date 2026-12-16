package cache

import (
	"github.com/ente/museum/ente/storagebonus"
	"sync"
)

type UserCache struct {
	mu         sync.Mutex
	bonusCache map[int64]*storagebonus.ActiveStorageBonus
}

func NewUserCache() *UserCache {
	return &UserCache{
		bonusCache: make(map[int64]*storagebonus.ActiveStorageBonus),
	}
}

func (c *UserCache) SetBonus(userID int64, bonus *storagebonus.ActiveStorageBonus) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.bonusCache[userID] = bonus
}

func (c *UserCache) GetBonus(userID int64) (*storagebonus.ActiveStorageBonus, bool) {
	c.mu.Lock()
	defer c.mu.Unlock()
	bonus, ok := c.bonusCache[userID]
	return bonus, ok
}
