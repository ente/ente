package io.ente.devicemedia

import android.content.ContentResolver
import android.content.Context
import android.os.Bundle
import android.os.CancellationSignal
import android.provider.MediaStore
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

public class MediaScanner(
    context: Context,
    private val reader: MediaLibraryReader,
    private val permissions: MediaPermissionManager,
    private val ioDispatcher: CoroutineDispatcher = Dispatchers.IO,
) {
    private val contentResolver: ContentResolver = context.applicationContext.contentResolver
    private val volumeLocks = ConcurrentHashMap<String, Mutex>()

    private fun lockFor(volumeName: String): Mutex =
        volumeLocks.computeIfAbsent(volumeName) { Mutex() }

    public suspend fun inspectVolumes(
        previousCheckpoints: Map<String, AndroidVolumeCheckpoint?>,
        filter: MediaFilter = MediaFilter(),
    ): List<VolumeInspection> =
        withContext(ioDispatcher) {
            val currentPermissions = permissions.currentReadState().permissions
            val effectiveFilter = reader.intersectFilterWithPermissions(filter, currentPermissions)
            val mounted = reader.mountedVolumes()
            val allVolumes = (mounted + previousCheckpoints.keys).sorted()

            allVolumes.map { volumeName ->
                if (volumeName !in mounted) {
                    VolumeInspection(
                        volumeName = volumeName,
                        status = VolumeSyncStatus.OFFLINE,
                        currentMediaStoreVersion = null,
                    )
                } else {
                    val version = reader.mediaStoreVersion(volumeName)
                    val previous = previousCheckpoints[volumeName]
                    when {
                        version == null ->
                            VolumeInspection(
                                volumeName = volumeName,
                                status = VolumeSyncStatus.MOUNTED_NEEDS_RESCAN,
                                currentMediaStoreVersion = null,
                                resetReason = VolumeResetReason.MEDIA_STORE_VERSION_UNAVAILABLE,
                            )

                        previous == null ->
                            VolumeInspection(
                                volumeName = volumeName,
                                status = VolumeSyncStatus.MOUNTED_NEEDS_RESCAN,
                                currentMediaStoreVersion = version,
                                resetReason = VolumeResetReason.VOLUME_NEW_OR_REMOUNTED,
                            )

                        previous.mediaStoreVersion != version ->
                            VolumeInspection(
                                volumeName = volumeName,
                                status = VolumeSyncStatus.MOUNTED_NEEDS_RESCAN,
                                currentMediaStoreVersion = version,
                                resetReason = VolumeResetReason.MEDIA_STORE_VERSION_CHANGED,
                            )

                        previous.imageAccess != currentPermissions.images ||
                            previous.videoAccess != currentPermissions.videos ->
                            VolumeInspection(
                                volumeName = volumeName,
                                status = VolumeSyncStatus.MOUNTED_NEEDS_RESCAN,
                                currentMediaStoreVersion = version,
                                resetReason = VolumeResetReason.PERMISSION_SCOPE_CHANGED,
                            )

                        !currentPermissions.hasFullAccessFor(effectiveFilter) ->
                            VolumeInspection(
                                volumeName = volumeName,
                                status = VolumeSyncStatus.MOUNTED_NEEDS_RESCAN,
                                currentMediaStoreVersion = version,
                                resetReason =
                                    VolumeResetReason.PARTIAL_ACCESS_REQUIRES_FULL_RECONCILIATION,
                            )

                        previous.filter != effectiveFilter ->
                            VolumeInspection(
                                volumeName = volumeName,
                                status = VolumeSyncStatus.MOUNTED_NEEDS_RESCAN,
                                currentMediaStoreVersion = version,
                                resetReason = VolumeResetReason.FILTER_SCOPE_CHANGED,
                            )

                        else ->
                            VolumeInspection(
                                volumeName = volumeName,
                                status = VolumeSyncStatus.MOUNTED_READY,
                                currentMediaStoreVersion = version,
                            )
                    }
                }
            }
        }

    public suspend fun scanVolumeFull(
        volumeName: String,
        pageSize: Int = DEFAULT_PAGE_SIZE,
        filter: MediaFilter = MediaFilter(),
        expectedMediaStoreVersion: String? = null,
        onBatch: suspend (VolumeAssetBatch) -> Unit,
    ): VolumeFullScanOutcome =
        withContext(ioDispatcher) {
            lockFor(volumeName).withLock {
                val scanId = UUID.randomUUID().toString()
                val startState = permissions.currentReadState()
                val startPermissions = startState.permissions
                val effectiveFilter =
                    reader.intersectFilterWithPermissions(filter, startPermissions)
                if (effectiveFilter.isEmpty) {
                    return@withLock VolumeFullScanOutcome.AccessLost(scanId, startPermissions)
                }
                if (volumeName !in reader.mountedVolumes()) {
                    return@withLock VolumeFullScanOutcome.VolumeOffline(scanId, volumeName)
                }
                val startVersion =
                    reader.mediaStoreVersion(volumeName)
                        ?: return@withLock VolumeFullScanOutcome.Invalidated(
                            scanId,
                            VolumeResetReason.MEDIA_STORE_VERSION_UNAVAILABLE,
                        )
                if (
                    expectedMediaStoreVersion != null && startVersion != expectedMediaStoreVersion
                ) {
                    return@withLock VolumeFullScanOutcome.Invalidated(
                        scanId,
                        VolumeResetReason.MEDIA_STORE_VERSION_CHANGED,
                    )
                }
                val generationWatermark =
                    reader.mediaStoreGeneration(volumeName)
                        ?: return@withLock VolumeFullScanOutcome.Invalidated(
                            scanId,
                            VolumeResetReason.MEDIA_STORE_VERSION_UNAVAILABLE,
                        )

                val effectivePageSize = pageSize.coerceAtLeast(1)
                val mediaTypes = reader.mediaTypeSqlValues(effectiveFilter)
                val albumAccumulator = AlbumSummaryAccumulator()
                var lastId = 0L
                var totalScanned = 0

                while (true) {
                    currentCoroutineContext().ensureActive()
                    val queryArgs =
                        Bundle().apply {
                            putString(
                                ContentResolver.QUERY_ARG_SQL_SELECTION,
                                "${MediaStore.Files.FileColumns.MEDIA_TYPE} IN ($mediaTypes) AND " +
                                    "${MediaStore.Files.FileColumns._ID} > ?",
                            )
                            putStringArray(
                                ContentResolver.QUERY_ARG_SQL_SELECTION_ARGS,
                                arrayOf(lastId.toString()),
                            )
                            putString(
                                ContentResolver.QUERY_ARG_SQL_SORT_ORDER,
                                "${MediaStore.Files.FileColumns._ID} ASC",
                            )
                            putInt(ContentResolver.QUERY_ARG_LIMIT, effectivePageSize)
                            putInt(MediaStore.QUERY_ARG_MATCH_TRASHED, MediaStore.MATCH_INCLUDE)
                            putInt(MediaStore.QUERY_ARG_MATCH_PENDING, MediaStore.MATCH_INCLUDE)
                        }

                    val page =
                        try {
                            reader.queryAssetsWithBundle(
                                volumeName = volumeName,
                                volumeVersion = startVersion,
                                queryArgs = queryArgs,
                                maxRows = effectivePageSize,
                            )
                        } catch (_: DeviceMediaException.VolumeOffline) {
                            return@withLock VolumeFullScanOutcome.VolumeOffline(scanId, volumeName)
                        } catch (error: DeviceMediaException.PermissionDenied) {
                            return@withLock VolumeFullScanOutcome.AccessLost(
                                scanId,
                                error.permissions,
                            )
                        }

                    if (page.isEmpty()) break
                    val nextLastId = page.last().identity.mediaStoreId
                    if (nextLastId <= lastId) {
                        throw DeviceMediaException.OsError(
                            "MediaStore paging failed to advance _ID on $volumeName " +
                                "(previous=$lastId, next=$nextLastId)"
                        )
                    }
                    lastId = nextLastId
                    totalScanned += page.size

                    for (asset in page) {
                        if (asset.status == DeviceAssetStatus.AVAILABLE) {
                            val relativePath = asset.relativePath
                            if (relativePath != null) {
                                albumAccumulator.observe(
                                    relativePath = relativePath,
                                    bucketId = asset.bucketId,
                                    displayName = asset.bucketDisplayName,
                                    identity = asset.identity,
                                    dateAddedSeconds = asset.dateAddedSeconds,
                                )
                            }
                        }
                    }

                    onBatch(
                        VolumeAssetBatch(
                            scanId = scanId,
                            volumeName = volumeName,
                            assets = page,
                        )
                    )
                }

                val endState = permissions.currentReadState()
                val endPermissions = endState.permissions
                if (!endPermissions.hasAnyReadAccess) {
                    return@withLock VolumeFullScanOutcome.AccessLost(scanId, endPermissions)
                }
                if (
                    endPermissions.images != startPermissions.images ||
                        endPermissions.videos != startPermissions.videos
                ) {
                    return@withLock VolumeFullScanOutcome.Invalidated(
                        scanId,
                        VolumeResetReason.PERMISSION_SCOPE_CHANGED,
                    )
                }
                if (endState.visibilityRevision != startState.visibilityRevision) {
                    return@withLock VolumeFullScanOutcome.Invalidated(
                        scanId,
                        VolumeResetReason.VISIBILITY_CHANGED_MID_SCAN,
                    )
                }
                if (volumeName !in reader.mountedVolumes()) {
                    return@withLock VolumeFullScanOutcome.Invalidated(
                        scanId,
                        VolumeResetReason.VOLUME_UNMOUNTED_MID_SCAN,
                    )
                }
                val endVersion = reader.mediaStoreVersion(volumeName)
                if (endVersion == null) {
                    return@withLock VolumeFullScanOutcome.Invalidated(
                        scanId,
                        VolumeResetReason.MEDIA_STORE_VERSION_UNAVAILABLE,
                    )
                }
                if (endVersion != startVersion) {
                    return@withLock VolumeFullScanOutcome.Invalidated(
                        scanId,
                        VolumeResetReason.MEDIA_STORE_CHANGED_MID_SCAN,
                    )
                }

                val unseenPolicy =
                    if (endPermissions.hasFullAccessFor(filter)) {
                        VolumeUnseenPolicy.MARK_ABSENT_FROM_INDEX
                    } else {
                        VolumeUnseenPolicy.MARK_ACCESS_LOST
                    }
                val checkpoint =
                    AndroidVolumeCheckpoint(
                        volumeName = volumeName,
                        mediaStoreVersion = endVersion,
                        lastGeneration = generationWatermark,
                        imageAccess = endPermissions.images,
                        videoAccess = endPermissions.videos,
                        filter = effectiveFilter,
                    )
                VolumeFullScanOutcome.Completed(
                    scanId = scanId,
                    checkpoint = checkpoint,
                    unseenPolicy = unseenPolicy,
                    scannedAssetCount = totalScanned,
                    albums = albumAccumulator.build(),
                )
            }
        }

    public suspend fun scanVolumeIncremental(
        checkpoint: AndroidVolumeCheckpoint,
        pageSize: Int = DEFAULT_PAGE_SIZE,
        filter: MediaFilter = checkpoint.filter,
        onBatch: suspend (VolumeAssetBatch) -> Unit,
    ): VolumeIncrementalOutcome =
        withContext(ioDispatcher) {
            lockFor(checkpoint.volumeName).withLock {
                val volumeName = checkpoint.volumeName
                val scanId = UUID.randomUUID().toString()
                val startState = permissions.currentReadState()
                val startPermissions = startState.permissions
                val effectiveFilter =
                    reader.intersectFilterWithPermissions(filter, startPermissions)
                if (effectiveFilter.isEmpty) {
                    return@withLock VolumeIncrementalOutcome.AccessLost(startPermissions)
                }
                if (
                    startPermissions.images != checkpoint.imageAccess ||
                        startPermissions.videos != checkpoint.videoAccess
                ) {
                    return@withLock VolumeIncrementalOutcome.RequiresFullRescan(
                        VolumeResetReason.PERMISSION_SCOPE_CHANGED
                    )
                }
                // Partial-access swaps can add older rows with generation <= lastGeneration.
                if (!startPermissions.hasFullAccessFor(effectiveFilter)) {
                    return@withLock VolumeIncrementalOutcome.RequiresFullRescan(
                        VolumeResetReason.PARTIAL_ACCESS_REQUIRES_FULL_RECONCILIATION
                    )
                }
                if (effectiveFilter != checkpoint.filter) {
                    return@withLock VolumeIncrementalOutcome.RequiresFullRescan(
                        VolumeResetReason.FILTER_SCOPE_CHANGED
                    )
                }
                if (volumeName !in reader.mountedVolumes()) {
                    return@withLock VolumeIncrementalOutcome.VolumeOffline(volumeName)
                }
                val startVersion =
                    reader.mediaStoreVersion(volumeName)
                        ?: return@withLock VolumeIncrementalOutcome.RequiresFullRescan(
                            VolumeResetReason.MEDIA_STORE_VERSION_UNAVAILABLE
                        )
                if (startVersion != checkpoint.mediaStoreVersion) {
                    return@withLock VolumeIncrementalOutcome.RequiresFullRescan(
                        VolumeResetReason.MEDIA_STORE_VERSION_CHANGED
                    )
                }

                // Capture watermark before querying so concurrent edits appear on the next pass.
                val generationWatermark =
                    reader.mediaStoreGeneration(volumeName)
                        ?: return@withLock VolumeIncrementalOutcome.RequiresFullRescan(
                            VolumeResetReason.MEDIA_STORE_VERSION_UNAVAILABLE
                        )
                if (generationWatermark < checkpoint.lastGeneration) {
                    return@withLock VolumeIncrementalOutcome.RequiresFullRescan(
                        VolumeResetReason.MEDIA_STORE_VERSION_CHANGED
                    )
                }

                val effectivePageSize = pageSize.coerceAtLeast(1)
                val mediaTypes = reader.mediaTypeSqlValues(effectiveFilter)
                var lastId = 0L
                var changedCount = 0

                while (true) {
                    currentCoroutineContext().ensureActive()
                    val queryArgs =
                        Bundle().apply {
                            putString(
                                ContentResolver.QUERY_ARG_SQL_SELECTION,
                                "${MediaStore.Files.FileColumns.MEDIA_TYPE} IN ($mediaTypes) AND " +
                                    "(${MediaStore.MediaColumns.GENERATION_MODIFIED} > ? OR " +
                                    "${MediaStore.MediaColumns.GENERATION_ADDED} > ?) AND " +
                                    "${MediaStore.Files.FileColumns._ID} > ?",
                            )
                            putStringArray(
                                ContentResolver.QUERY_ARG_SQL_SELECTION_ARGS,
                                arrayOf(
                                    checkpoint.lastGeneration.toString(),
                                    checkpoint.lastGeneration.toString(),
                                    lastId.toString(),
                                ),
                            )
                            putString(
                                ContentResolver.QUERY_ARG_SQL_SORT_ORDER,
                                "${MediaStore.Files.FileColumns._ID} ASC",
                            )
                            putInt(ContentResolver.QUERY_ARG_LIMIT, effectivePageSize)
                            putInt(MediaStore.QUERY_ARG_MATCH_TRASHED, MediaStore.MATCH_INCLUDE)
                            putInt(MediaStore.QUERY_ARG_MATCH_PENDING, MediaStore.MATCH_INCLUDE)
                        }

                    val page =
                        try {
                            reader.queryAssetsWithBundle(
                                volumeName = volumeName,
                                volumeVersion = startVersion,
                                queryArgs = queryArgs,
                                maxRows = effectivePageSize,
                            )
                        } catch (_: DeviceMediaException.VolumeOffline) {
                            return@withLock VolumeIncrementalOutcome.VolumeOffline(volumeName)
                        } catch (error: DeviceMediaException.PermissionDenied) {
                            return@withLock VolumeIncrementalOutcome.AccessLost(error.permissions)
                        }

                    if (page.isEmpty()) break
                    val nextLastId = page.last().identity.mediaStoreId
                    if (nextLastId <= lastId) {
                        throw DeviceMediaException.OsError(
                            "MediaStore incremental paging failed to advance _ID on $volumeName " +
                                "(previous=$lastId, next=$nextLastId)"
                        )
                    }
                    lastId = nextLastId
                    changedCount += page.size
                    onBatch(
                        VolumeAssetBatch(
                            scanId = scanId,
                            volumeName = volumeName,
                            assets = page,
                        )
                    )
                }

                val endState = permissions.currentReadState()
                val endPermissions = endState.permissions
                if (!endPermissions.hasAnyReadAccess) {
                    return@withLock VolumeIncrementalOutcome.AccessLost(endPermissions)
                }
                if (
                    endPermissions.images != startPermissions.images ||
                        endPermissions.videos != startPermissions.videos
                ) {
                    return@withLock VolumeIncrementalOutcome.RequiresFullRescan(
                        VolumeResetReason.PERMISSION_SCOPE_CHANGED
                    )
                }
                if (endState.visibilityRevision != startState.visibilityRevision) {
                    return@withLock VolumeIncrementalOutcome.RequiresFullRescan(
                        VolumeResetReason.VISIBILITY_CHANGED_MID_SCAN
                    )
                }
                if (volumeName !in reader.mountedVolumes()) {
                    return@withLock VolumeIncrementalOutcome.VolumeOffline(volumeName)
                }
                val endVersion = reader.mediaStoreVersion(volumeName)
                if (endVersion == null) {
                    return@withLock VolumeIncrementalOutcome.RequiresFullRescan(
                        VolumeResetReason.MEDIA_STORE_VERSION_UNAVAILABLE
                    )
                }
                if (endVersion != startVersion) {
                    return@withLock VolumeIncrementalOutcome.RequiresFullRescan(
                        VolumeResetReason.MEDIA_STORE_CHANGED_MID_SCAN
                    )
                }

                val nextCheckpoint =
                    checkpoint.copy(
                        lastGeneration = generationWatermark,
                        imageAccess = endPermissions.images,
                        videoAccess = endPermissions.videos,
                        filter = effectiveFilter,
                    )
                VolumeIncrementalOutcome.Applied(
                    checkpoint = nextCheckpoint,
                    changedAssetCount = changedCount,
                )
            }
        }

    public suspend fun reconcileHints(
        volumeName: String,
        identities: Collection<DeviceAssetIdentity>,
        expectedMediaType: DeviceMediaType? = null,
    ): Map<DeviceAssetIdentity, HintReconciliationState> =
        withContext(ioDispatcher) {
            val scoped = identities.filter { it.volumeName == volumeName }
            if (scoped.isEmpty()) return@withContext emptyMap()

            val startState = permissions.currentReadState()
            val startPermissions = startState.permissions
            if (!startPermissions.hasAnyReadAccess) {
                return@withContext scoped.associateWith { HintReconciliationState.AccessLost }
            }
            if (volumeName !in reader.mountedVolumes()) {
                return@withContext scoped.associateWith { HintReconciliationState.VolumeOffline }
            }
            val startVersion = reader.mediaStoreVersion(volumeName)

            val fetched =
                try {
                    reader.fetchAssetsByIdsCancellable(
                        volumeName = volumeName,
                        mediaStoreIds = scoped.map { it.mediaStoreId },
                        includeTrashed = true,
                        includePending = true,
                        includeRecentlyUnmounted = true,
                    )
                } catch (_: DeviceMediaException.VolumeOffline) {
                    return@withContext scoped.associateWith {
                        HintReconciliationState.VolumeOffline
                    }
                } catch (_: DeviceMediaException.PermissionDenied) {
                    return@withContext scoped.associateWith { HintReconciliationState.AccessLost }
                }

            val endState = permissions.currentReadState()
            val endPermissions = endState.permissions
            if (
                !endPermissions.hasAnyReadAccess ||
                    endPermissions.images != startPermissions.images ||
                    endPermissions.videos != startPermissions.videos ||
                    endState.visibilityRevision != startState.visibilityRevision
            ) {
                return@withContext scoped.associateWith { HintReconciliationState.AccessLost }
            }
            if (volumeName !in reader.mountedVolumes()) {
                return@withContext scoped.associateWith { HintReconciliationState.VolumeOffline }
            }
            val endVersion = reader.mediaStoreVersion(volumeName)
            if (startVersion == null || endVersion == null) {
                return@withContext scoped.associateWith {
                    HintReconciliationState.VolumeVersionUnavailable
                }
            }
            if (endVersion != startVersion) {
                return@withContext scoped.associateWith {
                    HintReconciliationState.VolumeVersionChanged
                }
            }

            val result = LinkedHashMap<DeviceAssetIdentity, HintReconciliationState>(scoped.size)
            for (expected in scoped) {
                if (
                    expected.mediaStoreVersion != null && endVersion != expected.mediaStoreVersion
                ) {
                    result[expected] = HintReconciliationState.VolumeVersionChanged
                    continue
                }
                val actual = fetched[expected.mediaStoreId]
                result[expected] =
                    when {
                        actual != null &&
                            actual.identity.generationAdded == expected.generationAdded ->
                            HintReconciliationState.Present(actual)

                        actual != null -> HintReconciliationState.Replaced(actual)

                        !endPermissions.hasFullReadAccessFor(expectedMediaType) ->
                            HintReconciliationState.AccessLost

                        else -> HintReconciliationState.Missing
                    }
            }
            result
        }

    public suspend fun streamLiveIdentities(
        volumeName: String,
        expectedMediaStoreVersion: String,
        pageSize: Int = IDENTITY_SWEEP_PAGE_SIZE,
        filter: MediaFilter = MediaFilter(),
        onChunk: suspend (List<DeviceAssetIdentity>) -> Unit,
    ): IdentitySweepOutcome =
        withContext(ioDispatcher) {
            lockFor(volumeName).withLock {
                val startState = permissions.currentReadState()
                val startPermissions = startState.permissions
                if (!startPermissions.hasFullAccessFor(filter) || filter.isEmpty) {
                    return@withLock IdentitySweepOutcome.AccessLost(startPermissions)
                }
                if (volumeName !in reader.mountedVolumes()) {
                    return@withLock IdentitySweepOutcome.VolumeOffline(volumeName)
                }
                val startVersion = reader.mediaStoreVersion(volumeName)
                if (startVersion == null) {
                    return@withLock IdentitySweepOutcome.RequiresFullRescan(
                        VolumeResetReason.MEDIA_STORE_VERSION_UNAVAILABLE
                    )
                }
                if (startVersion != expectedMediaStoreVersion) {
                    return@withLock IdentitySweepOutcome.RequiresFullRescan(
                        VolumeResetReason.MEDIA_STORE_VERSION_CHANGED
                    )
                }

                val effectivePageSize = pageSize.coerceAtLeast(1)
                val mediaTypes = reader.mediaTypeSqlValues(filter)
                val uri = MediaStore.Files.getContentUri(volumeName)
                var lastId = 0L
                var totalLive = 0

                while (true) {
                    currentCoroutineContext().ensureActive()
                    val queryArgs =
                        Bundle().apply {
                            putString(
                                ContentResolver.QUERY_ARG_SQL_SELECTION,
                                "${MediaStore.Files.FileColumns.MEDIA_TYPE} IN ($mediaTypes) AND " +
                                    "${MediaStore.Files.FileColumns._ID} > ?",
                            )
                            putStringArray(
                                ContentResolver.QUERY_ARG_SQL_SELECTION_ARGS,
                                arrayOf(lastId.toString()),
                            )
                            putString(
                                ContentResolver.QUERY_ARG_SQL_SORT_ORDER,
                                "${MediaStore.Files.FileColumns._ID} ASC",
                            )
                            putInt(ContentResolver.QUERY_ARG_LIMIT, effectivePageSize)
                            putInt(MediaStore.QUERY_ARG_MATCH_TRASHED, MediaStore.MATCH_INCLUDE)
                            putInt(MediaStore.QUERY_ARG_MATCH_PENDING, MediaStore.MATCH_INCLUDE)
                        }

                    val chunk =
                        try {
                            queryIdentityChunk(
                                uri = uri,
                                volumeName = volumeName,
                                volumeVersion = startVersion,
                                queryArgs = queryArgs,
                                maxRows = effectivePageSize,
                            )
                        } catch (_: DeviceMediaException.VolumeOffline) {
                            return@withLock IdentitySweepOutcome.VolumeOffline(volumeName)
                        } catch (error: DeviceMediaException.PermissionDenied) {
                            return@withLock IdentitySweepOutcome.AccessLost(error.permissions)
                        }

                    if (chunk.isEmpty()) break
                    val midState = permissions.currentReadState()
                    if (!midState.permissions.hasFullAccessFor(filter)) {
                        return@withLock IdentitySweepOutcome.AccessLost(midState.permissions)
                    }
                    if (midState.visibilityRevision != startState.visibilityRevision) {
                        return@withLock IdentitySweepOutcome.RequiresFullRescan(
                            VolumeResetReason.VISIBILITY_CHANGED_MID_SCAN
                        )
                    }
                    val nextLastId = chunk.last().mediaStoreId
                    if (nextLastId <= lastId) {
                        throw DeviceMediaException.OsError(
                            "MediaStore identity sweep failed to advance _ID on $volumeName " +
                                "(previous=$lastId, next=$nextLastId)"
                        )
                    }
                    lastId = nextLastId
                    totalLive += chunk.size
                    onChunk(chunk)
                }

                val endState = permissions.currentReadState()
                val endPermissions = endState.permissions
                if (!endPermissions.hasFullAccessFor(filter)) {
                    return@withLock IdentitySweepOutcome.AccessLost(endPermissions)
                }
                if (endState.visibilityRevision != startState.visibilityRevision) {
                    return@withLock IdentitySweepOutcome.RequiresFullRescan(
                        VolumeResetReason.VISIBILITY_CHANGED_MID_SCAN
                    )
                }
                if (volumeName !in reader.mountedVolumes()) {
                    return@withLock IdentitySweepOutcome.VolumeOffline(volumeName)
                }
                val endVersion = reader.mediaStoreVersion(volumeName)
                if (endVersion == null) {
                    return@withLock IdentitySweepOutcome.RequiresFullRescan(
                        VolumeResetReason.MEDIA_STORE_VERSION_UNAVAILABLE
                    )
                }
                if (endVersion != startVersion) {
                    return@withLock IdentitySweepOutcome.RequiresFullRescan(
                        VolumeResetReason.MEDIA_STORE_CHANGED_MID_SCAN
                    )
                }

                IdentitySweepOutcome.Completed(
                    volumeName = volumeName,
                    mediaStoreVersion = endVersion,
                    liveIdentityCount = totalLive,
                )
            }
        }

    private suspend fun queryIdentityChunk(
        uri: android.net.Uri,
        volumeName: String,
        volumeVersion: String,
        queryArgs: Bundle,
        maxRows: Int,
    ): List<DeviceAssetIdentity> = withCancellationWatcher { signal, finishWatching ->
        val items =
            queryIdentityChunkSync(
                uri = uri,
                volumeName = volumeName,
                volumeVersion = volumeVersion,
                queryArgs = queryArgs,
                maxRows = maxRows,
                cancellationSignal = signal,
            )
        finishWatching()
        if (signal.isCanceled) {
            throw CancellationException("MediaStore identity sweep cancelled")
        }
        items
    }

    private fun queryIdentityChunkSync(
        uri: android.net.Uri,
        volumeName: String,
        volumeVersion: String,
        queryArgs: Bundle,
        maxRows: Int,
        cancellationSignal: CancellationSignal?,
    ): List<DeviceAssetIdentity> {
        val cursor =
            try {
                contentResolver.query(uri, IDENTITY_PROJECTION, queryArgs, cancellationSignal)
            } catch (error: Exception) {
                throw reader.mapProviderFailure(volumeName, error)
            }
        if (cursor == null) {
            throw reader.classifyNullCursor(volumeName)
        }
        try {
            val idCol = cursor.getColumnIndexOrThrow(MediaStore.Files.FileColumns._ID)
            val genCol = cursor.getColumnIndexOrThrow(MediaStore.MediaColumns.GENERATION_ADDED)
            val items =
                ArrayList<DeviceAssetIdentity>(minOf(maxRows, cursor.count.coerceAtLeast(0)))
            while (cursor.moveToNext()) {
                if (cancellationSignal?.isCanceled == true) {
                    throw CancellationException("MediaStore identity sweep cancelled")
                }
                if (items.size >= maxRows) break
                items.add(
                    DeviceAssetIdentity(
                        volumeName = volumeName,
                        mediaStoreId = cursor.getLong(idCol),
                        generationAdded = cursor.getLong(genCol),
                        mediaStoreVersion = volumeVersion,
                    )
                )
            }
            return items
        } catch (error: Exception) {
            throw reader.mapProviderFailure(volumeName, error)
        } finally {
            cursor.close()
        }
    }

    public companion object {
        public const val DEFAULT_PAGE_SIZE: Int = 500
        public const val IDENTITY_SWEEP_PAGE_SIZE: Int = 2_000

        private val IDENTITY_PROJECTION: Array<String> =
            arrayOf(
                MediaStore.Files.FileColumns._ID,
                MediaStore.MediaColumns.GENERATION_ADDED,
            )
    }
}
