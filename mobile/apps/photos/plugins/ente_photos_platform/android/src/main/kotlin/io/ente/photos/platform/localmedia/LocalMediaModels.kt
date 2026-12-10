package io.ente.photos.platform.localmedia

import android.app.PendingIntent
import android.net.Uri

internal enum class LocalMediaMutationAction {
    DELETE,
    MOVE_TO_TRASH,
    RESTORE_FROM_TRASH,
}

internal enum class LocalMediaMutationStatus {
    COMPLETED,
    CANCELLED,
}

internal data class ResolvedMediaAsset(
    val id: String,
    val uri: Uri,
)

internal data class ResolvedMediaBatch(
    val existing: List<ResolvedMediaAsset>,
    val missingIds: List<String>,
)

internal data class LocalMediaMutationResult(
    val status: LocalMediaMutationStatus,
    val affectedIds: List<String>,
    val missingIds: List<String>,
)

internal sealed interface PreparedMediaMutation {
    data class NoOp(
        val result: LocalMediaMutationResult,
    ) : PreparedMediaMutation

    data class RequiresConfirmation(
        val pendingIntent: PendingIntent,
        val affectedIds: List<String>,
        val missingIds: List<String>,
    ) : PreparedMediaMutation
}
