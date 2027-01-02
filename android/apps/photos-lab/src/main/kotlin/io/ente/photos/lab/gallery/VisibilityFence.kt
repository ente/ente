package io.ente.photos.lab.gallery

import io.ente.devicemedia.AccessStateSnapshot

internal data class ClearToken(val clearGeneration: Long)

internal data class LoadToken(val clearGeneration: Long, val loadGeneration: Long)

internal class VisibilityFence {
    private val lock = Any()
    private var clearGeneration = 0L
    private var timelineLoadGeneration = 0L
    private var albumLoadGeneration = 0L

    fun captureClear(): ClearToken = synchronized(lock) { ClearToken(clearGeneration) }

    fun isCurrent(token: ClearToken): Boolean =
        synchronized(lock) { token.clearGeneration == clearGeneration }

    fun clear() {
        synchronized(lock) {
            clearGeneration += 1L
            timelineLoadGeneration += 1L
            albumLoadGeneration += 1L
        }
    }

    fun beginTimelineLoad(): LoadToken =
        synchronized(lock) {
            timelineLoadGeneration += 1L
            LoadToken(clearGeneration, timelineLoadGeneration)
        }

    fun canPublishTimeline(token: LoadToken): Boolean =
        synchronized(lock) {
            token.clearGeneration == clearGeneration &&
                token.loadGeneration == timelineLoadGeneration
        }

    fun beginAlbumLoad(): LoadToken =
        synchronized(lock) {
            albumLoadGeneration += 1L
            LoadToken(clearGeneration, albumLoadGeneration)
        }

    fun cancelAlbumLoad() {
        synchronized(lock) { albumLoadGeneration += 1L }
    }

    fun canPublishAlbum(token: LoadToken): Boolean =
        synchronized(lock) {
            token.clearGeneration == clearGeneration && token.loadGeneration == albumLoadGeneration
        }
}

internal fun isAccessNarrowed(
    previous: AccessStateSnapshot?,
    next: AccessStateSnapshot,
): Boolean =
    when {
        next.permissions.hasFullReadAccess -> false
        previous == null -> true
        else ->
            next.permissions.images > previous.permissions.images ||
                next.permissions.videos > previous.permissions.videos ||
                (next.permissions.isPartialAccess &&
                    next.visibilityRevision != previous.visibilityRevision)
    }
