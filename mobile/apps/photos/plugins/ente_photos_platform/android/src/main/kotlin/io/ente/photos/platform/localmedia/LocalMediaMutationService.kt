package io.ente.photos.platform.localmedia

import android.content.ContentResolver
import android.os.Build
import android.provider.MediaStore
import androidx.annotation.RequiresApi

internal class LocalMediaMutationService(
    private val contentResolver: ContentResolver,
    private val uriResolver: MediaStoreUriResolver = MediaStoreUriResolver(contentResolver),
) {
    @RequiresApi(Build.VERSION_CODES.R)
    fun prepareMutation(
        action: LocalMediaMutationAction,
        localIds: List<String>,
    ): PreparedMediaMutation {
        if (localIds.isEmpty()) {
            return PreparedMediaMutation.NoOp(
                LocalMediaMutationResult(
                    status = LocalMediaMutationStatus.COMPLETED,
                    affectedIds = emptyList(),
                    missingIds = emptyList(),
                ),
            )
        }

        val resolved = uriResolver.resolve(localIds, includeTrashed = true)
        if (resolved.existing.isEmpty()) {
            return PreparedMediaMutation.NoOp(
                LocalMediaMutationResult(
                    status = LocalMediaMutationStatus.COMPLETED,
                    affectedIds = emptyList(),
                    missingIds = resolved.missingIds,
                ),
            )
        }

        val uris = resolved.existing.map { it.uri }
        val pendingIntent = when (action) {
            LocalMediaMutationAction.DELETE ->
                MediaStore.createDeleteRequest(contentResolver, uris)

            LocalMediaMutationAction.MOVE_TO_TRASH ->
                MediaStore.createTrashRequest(contentResolver, uris, true)

            LocalMediaMutationAction.RESTORE_FROM_TRASH ->
                MediaStore.createTrashRequest(contentResolver, uris, false)
        }

        return PreparedMediaMutation.RequiresConfirmation(
            pendingIntent = pendingIntent,
            affectedIds = resolved.existing.map { it.id },
            missingIds = resolved.missingIds,
        )
    }
}
