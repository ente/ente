package collections

import (
	"testing"

	"github.com/ente/museum/ente"
	"github.com/ente/museum/pkg/utils/auth"
	"github.com/stretchr/testify/require"
)

func TestValidateShareRequestBatch(t *testing.T) {
	ctx := newBatchShareTestContext(2)
	ctx.Set(auth.AppContextKey, ente.Photos)
	ids := make([]int64, ente.MaxCollectionShareBatchSize+1)
	for i := range ids {
		ids[i] = int64(i + 1)
	}
	for _, size := range []int{1, ente.MaxCollectionShareBatchSize} {
		recipient, err := validateShareRequestBatch(ctx, 1, ids[:size])
		require.NoError(t, err)
		require.Equal(t, int64(2), recipient)
	}

	for _, test := range []struct {
		name    string
		inviter int64
		ids     []int64
		want    error
	}{
		{"missing inviter", 0, ids[:1], ente.ErrBadRequest},
		{"negative inviter", -1, ids[:1], ente.ErrBadRequest},
		{"self invitation", 2, ids[:1], ente.ErrBadRequest},
		{"empty batch", 1, nil, ente.ErrBadRequest},
		{"oversized batch", 1, ids, ente.ErrBatchSizeTooLarge},
		{"invalid ID", 1, []int64{1, 0}, ente.ErrBadRequest},
		{"duplicate ID", 1, []int64{1, 2, 1}, ente.ErrBadRequest},
	} {
		t.Run(test.name, func(t *testing.T) {
			_, err := validateShareRequestBatch(ctx, test.inviter, test.ids)
			require.ErrorIs(t, err, test.want)
		})
	}
}

func TestShareRequestsRequirePhotosSession(t *testing.T) {
	ctx := newBatchShareTestContext(2)
	_, err := validateShareRequestBatch(ctx, 1, []int64{3})
	require.ErrorIs(t, err, ente.ErrAuthenticationRequired)

	ctx.Set(auth.AppContextKey, ente.Locker)
	_, err = validateShareRequestBatch(ctx, 1, []int64{3})
	require.ErrorIs(t, err, ente.ErrPermissionDenied)

	ctx.Set(auth.AppContextKey, ente.Photos)
	ctx.Request.Header.Del("X-Auth-User-ID")
	_, err = validateShareRequestBatch(ctx, 1, []int64{3})
	require.ErrorIs(t, err, ente.ErrAuthenticationRequired)
}
