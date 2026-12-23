package io.ente.devicemedia

import android.content.ContentResolver
import android.content.Context
import android.database.ContentObserver
import android.net.Uri
import android.os.Handler
import android.os.HandlerThread
import android.provider.MediaStore
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.channels.BufferOverflow
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.buffer
import kotlinx.coroutines.flow.callbackFlow
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.flow.flowOn

public data class MediaChangeSignal(
    public val uris: List<Uri>,
    public val flags: Int,
    public val hintedMediaStoreIds: List<Long>,
    public val requiresVolumeRefresh: Boolean,
    public val visibilityRevision: Long,
) {
    public val isInsertHint: Boolean
        get() = (flags and ContentResolver.NOTIFY_INSERT) != 0

    public val isUpdateHint: Boolean
        get() = (flags and ContentResolver.NOTIFY_UPDATE) != 0

    public val isDeleteHint: Boolean
        get() = (flags and ContentResolver.NOTIFY_DELETE) != 0
}

public class MediaLibraryObserver(
    context: Context,
    private val permissions: MediaPermissionManager,
    private val ioDispatcher: CoroutineDispatcher = Dispatchers.IO,
) {
    private val contentResolver: ContentResolver = context.applicationContext.contentResolver

    public fun changes(): Flow<MediaChangeSignal> = flow {
        var expected = 0L
        notifications().collect { (sequence, signal) ->
            if (sequence != expected) {
                // Dropped notifications may refer to any volume.
                emit(
                    MediaChangeSignal(
                        uris = emptyList(),
                        flags = 0,
                        hintedMediaStoreIds = emptyList(),
                        requiresVolumeRefresh = true,
                        visibilityRevision = signal.visibilityRevision,
                    )
                )
            }
            expected = sequence + 1
            emit(signal)
        }
    }

    private fun notifications(): Flow<Pair<Long, MediaChangeSignal>> = callbackFlow {
        var sequence = 0L
        val thread = HandlerThread("ente-device-media-observer").apply { start() }
        val handler = Handler(thread.looper)
        val observer =
            object : ContentObserver(handler) {
                override fun onChange(
                    selfChange: Boolean,
                    uris: Collection<Uri>,
                    flags: Int,
                ) {
                    emitSignal(uris.toList(), flags)
                }

                override fun onChange(selfChange: Boolean, uri: Uri?) {
                    emitSignal(listOfNotNull(uri), 0)
                }

                private fun emitSignal(uris: List<Uri>, flags: Int) {
                    val revision =
                        permissions.cachedState()?.visibilityRevision
                            ?: permissions.currentReadState().visibilityRevision
                    val hintedIds = ArrayList<Long>(uris.size)
                    var requiresRefresh = uris.isEmpty()
                    for (uri in uris) {
                        val id = parseMediaStoreItemId(uri)
                        if (id == null) {
                            requiresRefresh = true
                        } else {
                            hintedIds.add(id)
                        }
                    }
                    trySend(
                        sequence++ to
                            MediaChangeSignal(
                                uris = uris,
                                flags = flags,
                                hintedMediaStoreIds = hintedIds,
                                requiresVolumeRefresh = requiresRefresh,
                                visibilityRevision = revision,
                            )
                    )
                }
            }

        var registered = false
        fun cleanup() {
            if (registered) {
                contentResolver.unregisterContentObserver(observer)
            }
            thread.quitSafely()
        }
        try {
            contentResolver.registerContentObserver(
                MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                true,
                observer,
            )
            registered = true
            contentResolver.registerContentObserver(
                MediaStore.Video.Media.EXTERNAL_CONTENT_URI,
                true,
                observer,
            )
        } catch (error: Throwable) {
            cleanup()
            throw when (error) {
                is CancellationException -> error
                is SecurityException -> {
                    val livePermissions = permissions.currentReadState().permissions
                    if (!livePermissions.hasAnyReadAccess) {
                        DeviceMediaException.PermissionDenied(livePermissions, error)
                    } else {
                        DeviceMediaException.OsError(
                            "MediaStore observer registration denied: ${error.message}",
                            error,
                        )
                    }
                }

                is Exception ->
                    DeviceMediaException.OsError(
                        "Failed to register MediaStore observer: ${error.message}",
                        error,
                    )

                else -> error
            }
        }

        awaitClose { cleanup() }
    }
        .flowOn(ioDispatcher)
        .buffer(capacity = 64, onBufferOverflow = BufferOverflow.DROP_OLDEST)

    private fun parseMediaStoreItemId(uri: Uri): Long? {
        val authority = uri.authority?.substringAfterLast('@') ?: return null
        if (!authority.equals(MediaStore.AUTHORITY, ignoreCase = true)) return null
        val segments = uri.pathSegments
        if (segments.size != 4) return null
        if (segments[0].isBlank()) return null
        val collection = segments[1]
        if ((collection != "images" && collection != "video") || segments[2] != "media") {
            return null
        }
        return segments[3].toLongOrNull()
    }
}
