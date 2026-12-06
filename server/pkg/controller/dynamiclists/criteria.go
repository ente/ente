package dynamiclists

import (
	"context"
	"database/sql"
)

type CriteriaFunc func(ctx context.Context, db *sql.DB) ([]string, error)

func criteriaRegistry() map[string]CriteriaFunc {
	return map[string]CriteriaFunc{}
}
