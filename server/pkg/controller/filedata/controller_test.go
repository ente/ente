package filedata

import (
	"net/http"
	"net/http/httptest"
	"strconv"
	"testing"

	"github.com/ente/museum/ente"
	fileData "github.com/ente/museum/ente/filedata"
	"github.com/ente/museum/internal/testutil"
	"github.com/ente/museum/pkg/controller/access"
	"github.com/ente/museum/pkg/repo"
	fileDataRepo "github.com/ente/museum/pkg/repo/filedata"
	"github.com/gin-gonic/gin"
	"github.com/stretchr/testify/require"
)

func TestPartialMLFetchOnlyQueuesAccessibleFilesForIndexing(t *testing.T) {
	testutil.WithServerRoot(t)
	db := testutil.RequireTestDB(t)
	testutil.ResetTables(t, db)
	t.Cleanup(func() { testutil.ResetTables(t, db) })
	owner := testutil.InsertUser(t, db, testutil.UserFixture{Email: "ml@example.com", CreationTime: 1})
	var fileID int64
	require.NoError(t, db.QueryRow(`INSERT INTO files(owner_id, file_decryption_header, thumbnail_decryption_header,
        metadata_decryption_header, encrypted_metadata, updation_time, info)
        VALUES($1, 'header', 'header', 'header', 'metadata', 1, '{}') RETURNING file_id`, owner).Scan(&fileID))
	ctx, _ := gin.CreateTestContext(httptest.NewRecorder())
	ctx.Request = httptest.NewRequest(http.MethodPost, "/files/data/fetch", nil)
	ctx.Request.Header.Set("X-Auth-User-ID", strconv.FormatInt(owner, 10))
	c := Controller{
		Repo:       &fileDataRepo.Repository{DB: db},
		AccessCtrl: access.NewAccessController(&repo.CollectionRepository{DB: db}, &repo.FileRepository{DB: db}),
	}
	req := fileData.GetFilesData{Type: ente.MlData, FileIDs: []int64{fileID, -1}}
	_, err := c.GetFilesData(ctx, req)
	require.ErrorIs(t, err, ente.ErrPermissionDenied)

	req.AllowPartial = true
	result, err := c.GetFilesData(ctx, req)
	require.NoError(t, err)
	require.Empty(t, result.Data)
	require.Equal(t, []int64{fileID}, result.PendingIndexFileIDs)
	require.Equal(t, []int64{-1}, result.ErrFileIDs)

	req.FileIDs = []int64{fileID, fileID}
	_, err = c.GetFilesData(ctx, req)
	require.ErrorIs(t, err, ente.ErrBadRequest)
}
