package io.ente.devicemedia

import android.content.ContentResolver
import android.content.Context
import android.database.Cursor
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.CancellationSignal
import android.os.OperationCanceledException
import android.provider.MediaStore
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext

public class MediaLibraryReader(
    context: Context,
    private val permissions: MediaPermissionManager,
    private val ioDispatcher: CoroutineDispatcher = Dispatchers.IO,
) {
    private val appContext: Context = context.applicationContext
    private val contentResolver: ContentResolver = appContext.contentResolver

    public fun mountedVolumes(): Set<String> =
        try {
            MediaStore.getExternalVolumeNames(appContext)
        } catch (error: CancellationException) {
            throw error
        } catch (error: Exception) {
            throw DeviceMediaException.OsError(
                "Failed to query mounted MediaStore volumes: ${error.message}",
                error,
            )
        }

    internal fun tryMountedVolumes(): Set<String>? =
        try {
            MediaStore.getExternalVolumeNames(appContext)
        } catch (error: CancellationException) {
            throw error
        } catch (_: Exception) {
            null
        }

    public fun mediaStoreVersion(volumeName: String): String? =
        try {
            MediaStore.getVersion(appContext, volumeName)
        } catch (error: CancellationException) {
            throw error
        } catch (_: Exception) {
            null
        }

    public fun mediaStoreGeneration(volumeName: String): Long? =
        try {
            MediaStore.getGeneration(appContext, volumeName)
        } catch (error: CancellationException) {
            throw error
        } catch (_: Exception) {
            null
        }

    public suspend fun queryAssets(
        volumeName: String = MediaStore.VOLUME_EXTERNAL_PRIMARY,
        relativePath: String? = null,
        filter: MediaFilter = MediaFilter(),
        includeTrashed: Boolean = false,
        includePending: Boolean = false,
        afterMediaStoreId: Long = 0L,
        limit: Int = DEFAULT_PAGE_SIZE,
    ): List<DeviceAsset> =
        withContext(ioDispatcher) {
            val currentPermissions = permissions.currentReadState().permissions
            val effectiveFilter = intersectFilterWithPermissions(filter, currentPermissions)
            if (effectiveFilter.isEmpty) {
                throw DeviceMediaException.PermissionDenied(currentPermissions)
            }
            val effectiveLimit = limit.coerceAtLeast(1)
            val mediaTypes = mediaTypeSqlValues(effectiveFilter)
            val selectionParts = mutableListOf<String>()
            val selectionArgs = mutableListOf<String>()

            selectionParts.add("${MediaStore.Files.FileColumns.MEDIA_TYPE} IN ($mediaTypes)")
            if (afterMediaStoreId > 0L) {
                selectionParts.add("${MediaStore.Files.FileColumns._ID} > ?")
                selectionArgs.add(afterMediaStoreId.toString())
            }
            if (relativePath != null) {
                selectionParts.add("${MediaStore.MediaColumns.RELATIVE_PATH} = ?")
                selectionArgs.add(relativePath)
            }

            val queryArgs =
                Bundle().apply {
                    putString(
                        ContentResolver.QUERY_ARG_SQL_SELECTION,
                        selectionParts.joinToString(" AND "),
                    )
                    if (selectionArgs.isNotEmpty()) {
                        putStringArray(
                            ContentResolver.QUERY_ARG_SQL_SELECTION_ARGS,
                            selectionArgs.toTypedArray(),
                        )
                    }
                    putString(
                        ContentResolver.QUERY_ARG_SQL_SORT_ORDER,
                        "${MediaStore.Files.FileColumns._ID} ASC",
                    )
                    putInt(ContentResolver.QUERY_ARG_LIMIT, effectiveLimit)
                    putInt(
                        MediaStore.QUERY_ARG_MATCH_TRASHED,
                        if (includeTrashed) MediaStore.MATCH_INCLUDE else MediaStore.MATCH_EXCLUDE,
                    )
                    putInt(
                        MediaStore.QUERY_ARG_MATCH_PENDING,
                        if (includePending) MediaStore.MATCH_INCLUDE else MediaStore.MATCH_EXCLUDE,
                    )
                }

            val volumeVersion =
                if (volumeName == MediaStore.VOLUME_EXTERNAL) null
                else mediaStoreVersion(volumeName)
            queryAssetsWithBundle(
                volumeName = volumeName,
                volumeVersion = volumeVersion,
                queryArgs = queryArgs,
                maxRows = effectiveLimit,
            )
        }

    public suspend fun listTrashedAssets(
        volumeName: String = MediaStore.VOLUME_EXTERNAL,
        filter: MediaFilter = MediaFilter(),
        limit: Int = DEFAULT_PAGE_SIZE,
    ): List<DeviceAsset> =
        withContext(ioDispatcher) {
            val currentPermissions = permissions.currentReadState().permissions
            val effectiveFilter = intersectFilterWithPermissions(filter, currentPermissions)
            if (effectiveFilter.isEmpty) {
                throw DeviceMediaException.PermissionDenied(currentPermissions)
            }
            val effectiveLimit = limit.coerceAtLeast(1)
            val mediaTypes = mediaTypeSqlValues(effectiveFilter)
            val queryArgs =
                Bundle().apply {
                    putString(
                        ContentResolver.QUERY_ARG_SQL_SELECTION,
                        "${MediaStore.Files.FileColumns.MEDIA_TYPE} IN ($mediaTypes)",
                    )
                    putString(
                        ContentResolver.QUERY_ARG_SQL_SORT_ORDER,
                        "${MediaStore.MediaColumns.DATE_EXPIRES} DESC",
                    )
                    putInt(ContentResolver.QUERY_ARG_LIMIT, effectiveLimit)
                    putInt(MediaStore.QUERY_ARG_MATCH_TRASHED, MediaStore.MATCH_ONLY)
                    putInt(MediaStore.QUERY_ARG_MATCH_PENDING, MediaStore.MATCH_EXCLUDE)
                }
            val volumeVersion =
                if (volumeName == MediaStore.VOLUME_EXTERNAL) null
                else mediaStoreVersion(volumeName)
            queryAssetsWithBundle(
                volumeName = volumeName,
                volumeVersion = volumeVersion,
                queryArgs = queryArgs,
                maxRows = effectiveLimit,
            )
        }

    public suspend fun fetchAsset(
        identity: DeviceAssetIdentity,
        includeTrashed: Boolean = true,
        includePending: Boolean = true,
    ): DeviceAsset? =
        withContext(ioDispatcher) {
            fetchAssetCancellable(
                identity = identity,
                includeTrashed = includeTrashed,
                includePending = includePending,
            )
        }

    public suspend fun fetchAssetsByIds(
        volumeName: String,
        mediaStoreIds: Collection<Long>,
        includeTrashed: Boolean = true,
        includePending: Boolean = true,
        includeRecentlyUnmounted: Boolean = false,
    ): Map<Long, DeviceAsset> =
        withContext(ioDispatcher) {
            fetchAssetsByIdsCancellable(
                volumeName = volumeName,
                mediaStoreIds = mediaStoreIds,
                includeTrashed = includeTrashed,
                includePending = includePending,
                includeRecentlyUnmounted = includeRecentlyUnmounted,
            )
        }

    internal suspend fun fetchAssetCancellable(
        identity: DeviceAssetIdentity,
        includeTrashed: Boolean = true,
        includePending: Boolean = true,
    ): DeviceAsset? {
        val isPhysicalVolume = identity.volumeName != MediaStore.VOLUME_EXTERNAL
        val liveVersion =
            if (isPhysicalVolume) {
                mediaStoreVersion(identity.volumeName)
            } else {
                null
            }
        if (isPhysicalVolume && liveVersion == null) {
            if (isPhysicalVolumeConfirmedOffline(identity.volumeName)) {
                throw DeviceMediaException.VolumeOffline(identity.volumeName)
            }
            throw DeviceMediaException.OsError(
                "MediaStore version unavailable for ${identity.volumeName}"
            )
        }
        val expectedVersion = identity.mediaStoreVersion
        if (expectedVersion != null && liveVersion != null && liveVersion != expectedVersion) {
            throw DeviceMediaException.WrongIncarnation(
                expected = identity,
                actualGenerationAdded = -1L,
            )
        }
        val rows =
            fetchAssetsByIdsCancellable(
                volumeName = identity.volumeName,
                mediaStoreIds = listOf(identity.mediaStoreId),
                includeTrashed = includeTrashed,
                includePending = includePending,
                preloadedVolumeVersion = liveVersion,
                hasPreloadedVolumeVersion = isPhysicalVolume,
            )
        val asset = rows[identity.mediaStoreId] ?: return null
        if (expectedVersion != null) {
            val actualVersion = asset.identity.mediaStoreVersion
            if (actualVersion == null) {
                throw DeviceMediaException.OsError(
                    "MediaStore version unavailable for ${asset.identity.volumeName}"
                )
            }
            if (actualVersion != expectedVersion) {
                throw DeviceMediaException.WrongIncarnation(
                    expected = identity,
                    actualGenerationAdded = asset.identity.generationAdded,
                )
            }
        }
        if (asset.identity.generationAdded != identity.generationAdded) {
            throw DeviceMediaException.WrongIncarnation(
                expected = identity,
                actualGenerationAdded = asset.identity.generationAdded,
            )
        }
        return asset
    }

    internal suspend fun fetchAssetsByIdsCancellable(
        volumeName: String,
        mediaStoreIds: Collection<Long>,
        includeTrashed: Boolean = true,
        includePending: Boolean = true,
        includeRecentlyUnmounted: Boolean = false,
        preloadedVolumeVersion: String? = null,
        hasPreloadedVolumeVersion: Boolean = false,
    ): Map<Long, DeviceAsset> {
        val uniqueIds = mediaStoreIds.filter { it >= 0L }.distinct()
        if (uniqueIds.isEmpty()) return emptyMap()
        val currentPermissions = permissions.currentReadState().permissions
        val effectiveFilter = intersectFilterWithPermissions(MediaFilter(), currentPermissions)
        if (effectiveFilter.isEmpty) {
            throw DeviceMediaException.PermissionDenied(currentPermissions)
        }
        val mediaTypes = mediaTypeSqlValues(effectiveFilter)
        val hasResolvedVersion =
            hasPreloadedVolumeVersion || volumeName != MediaStore.VOLUME_EXTERNAL
        val volumeVersion =
            when {
                hasPreloadedVolumeVersion -> preloadedVolumeVersion
                volumeName == MediaStore.VOLUME_EXTERNAL -> null
                else -> mediaStoreVersion(volumeName)
            }

        val results = LinkedHashMap<Long, DeviceAsset>(uniqueIds.size)
        for (chunk in uniqueIds.chunked(ID_QUERY_CHUNK_SIZE)) {
            currentCoroutineContext().ensureActive()
            val queryArgs =
                buildIdQueryArgs(
                    chunk = chunk,
                    mediaTypes = mediaTypes,
                    includeTrashed = includeTrashed,
                    includePending = includePending,
                    includeRecentlyUnmounted = includeRecentlyUnmounted,
                )
            for (asset in
                queryAssetsWithBundle(
                    volumeName = volumeName,
                    volumeVersion = volumeVersion,
                    queryArgs = queryArgs,
                    maxRows = chunk.size,
                    hasResolvedVolumeVersion = hasResolvedVersion,
                )) {
                results[asset.identity.mediaStoreId] = asset
            }
        }
        return results
    }

    private fun buildIdQueryArgs(
        chunk: List<Long>,
        mediaTypes: String,
        includeTrashed: Boolean,
        includePending: Boolean,
        includeRecentlyUnmounted: Boolean,
    ): Bundle {
        val placeholders = chunk.joinToString(",") { "?" }
        return Bundle().apply {
            putString(
                ContentResolver.QUERY_ARG_SQL_SELECTION,
                "${MediaStore.Files.FileColumns._ID} IN ($placeholders) AND " +
                    "${MediaStore.Files.FileColumns.MEDIA_TYPE} IN ($mediaTypes)",
            )
            putStringArray(
                ContentResolver.QUERY_ARG_SQL_SELECTION_ARGS,
                chunk.map { it.toString() }.toTypedArray(),
            )
            putInt(
                MediaStore.QUERY_ARG_MATCH_TRASHED,
                if (includeTrashed) MediaStore.MATCH_INCLUDE else MediaStore.MATCH_EXCLUDE,
            )
            putInt(
                MediaStore.QUERY_ARG_MATCH_PENDING,
                if (includePending) MediaStore.MATCH_INCLUDE else MediaStore.MATCH_EXCLUDE,
            )
            if (includeRecentlyUnmounted && Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                putBoolean(MediaStore.QUERY_ARG_INCLUDE_RECENTLY_UNMOUNTED_VOLUMES, true)
            }
        }
    }

    internal fun fetchOwnedAssetByUriSync(
        uri: Uri,
        fallbackVolumeName: String,
        fallbackMediaType: DeviceMediaType,
    ): DeviceAsset? =
        Companion.fetchOwnedAssetByUriSync(
            context = appContext,
            uri = uri,
            fallbackVolumeName = fallbackVolumeName,
            fallbackMediaType = fallbackMediaType,
        )

    internal suspend fun queryAssetsWithBundle(
        volumeName: String,
        volumeVersion: String?,
        queryArgs: Bundle,
        maxRows: Int? = null,
        hasResolvedVolumeVersion: Boolean = volumeVersion != null,
    ): List<DeviceAsset> = withCancellationWatcher { signal, finishWatching ->
        val result =
            queryAssetsWithBundleSync(
                volumeName = volumeName,
                volumeVersion = volumeVersion,
                queryArgs = queryArgs,
                maxRows = maxRows,
                cancellationSignal = signal,
                hasResolvedVolumeVersion = hasResolvedVolumeVersion,
            )
        finishWatching()
        if (signal.isCanceled) {
            throw CancellationException("MediaStore query cancelled")
        }
        result
    }

    internal fun queryAssetsWithBundleSync(
        volumeName: String,
        volumeVersion: String?,
        queryArgs: Bundle,
        maxRows: Int? = null,
        cancellationSignal: CancellationSignal? = null,
        hasResolvedVolumeVersion: Boolean = volumeVersion != null,
    ): List<DeviceAsset> {
        val uri = MediaStore.Files.getContentUri(volumeName)
        val cursor =
            try {
                contentResolver.query(uri, ASSET_PROJECTION, queryArgs, cancellationSignal)
            } catch (error: Exception) {
                throw mapProviderFailure(volumeName, error)
            }
        if (cursor == null) {
            throw classifyNullCursor(volumeName)
        }
        try {
            val columns = AssetColumnIndices(cursor)
            val capacity =
                if (maxRows != null) {
                    minOf(maxRows, cursor.count.coerceAtLeast(0))
                } else {
                    cursor.count.coerceAtLeast(0)
                }
            val versionByVolume = HashMap<String, String?>(2)
            if (hasResolvedVolumeVersion && volumeName != MediaStore.VOLUME_EXTERNAL) {
                versionByVolume[volumeName] = volumeVersion
            }
            val assets = ArrayList<DeviceAsset>(capacity)
            while (cursor.moveToNext()) {
                if (cancellationSignal?.isCanceled == true) {
                    throw CancellationException("MediaStore query cancelled")
                }
                if (maxRows != null && assets.size >= maxRows) break
                val parsed =
                    parseAssetRow(
                        c = cursor,
                        cols = columns,
                        fallbackVolumeName = volumeName,
                        versionByVolume = versionByVolume,
                    )
                if (parsed != null) {
                    assets.add(parsed)
                }
            }
            return assets
        } catch (error: Exception) {
            throw mapProviderFailure(volumeName, error)
        } finally {
            cursor.close()
        }
    }

    internal fun mapProviderFailure(volumeName: String, error: Exception): Throwable {
        if (error is CancellationException) return error
        if (error is OperationCanceledException) {
            return CancellationException("MediaStore query cancelled")
        }
        if (error is DeviceMediaException) return error
        val livePermissions = permissions.currentReadState().permissions
        if (error is SecurityException || !livePermissions.hasAnyReadAccess) {
            return DeviceMediaException.PermissionDenied(livePermissions, error)
        }
        if (isPhysicalVolumeConfirmedOffline(volumeName)) {
            return DeviceMediaException.VolumeOffline(volumeName)
        }
        return DeviceMediaException.OsError(
            "MediaStore query failed for volume=$volumeName: ${error.message}",
            error,
        )
    }

    internal fun classifyNullCursor(volumeName: String): DeviceMediaException {
        val livePermissions = permissions.currentReadState().permissions
        if (!livePermissions.hasAnyReadAccess) {
            return DeviceMediaException.PermissionDenied(livePermissions)
        }
        if (isPhysicalVolumeConfirmedOffline(volumeName)) {
            return DeviceMediaException.VolumeOffline(volumeName)
        }
        return DeviceMediaException.OsError(
            "MediaStore returned null cursor for volume=$volumeName"
        )
    }

    internal fun isPhysicalVolumeConfirmedOffline(volumeName: String): Boolean {
        if (volumeName == MediaStore.VOLUME_EXTERNAL) return false
        val mounted = tryMountedVolumes() ?: return false
        return volumeName !in mounted
    }

    internal fun intersectFilterWithPermissions(
        filter: MediaFilter,
        permissions: MediaPermissions,
    ): MediaFilter =
        MediaFilter(
            includeImages = filter.includeImages && permissions.canRead(DeviceMediaType.IMAGE),
            includeVideos = filter.includeVideos && permissions.canRead(DeviceMediaType.VIDEO),
        )

    internal fun mediaTypeSqlValues(filter: MediaFilter): String {
        val types = ArrayList<Int>(2)
        if (filter.includeImages) types.add(MediaStore.Files.FileColumns.MEDIA_TYPE_IMAGE)
        if (filter.includeVideos) types.add(MediaStore.Files.FileColumns.MEDIA_TYPE_VIDEO)
        return types.joinToString(",")
    }

    private fun resolvePhysicalVolumeVersion(
        volumeName: String,
        cache: MutableMap<String, String?>,
    ): String? {
        if (volumeName == MediaStore.VOLUME_EXTERNAL) return null
        if (cache.containsKey(volumeName)) {
            return cache[volumeName]
        }
        val resolved = mediaStoreVersion(volumeName)
        cache[volumeName] = resolved
        return resolved
    }

    private fun parseAssetRow(
        c: Cursor,
        cols: AssetColumnIndices,
        fallbackVolumeName: String,
        versionByVolume: MutableMap<String, String?>,
    ): DeviceAsset? {
        val mediaType =
            when (c.getInt(cols.mediaType)) {
                MediaStore.Files.FileColumns.MEDIA_TYPE_IMAGE -> DeviceMediaType.IMAGE
                MediaStore.Files.FileColumns.MEDIA_TYPE_VIDEO -> DeviceMediaType.VIDEO
                else -> return null
            }
        return parseCommonAssetRow(
            c = c,
            cols = cols,
            mediaType = mediaType,
            fallbackVolumeName = fallbackVolumeName,
            resolveVersion = { vol -> resolvePhysicalVolumeVersion(vol, versionByVolume) },
        )
    }

    internal companion object {
        const val DEFAULT_PAGE_SIZE: Int = 500
        const val ID_QUERY_CHUNK_SIZE: Int = 500

        internal fun fetchOwnedAssetByUriSync(
            context: Context,
            uri: Uri,
            fallbackVolumeName: String,
            fallbackMediaType: DeviceMediaType,
        ): DeviceAsset? {
            val appContext = context.applicationContext
            return try {
                val cursor =
                    appContext.contentResolver.query(uri, OWNED_ITEM_PROJECTION, null, null, null)
                        ?: return null
                try {
                    if (!cursor.moveToFirst()) return null
                    val cols = AssetColumnIndices(cursor, requireMediaType = false)
                    if (cols.id < 0 || cols.generationAdded < 0 || cols.generationModified < 0) {
                        return null
                    }
                    parseCommonAssetRow(
                        c = cursor,
                        cols = cols,
                        mediaType = fallbackMediaType,
                        fallbackVolumeName = fallbackVolumeName,
                        resolveVersion = { vol ->
                            try {
                                MediaStore.getVersion(appContext, vol)
                            } catch (_: Exception) {
                                null
                            }
                        },
                    )
                } finally {
                    cursor.close()
                }
            } catch (_: Exception) {
                null
            }
        }

        private fun parseCommonAssetRow(
            c: Cursor,
            cols: AssetColumnIndices,
            mediaType: DeviceMediaType,
            fallbackVolumeName: String,
            resolveVersion: (String) -> String?,
        ): DeviceAsset {
            val volumeName = c.stringOrNull(cols.volumeName) ?: fallbackVolumeName
            val rowVersion = resolveVersion(volumeName)
            val id = c.getLong(cols.id)
            val genAdded = c.getLong(cols.generationAdded)
            val genModified = c.getLong(cols.generationModified)
            val isPendingValue = c.intOrNull(cols.isPending)
            val isTrashedValue = c.intOrNull(cols.isTrashed)
            val status =
                when {
                    isPendingValue == null || isTrashedValue == null -> DeviceAssetStatus.UNKNOWN
                    isPendingValue == 1 -> DeviceAssetStatus.PENDING
                    isTrashedValue == 1 -> DeviceAssetStatus.TRASHED
                    else -> DeviceAssetStatus.AVAILABLE
                }
            val identity =
                DeviceAssetIdentity(
                    volumeName = volumeName,
                    mediaStoreId = id,
                    generationAdded = genAdded,
                    mediaStoreVersion = rowVersion,
                )
            return DeviceAsset(
                identity = identity,
                generationModified = genModified,
                contentUri = contentUriFor(volumeName, id, mediaType),
                mediaType = mediaType,
                status = status,
                displayName = c.stringOrNull(cols.displayName),
                mimeType = c.stringOrNull(cols.mimeType),
                relativePath = c.stringOrNull(cols.relativePath),
                bucketId = c.stringOrNull(cols.bucketId),
                bucketDisplayName = c.stringOrNull(cols.bucketDisplayName),
                documentId = c.stringOrNull(cols.documentId),
                instanceId = c.stringOrNull(cols.instanceId),
                originalDocumentId = c.stringOrNull(cols.originalDocumentId),
                dateTakenMillis = c.longOrNull(cols.dateTaken),
                dateAddedSeconds = c.longOrNull(cols.dateAdded),
                dateModifiedSeconds = c.longOrNull(cols.dateModified),
                dateExpiresSeconds = c.longOrNull(cols.dateExpires),
                width = c.intOrNull(cols.width)?.takeIf { it > 0 },
                height = c.intOrNull(cols.height)?.takeIf { it > 0 },
                orientationDegrees = c.intOrNull(cols.orientation),
                durationMillis = c.longOrNull(cols.duration),
                sizeBytes = c.longOrNull(cols.size),
                isFavorite = c.intOrNull(cols.isFavorite) == 1,
                isDrm = c.intOrNull(cols.isDrm) == 1,
                captureFrameRate = c.floatOrNull(cols.captureFrameRate),
            )
        }

        private class AssetColumnIndices(cursor: Cursor, requireMediaType: Boolean = true) {
            val id =
                if (requireMediaType) cursor.getColumnIndexOrThrow(MediaStore.Files.FileColumns._ID)
                else cursor.getColumnIndex(MediaStore.MediaColumns._ID)
            val mediaType =
                if (requireMediaType) {
                    cursor.getColumnIndexOrThrow(MediaStore.Files.FileColumns.MEDIA_TYPE)
                } else {
                    -1
                }
            val volumeName = cursor.getColumnIndex(MediaStore.MediaColumns.VOLUME_NAME)
            val generationAdded =
                if (requireMediaType) {
                    cursor.getColumnIndexOrThrow(MediaStore.MediaColumns.GENERATION_ADDED)
                } else {
                    cursor.getColumnIndex(MediaStore.MediaColumns.GENERATION_ADDED)
                }
            val generationModified =
                if (requireMediaType) {
                    cursor.getColumnIndexOrThrow(MediaStore.MediaColumns.GENERATION_MODIFIED)
                } else {
                    cursor.getColumnIndex(MediaStore.MediaColumns.GENERATION_MODIFIED)
                }
            val displayName = cursor.getColumnIndex(MediaStore.MediaColumns.DISPLAY_NAME)
            val mimeType = cursor.getColumnIndex(MediaStore.MediaColumns.MIME_TYPE)
            val relativePath = cursor.getColumnIndex(MediaStore.MediaColumns.RELATIVE_PATH)
            val bucketId = cursor.getColumnIndex(MediaStore.MediaColumns.BUCKET_ID)
            val bucketDisplayName =
                cursor.getColumnIndex(MediaStore.MediaColumns.BUCKET_DISPLAY_NAME)
            val documentId = cursor.getColumnIndex(MediaStore.MediaColumns.DOCUMENT_ID)
            val instanceId = cursor.getColumnIndex(MediaStore.MediaColumns.INSTANCE_ID)
            val originalDocumentId =
                cursor.getColumnIndex(MediaStore.MediaColumns.ORIGINAL_DOCUMENT_ID)
            val dateTaken = cursor.getColumnIndex(MediaStore.MediaColumns.DATE_TAKEN)
            val dateAdded = cursor.getColumnIndex(MediaStore.MediaColumns.DATE_ADDED)
            val dateModified = cursor.getColumnIndex(MediaStore.MediaColumns.DATE_MODIFIED)
            val dateExpires = cursor.getColumnIndex(MediaStore.MediaColumns.DATE_EXPIRES)
            val width = cursor.getColumnIndex(MediaStore.MediaColumns.WIDTH)
            val height = cursor.getColumnIndex(MediaStore.MediaColumns.HEIGHT)
            val orientation = cursor.getColumnIndex(MediaStore.MediaColumns.ORIENTATION)
            val duration = cursor.getColumnIndex(MediaStore.MediaColumns.DURATION)
            val size = cursor.getColumnIndex(MediaStore.MediaColumns.SIZE)
            val isTrashed = cursor.getColumnIndex(MediaStore.MediaColumns.IS_TRASHED)
            val isFavorite = cursor.getColumnIndex(MediaStore.MediaColumns.IS_FAVORITE)
            val isPending = cursor.getColumnIndex(MediaStore.MediaColumns.IS_PENDING)
            val isDrm = cursor.getColumnIndex(MediaStore.MediaColumns.IS_DRM)
            val captureFrameRate = cursor.getColumnIndex(MediaStore.MediaColumns.CAPTURE_FRAMERATE)
        }

        val ASSET_PROJECTION: Array<String> =
            arrayOf(
                MediaStore.Files.FileColumns._ID,
                MediaStore.Files.FileColumns.MEDIA_TYPE,
                MediaStore.MediaColumns.VOLUME_NAME,
                MediaStore.MediaColumns.GENERATION_ADDED,
                MediaStore.MediaColumns.GENERATION_MODIFIED,
                MediaStore.MediaColumns.DISPLAY_NAME,
                MediaStore.MediaColumns.MIME_TYPE,
                MediaStore.MediaColumns.RELATIVE_PATH,
                MediaStore.MediaColumns.BUCKET_ID,
                MediaStore.MediaColumns.BUCKET_DISPLAY_NAME,
                MediaStore.MediaColumns.DOCUMENT_ID,
                MediaStore.MediaColumns.INSTANCE_ID,
                MediaStore.MediaColumns.ORIGINAL_DOCUMENT_ID,
                MediaStore.MediaColumns.DATE_TAKEN,
                MediaStore.MediaColumns.DATE_ADDED,
                MediaStore.MediaColumns.DATE_MODIFIED,
                MediaStore.MediaColumns.DATE_EXPIRES,
                MediaStore.MediaColumns.WIDTH,
                MediaStore.MediaColumns.HEIGHT,
                MediaStore.MediaColumns.ORIENTATION,
                MediaStore.MediaColumns.DURATION,
                MediaStore.MediaColumns.SIZE,
                MediaStore.MediaColumns.IS_TRASHED,
                MediaStore.MediaColumns.IS_FAVORITE,
                MediaStore.MediaColumns.IS_PENDING,
                MediaStore.MediaColumns.IS_DRM,
                MediaStore.MediaColumns.CAPTURE_FRAMERATE,
            )

        val OWNED_ITEM_PROJECTION: Array<String> =
            arrayOf(
                MediaStore.MediaColumns._ID,
                MediaStore.MediaColumns.VOLUME_NAME,
                MediaStore.MediaColumns.GENERATION_ADDED,
                MediaStore.MediaColumns.GENERATION_MODIFIED,
                MediaStore.MediaColumns.DISPLAY_NAME,
                MediaStore.MediaColumns.MIME_TYPE,
                MediaStore.MediaColumns.RELATIVE_PATH,
                MediaStore.MediaColumns.BUCKET_ID,
                MediaStore.MediaColumns.BUCKET_DISPLAY_NAME,
                MediaStore.MediaColumns.DOCUMENT_ID,
                MediaStore.MediaColumns.INSTANCE_ID,
                MediaStore.MediaColumns.ORIGINAL_DOCUMENT_ID,
                MediaStore.MediaColumns.DATE_TAKEN,
                MediaStore.MediaColumns.DATE_ADDED,
                MediaStore.MediaColumns.DATE_MODIFIED,
                MediaStore.MediaColumns.DATE_EXPIRES,
                MediaStore.MediaColumns.WIDTH,
                MediaStore.MediaColumns.HEIGHT,
                MediaStore.MediaColumns.ORIENTATION,
                MediaStore.MediaColumns.DURATION,
                MediaStore.MediaColumns.SIZE,
                MediaStore.MediaColumns.IS_TRASHED,
                MediaStore.MediaColumns.IS_FAVORITE,
                MediaStore.MediaColumns.IS_PENDING,
                MediaStore.MediaColumns.IS_DRM,
                MediaStore.MediaColumns.CAPTURE_FRAMERATE,
            )
    }
}

internal class AlbumSummaryAccumulator {
    private class Entry(
        val volumeName: String,
        val relativePath: String,
        var bucketId: String?,
        var displayName: String,
        var coverIdentity: DeviceAssetIdentity,
        var latestDateAddedSeconds: Long?,
        var count: Int = 1,
    )

    private val folders = LinkedHashMap<String, Entry>()

    fun observe(
        relativePath: String,
        bucketId: String?,
        displayName: String?,
        identity: DeviceAssetIdentity,
        dateAddedSeconds: Long?,
    ) {
        val existing = folders[relativePath]
        if (existing == null) {
            folders[relativePath] =
                Entry(
                    volumeName = identity.volumeName,
                    relativePath = relativePath,
                    bucketId = bucketId,
                    displayName =
                        resolveDisplayName(
                            displayName = displayName,
                            relativePath = relativePath,
                            volumeName = identity.volumeName,
                        ),
                    coverIdentity = identity,
                    latestDateAddedSeconds = dateAddedSeconds,
                )
            return
        }
        existing.count += 1
        val newDate = dateAddedSeconds ?: Long.MIN_VALUE
        val currentDate = existing.latestDateAddedSeconds ?: Long.MIN_VALUE
        if (
            newDate > currentDate ||
                (newDate == currentDate &&
                    identity.mediaStoreId > existing.coverIdentity.mediaStoreId)
        ) {
            existing.latestDateAddedSeconds = dateAddedSeconds
            existing.coverIdentity = identity
            if (!displayName.isNullOrBlank()) {
                existing.displayName = displayName
            }
            if (!bucketId.isNullOrBlank()) {
                existing.bucketId = bucketId
            }
        }
    }

    fun build(): List<DeviceAlbum> =
        folders.values
            .map { entry ->
                DeviceAlbum(
                    volumeName = entry.volumeName,
                    relativePath = entry.relativePath,
                    bucketId = entry.bucketId,
                    displayName = entry.displayName,
                    assetCount = entry.count,
                    coverAssetIdentity = entry.coverIdentity,
                    latestDateAddedSeconds = entry.latestDateAddedSeconds,
                )
            }
            .sortedByDescending { it.latestDateAddedSeconds ?: 0L }

    private fun resolveDisplayName(
        displayName: String?,
        relativePath: String,
        volumeName: String,
    ): String {
        if (!displayName.isNullOrBlank()) return displayName
        val segment = relativePath.trim('/').substringAfterLast('/')
        return segment.ifEmpty { volumeName }
    }
}

internal fun Cursor.stringOrNull(index: Int): String? =
    if (index < 0 || isNull(index)) null else getString(index)

internal fun Cursor.longOrNull(index: Int): Long? =
    if (index < 0 || isNull(index)) null else getLong(index)

internal fun Cursor.intOrNull(index: Int): Int? =
    if (index < 0 || isNull(index)) null else getInt(index)

internal fun Cursor.floatOrNull(index: Int): Float? =
    if (index < 0 || isNull(index)) null else getFloat(index)
