package io.ente.devicemedia

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import android.provider.Settings
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap

public enum class MediaAccessLevel {
    FULL,
    PARTIAL,
    DENIED,
}

public data class MediaPermissions(
    public val images: MediaAccessLevel,
    public val videos: MediaAccessLevel,
    public val hasMediaLocation: Boolean,
    public val canManageMedia: Boolean,
) {
    public val hasAnyReadAccess: Boolean
        get() = images != MediaAccessLevel.DENIED || videos != MediaAccessLevel.DENIED

    public val hasFullReadAccess: Boolean
        get() = images == MediaAccessLevel.FULL && videos == MediaAccessLevel.FULL

    public val isPartialAccess: Boolean
        get() = images == MediaAccessLevel.PARTIAL || videos == MediaAccessLevel.PARTIAL

    public fun canRead(type: DeviceMediaType): Boolean =
        when (type) {
            DeviceMediaType.IMAGE -> images != MediaAccessLevel.DENIED
            DeviceMediaType.VIDEO -> videos != MediaAccessLevel.DENIED
        }

    public fun hasFullAccessFor(filter: MediaFilter): Boolean {
        val imagesOk = !filter.includeImages || images == MediaAccessLevel.FULL
        val videosOk = !filter.includeVideos || videos == MediaAccessLevel.FULL
        return imagesOk && videosOk
    }
}

public data class AccessStateSnapshot(
    public val permissions: MediaPermissions,
    public val visibilityRevision: Long,
)

public class MediaPermissionManager(context: Context) {
    private val appContext: Context = context.applicationContext
    private val stateLock = Any()
    private var revision: Long = 1L
    private var lastReadPair: Pair<MediaAccessLevel, MediaAccessLevel>? = null
    private var lastCanManageMedia: Boolean = false
    @Volatile private var cachedSnapshot: AccessStateSnapshot? = null
    private val listeners = ConcurrentHashMap<String, (AccessStateSnapshot) -> Unit>()

    /** Lock-free UI read that avoids checkSelfPermission and AppOps binder IPC. */
    public fun cachedState(): AccessStateSnapshot? = cachedSnapshot

    public fun currentPermissions(): MediaPermissions = currentState().permissions

    public fun currentState(): AccessStateSnapshot =
        refreshStateInternal(
            refreshManageMedia = true,
            forceAdvanceOnPartial = false,
            forceAdvance = false,
        )

    internal fun currentReadState(): AccessStateSnapshot =
        refreshStateInternal(
            refreshManageMedia = false,
            forceAdvanceOnPartial = false,
            forceAdvance = false,
        )

    public fun currentVisibilityRevision(): Long = currentReadState().visibilityRevision

    /** Advances visibilityRevision under partial access because selection can change silently. */
    public fun refreshOnForegroundResume(): AccessStateSnapshot =
        refreshStateInternal(
            refreshManageMedia = true,
            forceAdvanceOnPartial = true,
            forceAdvance = false,
        )

    public fun markVisibilityChanged(): AccessStateSnapshot =
        refreshStateInternal(
            refreshManageMedia = true,
            forceAdvanceOnPartial = false,
            forceAdvance = true,
        )

    private fun refreshStateInternal(
        refreshManageMedia: Boolean,
        forceAdvanceOnPartial: Boolean,
        forceAdvance: Boolean,
    ): AccessStateSnapshot {
        val (snapshot, shouldNotify) =
            synchronized(stateLock) {
                val perms = readLivePermissions(refreshManageMedia = refreshManageMedia)
                val readPair = perms.images to perms.videos
                val previous = lastReadPair
                lastReadPair = readPair
                val readLevelChanged = previous != null && previous != readPair
                val advance =
                    forceAdvance ||
                        readLevelChanged ||
                        (forceAdvanceOnPartial && perms.isPartialAccess)
                if (advance) {
                    revision += 1L
                }
                val next = AccessStateSnapshot(permissions = perms, visibilityRevision = revision)
                cachedSnapshot = next
                next to advance
            }
        if (shouldNotify) {
            notifyListeners(snapshot)
        }
        return snapshot
    }

    internal fun addVisibilityChangeListener(listener: (AccessStateSnapshot) -> Unit): String {
        val id = UUID.randomUUID().toString()
        listeners[id] = listener
        return id
    }

    public fun requiredReadPermissions(
        includeImages: Boolean = true,
        includeVideos: Boolean = true,
        includeMediaLocation: Boolean = false,
    ): List<String> {
        val requested = mutableListOf<String>()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            if (includeImages) requested.add(Manifest.permission.READ_MEDIA_IMAGES)
            if (includeVideos) requested.add(Manifest.permission.READ_MEDIA_VIDEO)
            if (
                Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE &&
                    (includeImages || includeVideos)
            ) {
                requested.add(Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED)
            }
        } else if (includeImages || includeVideos) {
            requested.add(Manifest.permission.READ_EXTERNAL_STORAGE)
        }
        if (includeMediaLocation) {
            requested.add(Manifest.permission.ACCESS_MEDIA_LOCATION)
        }
        return requested
    }

    public fun requiredBackupPermissions(
        includeImages: Boolean = true,
        includeVideos: Boolean = true,
        includeMediaLocation: Boolean = false,
    ): List<String> =
        requiredReadPermissions(
            includeImages = includeImages,
            includeVideos = includeVideos,
            includeMediaLocation = includeMediaLocation,
        )

    public fun mediaLocationPermission(): String = Manifest.permission.ACCESS_MEDIA_LOCATION

    public fun manageMediaSettingsIntent(): Intent? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return null
        return Intent(Settings.ACTION_REQUEST_MANAGE_MEDIA).apply {
            data = Uri.fromParts("package", appContext.packageName, null)
        }
    }

    public fun appSettingsIntent(): Intent =
        Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
            data = Uri.fromParts("package", appContext.packageName, null)
        }

    private fun readLivePermissions(refreshManageMedia: Boolean): MediaPermissions {
        val images: MediaAccessLevel
        val videos: MediaAccessLevel
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val hasFullImages = isGranted(Manifest.permission.READ_MEDIA_IMAGES)
            val hasFullVideos = isGranted(Manifest.permission.READ_MEDIA_VIDEO)
            val hasPartial =
                Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE &&
                    isGranted(Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED)
            images =
                when {
                    hasFullImages -> MediaAccessLevel.FULL
                    hasPartial -> MediaAccessLevel.PARTIAL
                    else -> MediaAccessLevel.DENIED
                }
            videos =
                when {
                    hasFullVideos -> MediaAccessLevel.FULL
                    hasPartial -> MediaAccessLevel.PARTIAL
                    else -> MediaAccessLevel.DENIED
                }
        } else {
            val hasLegacyRead = isGranted(Manifest.permission.READ_EXTERNAL_STORAGE)
            val level = if (hasLegacyRead) MediaAccessLevel.FULL else MediaAccessLevel.DENIED
            images = level
            videos = level
        }

        val hasMediaLocation = isGranted(Manifest.permission.ACCESS_MEDIA_LOCATION)
        val canManageMedia =
            if (refreshManageMedia) {
                val live =
                    Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
                        MediaStore.canManageMedia(appContext)
                lastCanManageMedia = live
                live
            } else {
                lastCanManageMedia
            }

        return MediaPermissions(
            images = images,
            videos = videos,
            hasMediaLocation = hasMediaLocation,
            canManageMedia = canManageMedia,
        )
    }

    private fun notifyListeners(snapshot: AccessStateSnapshot) {
        for (listener in listeners.values) {
            listener(snapshot)
        }
    }

    private fun isGranted(permission: String): Boolean =
        appContext.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED
}
