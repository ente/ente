package io.ente.devicemedia

import android.net.Uri
import android.os.CancellationSignal
import android.provider.MediaStore
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch

public enum class DeviceMediaType {
    IMAGE,
    VIDEO,
}

public enum class DeviceAssetStatus {
    AVAILABLE,
    TRASHED,
    PENDING,
    /** IS_PENDING or IS_TRASHED is missing. Defer uploads and deletes. */
    UNKNOWN,
}

public enum class MediaWorkload {
    INTERACTIVE,
    BACKGROUND_UPLOAD,
    ON_DEVICE_AI,
}

public data class AccessScopeId(public val rawValue: String) {
    public companion object {
        public val LOGGED_OUT: AccessScopeId = AccessScopeId("logged-out")
    }
}

public enum class OriginalFormatState {
    REQUESTED_ORIGINAL_FORMAT,
    NOT_REQUESTED,
    PROVIDER_DIRECT_PRE_API_31,
}

public enum class LocationAccessState {
    REQUIRED_ORIGINAL,
    PERMISSION_GRANTED_DEFAULT,
    PERMISSION_NOT_GRANTED,
}

public data class DeviceAssetIdentity(
    public val volumeName: String,
    public val mediaStoreId: Long,
    public val generationAdded: Long,
    public val mediaStoreVersion: String? = null,
) {
    public val stableKey: String
        get() = "$volumeName:${mediaStoreVersion.orEmpty()}:$mediaStoreId:$generationAdded"
}

public data class DeviceAsset(
    public val identity: DeviceAssetIdentity,
    public val generationModified: Long,
    public val contentUri: Uri,
    public val mediaType: DeviceMediaType,
    public val status: DeviceAssetStatus,
    public val displayName: String?,
    public val mimeType: String?,
    public val relativePath: String?,
    public val bucketId: String?,
    public val bucketDisplayName: String?,
    public val documentId: String?,
    public val originalDocumentId: String?,
    public val dateTakenMillis: Long?,
    public val dateAddedSeconds: Long?,
    public val dateModifiedSeconds: Long?,
    public val dateExpiresSeconds: Long?,
    public val width: Int?,
    public val height: Int?,
    public val orientationDegrees: Int?,
    public val durationMillis: Long?,
    public val sizeBytes: Long?,
    public val isFavorite: Boolean,
    public val isDrm: Boolean,
    public val captureFrameRate: Float?,
    public val instanceId: String? = null,
)

public data class DeviceAlbum(
    public val volumeName: String,
    public val relativePath: String,
    public val bucketId: String?,
    public val displayName: String,
    public val assetCount: Int,
    public val coverAssetIdentity: DeviceAssetIdentity?,
    public val latestDateAddedSeconds: Long?,
) {
    public val stableKey: String
        get() = "$volumeName:$relativePath"
}

public data class MediaFilter(
    public val includeImages: Boolean = true,
    public val includeVideos: Boolean = true,
) {
    public val isEmpty: Boolean
        get() = !includeImages && !includeVideos
}

public sealed class DeviceMediaException(message: String, cause: Throwable? = null) :
    Exception(message, cause) {
    public class PermissionDenied(
        public val permissions: MediaPermissions,
        cause: Throwable? = null,
    ) : DeviceMediaException("Media read permission denied: $permissions", cause)

    public class ExternalUriAccessDenied(public val uri: Uri, cause: Throwable? = null) :
        DeviceMediaException("Access denied for external URI: $uri", cause)

    public class WaitingMediaLocationPermission(cause: Throwable? = null) :
        DeviceMediaException(
            "ACCESS_MEDIA_LOCATION is required for unredacted original media",
            cause,
        )

    public class NotVisible(public val identity: DeviceAssetIdentity) :
        DeviceMediaException("MediaStore asset not visible: ${identity.stableKey}")

    public class AssetModifiedDuringRead(public val identity: DeviceAssetIdentity) :
        DeviceMediaException("MediaStore asset changed while being read: ${identity.stableKey}")

    public class WrongIncarnation(
        public val expected: DeviceAssetIdentity,
        public val actualGenerationAdded: Long,
    ) :
        DeviceMediaException(
            "MediaStore _ID ${expected.mediaStoreId} on ${expected.volumeName} changed " +
                "generation_added from ${expected.generationAdded} to $actualGenerationAdded"
        )

    public class TrashedOnDevice(public val identity: DeviceAssetIdentity) :
        DeviceMediaException("Asset is in device trash: ${identity.stableKey}")

    public class MediaPending(public val identity: DeviceAssetIdentity) :
        DeviceMediaException("Asset is still pending write by owner: ${identity.stableKey}")

    public class UnknownAssetStatus(public val identity: DeviceAssetIdentity) :
        DeviceMediaException(
            "MediaStore pending/trash status is unknown; deferring operation for ${identity.stableKey}"
        )

    public class OriginalFormatUnavailable(
        public val identity: DeviceAssetIdentity,
        cause: Throwable? = null,
    ) :
        DeviceMediaException(
            "Original unmodified format could not be verified for ${identity.stableKey}",
            cause,
        )

    public class EmptyMedia(detail: String) : DeviceMediaException("Media source is empty: $detail")

    public class LengthMismatch(public val expectedBytes: Long, public val actualBytes: Long) :
        DeviceMediaException(
            "Media byte length mismatch: expected $expectedBytes, got $actualBytes"
        )

    public class VolumeOffline(public val volumeName: String) :
        DeviceMediaException("Storage volume is offline: $volumeName")

    public class StorageFull(cause: Throwable? = null) :
        DeviceMediaException("Insufficient device storage", cause)

    public class ScopeRetired :
        DeviceMediaException("Access scope was retired before media operation completed")

    public class BackgroundExpired :
        DeviceMediaException("Background media operation was cancelled for expiry")

    public class FreeUpSpaceNotEnabled :
        DeviceMediaException("Free Up Space deletion is explicitly disabled")

    public class InvalidCheckpoint(detail: String, cause: Throwable? = null) :
        DeviceMediaException("Invalid MediaStore checkpoint: $detail", cause)

    public class InvalidInput(detail: String, cause: Throwable? = null) :
        DeviceMediaException("Invalid media input: $detail", cause)

    public class OsError(message: String, cause: Throwable? = null) :
        DeviceMediaException(message, cause)
}

internal fun isMediaStorePendingError(error: Throwable): Boolean {
    val msg = error.message ?: return false
    return msg.contains("Only owner is able to interact with pending", ignoreCase = true)
}

internal fun isStorageFullError(error: Throwable): Boolean {
    var current: Throwable? = error
    while (current != null) {
        val msg = current.message.orEmpty()
        if (
            msg.contains("ENOSPC", ignoreCase = true) ||
                msg.contains("No space left on device", ignoreCase = true)
        ) {
            return true
        }
        current = current.cause
    }
    return false
}

internal fun contentUriFor(
    volumeName: String,
    mediaStoreId: Long,
    mediaType: DeviceMediaType,
): Uri {
    val baseUri =
        when (mediaType) {
            DeviceMediaType.IMAGE -> MediaStore.Images.Media.getContentUri(volumeName)
            DeviceMediaType.VIDEO -> MediaStore.Video.Media.getContentUri(volumeName)
        }
    return Uri.withAppendedPath(baseUri, mediaStoreId.toString())
}

internal const val MAX_CONSECUTIVE_ZERO_READS: Int = 8

/** Job.invokeOnCompletion alone does not fire until blocking provider IPC returns. */
internal suspend fun <T> withCancellationWatcher(
    signal: CancellationSignal = CancellationSignal(),
    block: suspend (signal: CancellationSignal, finishWatching: () -> Unit) -> T,
): T = coroutineScope {
    currentCoroutineContext().ensureActive()
    val finished = AtomicBoolean(false)
    val watcher =
        launch(Dispatchers.Unconfined, start = CoroutineStart.UNDISPATCHED) {
            try {
                awaitCancellation()
            } finally {
                if (!finished.get()) {
                    signal.cancel()
                }
            }
        }
    try {
        block(signal) {
            finished.set(true)
            watcher.cancel()
        }
    } finally {
        finished.set(true)
        watcher.cancel()
    }
}
