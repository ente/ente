package io.ente.photos.lab

import io.ente.devicemedia.AndroidVolumeCheckpoint
import io.ente.devicemedia.DeviceAlbum
import io.ente.devicemedia.DeviceAsset
import io.ente.devicemedia.DeviceAssetStatus
import io.ente.devicemedia.DeviceMediaException
import io.ente.devicemedia.DeviceMediaLibrary
import io.ente.devicemedia.DeviceMediaType
import io.ente.devicemedia.IdentitySweepOutcome
import io.ente.devicemedia.MediaFilter
import io.ente.devicemedia.VolumeFullScanOutcome
import io.ente.devicemedia.VolumeIncrementalOutcome
import io.ente.devicemedia.VolumeResetReason
import io.ente.devicemedia.VolumeSyncStatus
import io.ente.devicemedia.VolumeUnseenPolicy
import io.ente.localmedia.bindings.AndroidIdentity
import io.ente.localmedia.bindings.AndroidLiveIdentity
import io.ente.localmedia.bindings.AssetAvailability
import io.ente.localmedia.bindings.AssetLocator
import io.ente.localmedia.bindings.LocalStoreException
import io.ente.localmedia.bindings.MediaType
import io.ente.localmedia.bindings.PlaybackStyle
import io.ente.localmedia.bindings.RustLocalGalleryStore
import io.ente.localmedia.bindings.ScanCompletionOutcome
import io.ente.localmedia.bindings.ScanKind
import io.ente.localmedia.bindings.ScanTicket
import io.ente.localmedia.bindings.ScannedAlbum
import io.ente.localmedia.bindings.ScannedAsset
import io.ente.localmedia.bindings.SourceKind
import io.ente.localmedia.bindings.UnseenPolicy
import java.util.UUID
import kotlin.math.roundToInt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

internal data class AndroidSyncMetrics(
    val volumesScanned: Int,
    val assetsUpserted: Int,
    val hardDeleted: Long,
    val elapsedMs: Long,
    val hasPartialFailure: Boolean = false,
)

internal class AndroidLocalGallerySync(
    private val store: RustLocalGalleryStore,
    private val library: DeviceMediaLibrary,
    private val filter: MediaFilter = MediaFilter(),
    private val onVisibilityInvalidated: suspend () -> Unit = {},
) {
    private val syncLock = Mutex()
    @Volatile
    var storeVersion = 0L
        private set

    private suspend fun invalidateVisibility() {
        storeVersion++
        library.clearCaches()
        onVisibilityInvalidated()
    }

    suspend fun notifyPermissionNarrowedOrRevoked() = syncLock.withLock {
        withContext(Dispatchers.IO) { quarantineScopes() }
    }

    private suspend fun quarantineScopes() {
        val nowUs = nowEpochMicros()
        for (scope in store.listScopes()) {
            if (scope.sourceKind == SourceKind.MEDIA_STORE) {
                store.notifyPermissionNarrowed(scope.scopeKey, SourceKind.MEDIA_STORE, nowUs)
            }
        }
        invalidateVisibility()
    }

    suspend fun syncAllVolumes(
        forceFull: Boolean = false,
        runIdentitySweep: Boolean = true,
        onScanned: (Int) -> Unit = {},
    ): AndroidSyncMetrics = syncLock.withLock {
        withContext(Dispatchers.IO) {
            val startedAt = System.nanoTime()
            library.staging.reclaimPriorRunsOnce()

            if (!library.permissions.currentState().permissions.hasAnyReadAccess) {
                quarantineScopes()
                return@withContext AndroidSyncMetrics(0, 0, 0L, elapsedMs(startedAt))
            }

            val scopes =
                store
                    .listScopes()
                    .filter { it.sourceKind == SourceKind.MEDIA_STORE }
                    .associateBy { it.scopeKey }
            val checkpoints = scopes.mapValues { (_, scope) ->
                val checkpoint =
                    try {
                        scope.checkpointBlob?.let { AndroidVolumeCheckpoint.decodeFromBytes(it) }
                    } catch (_: DeviceMediaException.InvalidCheckpoint) {
                        null
                    }
                checkpoint?.takeIf {
                    it.volumeName == scope.scopeKey &&
                        it.mediaStoreVersion == scope.mediaStoreVersion
                }
            }
            val inspections = library.scanner.inspectVolumes(checkpoints, filter)
            var volumesScanned = 0
            var assetsUpserted = 0
            var hardDeleted = 0L
            var hasPartialFailure = false
            var scannedTotal = 0
            val onBatch = { count: Int ->
                scannedTotal += count
                onScanned(scannedTotal)
            }
            try {
                for (inspection in inspections) {
                    val volume = inspection.volumeName
                    if (inspection.status == VolumeSyncStatus.OFFLINE) {
                        val scope = scopes.getValue(volume)
                        val version = scope.mediaStoreVersion
                        if (
                            version != null &&
                                (scope.checkpointBlob != null || scope.activeScanId != null)
                        ) {
                            completeOffline(beginScan(volume, ScanKind.FULL, version))
                        }
                        continue
                    }
                    try {
                        if (!forceFull && inspection.status == VolumeSyncStatus.MOUNTED_READY) {
                            val checkpoint = checkNotNull(checkpoints[volume])
                            val result = runIncrementalVolume(volume, checkpoint, runIdentitySweep)
                            if (result != null) {
                                volumesScanned++
                                assetsUpserted += result.changed
                                hardDeleted += result.deleted
                                continue
                            }
                            val full =
                                runFullVolume(
                                    volume,
                                    library.reader.mediaStoreVersion(volume),
                                    onBatch,
                                )
                            assetsUpserted += full.scanned
                            hardDeleted += full.unseenMarked
                        } else {
                            val full =
                                runFullVolume(
                                    volume,
                                    inspection.currentMediaStoreVersion,
                                    onBatch,
                                )
                            assetsUpserted += full.scanned
                            hardDeleted += full.unseenMarked
                        }
                        volumesScanned++
                    } catch (_: VolumeVersionUnavailableException) {
                        hasPartialFailure = true
                    }
                }
            } catch (error: LocalStoreException.StaleScan) {
                invalidateVisibility()
                throw error
            }

            AndroidSyncMetrics(
                volumesScanned,
                assetsUpserted,
                hardDeleted,
                elapsedMs(startedAt),
                hasPartialFailure,
            )
        }
    }

    private data class IncrementalResult(val changed: Int, val deleted: Long = 0)

    private data class FullVolumeResult(val scanned: Int, val unseenMarked: Long = 0L)

    private class VolumeVersionUnavailableException : Exception()

    private fun beginScan(volume: String, kind: ScanKind, version: String): ScanTicket =
        store.beginScan(
            scopeKey = volume,
            sourceKind = SourceKind.MEDIA_STORE,
            scanId = UUID.randomUUID().toString(),
            kind = kind,
            mediaStoreVersion = version,
            nowUs = nowEpochMicros(),
        )

    private suspend fun invalidateScan(ticket: ScanTicket, outcome: ScanCompletionOutcome) {
        if (store.completeScan(ticket, outcome).evictPreviews) invalidateVisibility()
    }

    private suspend fun resetScan(ticket: ScanTicket, reason: VolumeResetReason) {
        invalidateScan(ticket, resetCompletionOutcome(reason))
        if (reason == VolumeResetReason.MEDIA_STORE_VERSION_UNAVAILABLE) {
            throw VolumeVersionUnavailableException()
        }
    }

    private suspend fun runIncrementalVolume(
        volumeName: String,
        checkpoint: AndroidVolumeCheckpoint,
        sweep: Boolean,
    ): IncrementalResult? {
        val ticket = beginScan(volumeName, ScanKind.INCREMENTAL, checkpoint.mediaStoreVersion)
        val outcome =
            library.scanner.scanVolumeIncremental(checkpoint = checkpoint, filter = filter) { batch
                ->
                store.applyAssetBatch(ticket, batch.assets.map { it.toLocalScannedAsset() })
                storeVersion++
            }
        return when (outcome) {
            is VolumeIncrementalOutcome.Applied -> {
                val next = outcome.checkpoint
                store.completeScan(
                    ticket,
                    ScanCompletionOutcome.IncrementalApplied(
                        checkpointBlob = next.encodeToBytes(),
                        mediaStoreVersion = next.mediaStoreVersion,
                        completedAtUs = nowEpochMicros(),
                    ),
                )
                if (outcome.changedAssetCount > 0) storeVersion++
                val deleted = if (sweep) runIdentitySweep(volumeName, next) ?: return null else 0L
                IncrementalResult(outcome.changedAssetCount, deleted)
            }
            is VolumeIncrementalOutcome.RequiresFullRescan -> {
                resetScan(ticket, outcome.reason)
                null
            }
            is VolumeIncrementalOutcome.VolumeOffline -> {
                completeOffline(ticket)
                IncrementalResult(0)
            }
            is VolumeIncrementalOutcome.AccessLost -> {
                invalidateScan(ticket, ScanCompletionOutcome.AccessLost(nowEpochMicros()))
                IncrementalResult(0)
            }
        }
    }

    private suspend fun runFullVolume(
        volumeName: String,
        mediaStoreVersion: String?,
        onBatch: (Int) -> Unit,
    ): FullVolumeResult {
        if (mediaStoreVersion == null) {
            store.notifyPermissionNarrowed(volumeName, SourceKind.MEDIA_STORE, nowEpochMicros())
            invalidateVisibility()
            throw VolumeVersionUnavailableException()
        }
        val first = scanFullVolumeOnce(volumeName, mediaStoreVersion, onBatch)
        if (first != null) return first

        currentCoroutineContext().ensureActive()
        val latest =
            library.reader.mediaStoreVersion(volumeName)
                ?: throw VolumeVersionUnavailableException()
        return scanFullVolumeOnce(volumeName, latest, onBatch)
            ?: throw VolumeVersionUnavailableException()
    }

    private suspend fun scanFullVolumeOnce(
        volumeName: String,
        mediaStoreVersion: String,
        onBatch: (Int) -> Unit,
    ): FullVolumeResult? {
        val ticket = beginScan(volumeName, ScanKind.FULL, mediaStoreVersion)
        if (ticket.mediaStoreVersionChanged) invalidateVisibility()
        val outcome =
            library.scanner.scanVolumeFull(
                volumeName = volumeName,
                filter = filter,
                expectedMediaStoreVersion = mediaStoreVersion,
            ) { batch ->
                store.applyAssetBatch(ticket, batch.assets.map { it.toLocalScannedAsset() })
                storeVersion++
                onBatch(batch.assets.size)
            }
        when (outcome) {
            is VolumeFullScanOutcome.Completed -> {
                val policy =
                    when (outcome.unseenPolicy) {
                        VolumeUnseenPolicy.MARK_ABSENT_FROM_INDEX ->
                            UnseenPolicy.MARK_DELETED_OR_HIDDEN
                        VolumeUnseenPolicy.MARK_ACCESS_LOST -> UnseenPolicy.MARK_ACCESS_LOST
                    }
                val report =
                    store.completeScan(
                        ticket,
                        ScanCompletionOutcome.FullCompleted(
                            checkpointBlob = outcome.checkpoint.encodeToBytes(),
                            unseenPolicy = policy,
                            mediaStoreVersion = outcome.checkpoint.mediaStoreVersion,
                            androidAlbums = outcome.albums.map { it.toLocalScannedAlbum() },
                            completedAtUs = nowEpochMicros(),
                        ),
                    )
                if (outcome.scannedAssetCount > 0 || report.unseenMarked > 0uL) storeVersion++
                return FullVolumeResult(outcome.scannedAssetCount, report.unseenMarked.toLong())
            }
            is VolumeFullScanOutcome.AccessLost ->
                invalidateScan(ticket, ScanCompletionOutcome.AccessLost(nowEpochMicros()))
            is VolumeFullScanOutcome.VolumeOffline -> completeOffline(ticket)
            is VolumeFullScanOutcome.Invalidated -> {
                resetScan(ticket, outcome.reason)
                if (
                    outcome.reason == VolumeResetReason.MEDIA_STORE_VERSION_CHANGED ||
                        outcome.reason == VolumeResetReason.MEDIA_STORE_CHANGED_MID_SCAN
                ) {
                    return null
                }
            }
        }
        return FullVolumeResult(0)
    }

    private suspend fun runIdentitySweep(
        volumeName: String,
        checkpoint: AndroidVolumeCheckpoint,
    ): Long? {
        val ticket = beginScan(volumeName, ScanKind.IDENTITY_SWEEP, checkpoint.mediaStoreVersion)
        var minIdExclusive = 0L
        val outcome =
            library.scanner.streamLiveIdentities(
                volumeName = volumeName,
                expectedMediaStoreVersion = checkpoint.mediaStoreVersion,
                filter = checkpoint.filter,
            ) { chunk ->
                val maxId = chunk.last().mediaStoreId
                val live = chunk.map {
                    AndroidLiveIdentity(
                        mediaStoreId = it.mediaStoreId,
                        generationAdded = it.generationAdded,
                    )
                }
                store.applyAndroidIdentitySweepPage(ticket, minIdExclusive, maxId, live)
                minIdExclusive = maxId
            }
        when (outcome) {
            is IdentitySweepOutcome.Completed -> {
                store.applyAndroidIdentitySweepPage(ticket, minIdExclusive, null, emptyList())
                val report =
                    store.completeScan(
                        ticket,
                        ScanCompletionOutcome.IncrementalApplied(
                            checkpointBlob = checkpoint.encodeToBytes(),
                            mediaStoreVersion = outcome.mediaStoreVersion,
                            completedAtUs = nowEpochMicros(),
                        ),
                    )
                if (report.unseenMarked > 0uL) storeVersion++
                return report.unseenMarked.toLong()
            }
            is IdentitySweepOutcome.RequiresFullRescan -> {
                resetScan(ticket, outcome.reason)
                return null
            }
            is IdentitySweepOutcome.VolumeOffline -> completeOffline(ticket)
            is IdentitySweepOutcome.AccessLost ->
                invalidateScan(ticket, ScanCompletionOutcome.AccessLost(nowEpochMicros()))
        }
        return 0
    }

    private suspend fun completeOffline(ticket: ScanTicket) {
        invalidateScan(
            ticket,
            ScanCompletionOutcome.InvalidatedTransient(
                volumeOffline = true,
                completedAtUs = nowEpochMicros(),
            ),
        )
    }

    private fun resetCompletionOutcome(reason: VolumeResetReason): ScanCompletionOutcome =
        when (reason) {
            VolumeResetReason.PERMISSION_SCOPE_CHANGED,
            VolumeResetReason.PARTIAL_ACCESS_REQUIRES_FULL_RECONCILIATION,
            VolumeResetReason.VISIBILITY_CHANGED_MID_SCAN,
            VolumeResetReason.MEDIA_STORE_VERSION_CHANGED,
            VolumeResetReason.MEDIA_STORE_VERSION_UNAVAILABLE,
            VolumeResetReason.MEDIA_STORE_CHANGED_MID_SCAN ->
                ScanCompletionOutcome.InvalidatedPermissionOrVisibility(
                    completedAtUs = nowEpochMicros()
                )
            VolumeResetReason.VOLUME_NEW_OR_REMOUNTED,
            VolumeResetReason.FILTER_SCOPE_CHANGED,
            VolumeResetReason.VOLUME_UNMOUNTED_MID_SCAN ->
                ScanCompletionOutcome.InvalidatedTransient(
                    volumeOffline = reason == VolumeResetReason.VOLUME_UNMOUNTED_MID_SCAN,
                    completedAtUs = nowEpochMicros(),
                )
        }
}

private fun nowEpochMicros(): Long = System.currentTimeMillis() * 1_000L

private fun elapsedMs(startedNanos: Long): Long = (System.nanoTime() - startedNanos) / 1_000_000L

private fun DeviceAsset.toLocalScannedAsset(): ScannedAsset {
    val captureUs = dateTakenMillis?.takeIf { it > 0L }?.times(1_000L)
    val modifiedUs = dateModifiedSeconds?.takeIf { it > 0L }?.times(1_000_000L)
    val addedUs = dateAddedSeconds?.takeIf { it > 0L }?.times(1_000_000L)

    val mappedAvailability =
        when (status) {
            DeviceAssetStatus.AVAILABLE -> AssetAvailability.AVAILABLE
            DeviceAssetStatus.TRASHED -> AssetAvailability.TRASHED_ON_DEVICE
            DeviceAssetStatus.PENDING -> AssetAvailability.PENDING_ON_DEVICE
            DeviceAssetStatus.UNKNOWN -> AssetAvailability.PENDING_ON_DEVICE
        }

    val mappedMediaType =
        when (mediaType) {
            DeviceMediaType.IMAGE -> MediaType.IMAGE
            DeviceMediaType.VIDEO -> MediaType.VIDEO
        }

    val captureFpsMilli =
        captureFrameRate?.takeIf { it.isFinite() && it > 0f }?.let { (it * 1_000f).roundToInt() }

    return ScannedAsset(
        locator =
            AssetLocator.MediaStore(
                identity =
                    AndroidIdentity(
                        volumeName = identity.volumeName,
                        mediaStoreId = identity.mediaStoreId,
                        generationAdded = identity.generationAdded,
                    )
            ),
        mediaType = mappedMediaType,
        subtypesMask = 0L,
        playbackStyle = PlaybackStyle.UNKNOWN,
        sourceType = 0L,
        isIcloudShared = false,
        isHidden = false,
        isFavorite = isFavorite,
        isDrm = isDrm,
        captureTimeUs = captureUs,
        modifiedAtUs = modifiedUs,
        addedAtUs = addedUs,
        pixelW = width?.takeIf { it > 0 },
        pixelH = height?.takeIf { it > 0 },
        orientation = orientationDegrees,
        durationMs = durationMillis?.takeIf { it > 0L },
        captureFpsMilli = captureFpsMilli,
        relativePath = relativePath,
        mimeType = mimeType,
        documentId = documentId,
        originalDocumentId = originalDocumentId,
        instanceId = instanceId,
        revisionStamp = null,
        generationModified = generationModified,
        burstId = null,
        representsBurst = false,
        hasAdjustments = false,
        displayName = displayName,
        sizeBytes = sizeBytes,
        cloudId = null,
        availability = mappedAvailability,
    )
}

private fun DeviceAlbum.toLocalScannedAlbum(): ScannedAlbum =
    ScannedAlbum(
        albumKey = stableKey,
        sourceKind = SourceKind.MEDIA_STORE,
        title = displayName,
        albumKind = "folder",
        relativePath = relativePath,
        bucketId = bucketId,
        isCloudShared = false,
    )
