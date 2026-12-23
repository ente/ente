package io.ente.devicemedia

import android.content.ContentResolver
import android.content.Context
import android.content.res.AssetFileDescriptor
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.CancellationSignal
import android.os.OperationCanceledException
import android.os.ParcelFileDescriptor
import android.provider.MediaStore
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import java.io.File
import java.io.FileDescriptor
import java.io.FileNotFoundException
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicLong
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.withContext

public data class MediaReadOptions(
    public val scope: AccessScopeId = AccessScopeId.LOGGED_OUT,
    public val workload: MediaWorkload = MediaWorkload.INTERACTIVE,
    public val requireUnredactedLocation: Boolean = true,
    public val requireOriginalFormat: Boolean = true,
    public val allowTrashed: Boolean = false,
    public val requireSeekableWholeFile: Boolean = true,
) {
    public companion object {
        public fun forBackup(
            scope: AccessScopeId = AccessScopeId.LOGGED_OUT,
            includeUnredactedLocation: Boolean = false,
            allowTrashed: Boolean = false,
            requireSeekableWholeFile: Boolean = true,
        ): MediaReadOptions =
            MediaReadOptions(
                scope = scope,
                workload = MediaWorkload.BACKGROUND_UPLOAD,
                requireUnredactedLocation = includeUnredactedLocation,
                requireOriginalFormat = true,
                allowTrashed = allowTrashed,
                requireSeekableWholeFile = requireSeekableWholeFile,
            )
    }
}

public data class OpenedMediaDescriptor(
    public val asset: DeviceAsset,
    public val descriptor: ParcelFileDescriptor,
    public val lengthBytes: Long,
    public val locationAccess: LocationAccessState,
    public val originalFormatState: OriginalFormatState,
    public val wasSpooledToStaging: Boolean,
)

public class MediaAcquisition(
    context: Context,
    private val staging: StagingArea,
    private val reader: MediaLibraryReader,
    private val permissions: MediaPermissionManager,
    private val ioDispatcher: CoroutineDispatcher = Dispatchers.IO,
    maxConcurrentInteractive: Int = 3,
    maxConcurrentBackground: Int = 2,
    maxConcurrentAI: Int = 1,
) {
    private val appContext: Context = context.applicationContext
    private val contentResolver: ContentResolver = appContext.contentResolver
    private val externalReader = ExternalMediaReader(appContext, staging, ioDispatcher)
    private val interactiveGate = Semaphore(permits = maxConcurrentInteractive.coerceAtLeast(1))
    private val backgroundGate = Semaphore(permits = maxConcurrentBackground.coerceAtLeast(1))
    private val aiGate = Semaphore(permits = maxConcurrentAI.coerceAtLeast(1))

    private val backgroundEpoch = AtomicLong(0L)
    private val scopeEpochs = ConcurrentHashMap<AccessScopeId, AtomicLong>()
    private val activeDirectDescriptors = ConcurrentHashMap<String, ActiveDirectDescriptor>()

    public fun retireScope(scope: AccessScopeId) {
        scopeEpochCounter(scope).incrementAndGet()
        cancelDirectDescriptors(
            predicate = { it.scope == scope },
            reason = DeviceMediaException.ScopeRetired(),
        )
    }

    /** Cancels all background/AI opens on this instance. Cancel its coroutine to stop one job. */
    public fun cancelBackgroundWork() {
        backgroundEpoch.incrementAndGet()
        cancelDirectDescriptors(
            predicate = { it.workload != MediaWorkload.INTERACTIVE },
            reason = DeviceMediaException.BackgroundExpired(),
        )
    }

    /** The borrowed descriptor closes when [block] returns. Do not retain it past [block]. */
    public suspend fun <T> withOwnedFileDescriptor(
        identity: DeviceAssetIdentity,
        options: MediaReadOptions = MediaReadOptions(),
        block: suspend (OpenedMediaDescriptor) -> T,
    ): T =
        withContext(ioDispatcher) {
            val admissionScopeEpoch = currentScopeEpoch(options.scope)
            val admissionBackgroundEpoch = backgroundEpoch.get()
            val opId = UUID.randomUUID().toString()
            val tracker = ActiveDirectDescriptor(scope = options.scope, workload = options.workload)
            activeDirectDescriptors[opId] = tracker
            try {
                ensureAdmissionValid(
                    scope = options.scope,
                    workload = options.workload,
                    admissionScopeEpoch = admissionScopeEpoch,
                    admissionBackgroundEpoch = admissionBackgroundEpoch,
                )
                val gate = gateFor(options.workload)
                gate.acquire()
                var permitHeld = true
                try {
                    tracker.throwIfExternallyCancelled()
                    ensureAdmissionValid(
                        scope = options.scope,
                        workload = options.workload,
                        admissionScopeEpoch = admissionScopeEpoch,
                        admissionBackgroundEpoch = admissionBackgroundEpoch,
                    )
                    val startState = permissions.currentReadState()
                    val asset = resolveVerifiedAsset(identity, options, startState.permissions)
                    tracker.throwIfExternallyCancelled()
                    ensureAdmissionValid(
                        scope = options.scope,
                        workload = options.workload,
                        admissionScopeEpoch = admissionScopeEpoch,
                        admissionBackgroundEpoch = admissionBackgroundEpoch,
                    )
                    val openUri = prepareUri(asset.contentUri, options)
                    val locationAccess =
                        when {
                            options.requireUnredactedLocation ->
                                LocationAccessState.REQUIRED_ORIGINAL
                            startState.permissions.hasMediaLocation ->
                                LocationAccessState.PERMISSION_GRANTED_DEFAULT
                            else -> LocationAccessState.PERMISSION_NOT_GRANTED
                        }
                    val formatState = resolvedFormatState(options)

                    withCancellationWatcher { signal, finishWatching ->
                        tracker.attachSignal(signal)
                        val afd =
                            try {
                                try {
                                    tracker.throwIfExternallyCancelled()
                                    openMediaStoreAssetFdSync(
                                        identity,
                                        openUri,
                                        options,
                                        signal,
                                        tracker,
                                    )
                                } finally {
                                    finishWatching()
                                    tracker.detachSignal(signal)
                                }
                            } catch (error: FileNotFoundException) {
                                throw classifyOpenFileNotFound(asset, options, error)
                            }
                        try {
                            if (signal.isCanceled) {
                                tracker.throwIfExternallyCancelled()
                                throw CancellationException("Asset open cancelled")
                            }
                            tracker.throwIfExternallyCancelled()
                            ensureAdmissionValid(
                                scope = options.scope,
                                workload = options.workload,
                                admissionScopeEpoch = admissionScopeEpoch,
                                admissionBackgroundEpoch = admissionBackgroundEpoch,
                            )
                            val classification = classifyAssetDescriptor(afd)
                            if (classification.isWholeSeekableFile) {
                                val pfd = afd.parcelFileDescriptor
                                val length = pfd.statSize
                                if (length <= 0L) {
                                    throw DeviceMediaException.EmptyMedia(identity.stableKey)
                                }
                                val preStat = captureRegularFileStat(pfd.fileDescriptor)
                                verifyLiveAssetAfterRead(asset = asset, options = options)
                                tracker.throwIfExternallyCancelled()
                                ensureAdmissionValid(
                                    scope = options.scope,
                                    workload = options.workload,
                                    admissionScopeEpoch = admissionScopeEpoch,
                                    admissionBackgroundEpoch = admissionBackgroundEpoch,
                                )
                                // Release gate before block so we do not cap caller concurrency.
                                gate.release()
                                permitHeld = false
                                val result =
                                    block(
                                        OpenedMediaDescriptor(
                                            asset = asset,
                                            descriptor = pfd,
                                            lengthBytes = length,
                                            locationAccess = locationAccess,
                                            originalFormatState = formatState,
                                            wasSpooledToStaging = false,
                                        )
                                    )
                                verifyPostBlockConsistency(
                                    fd = pfd.fileDescriptor,
                                    preStat = preStat,
                                    asset = asset,
                                    options = options,
                                )
                                tracker.throwIfExternallyCancelled()
                                ensureAdmissionValid(
                                    scope = options.scope,
                                    workload = options.workload,
                                    admissionScopeEpoch = admissionScopeEpoch,
                                    admissionBackgroundEpoch = admissionBackgroundEpoch,
                                )
                                return@withCancellationWatcher result
                            }

                            if (
                                !options.requireSeekableWholeFile &&
                                    !classification.hasExactSubrange
                            ) {
                                val pfd = afd.parcelFileDescriptor
                                val preStat = captureRegularFileStat(pfd.fileDescriptor)
                                verifyLiveAssetAfterRead(asset = asset, options = options)
                                tracker.throwIfExternallyCancelled()
                                ensureAdmissionValid(
                                    scope = options.scope,
                                    workload = options.workload,
                                    admissionScopeEpoch = admissionScopeEpoch,
                                    admissionBackgroundEpoch = admissionBackgroundEpoch,
                                )
                                gate.release()
                                permitHeld = false
                                val result =
                                    block(
                                        OpenedMediaDescriptor(
                                            asset = asset,
                                            descriptor = pfd,
                                            lengthBytes = afd.declaredLength,
                                            locationAccess = locationAccess,
                                            originalFormatState = formatState,
                                            wasSpooledToStaging = false,
                                        )
                                    )
                                verifyPostBlockConsistency(
                                    fd = pfd.fileDescriptor,
                                    preStat = preStat,
                                    asset = asset,
                                    options = options,
                                )
                                tracker.throwIfExternallyCancelled()
                                ensureAdmissionValid(
                                    scope = options.scope,
                                    workload = options.workload,
                                    admissionScopeEpoch = admissionScopeEpoch,
                                    admissionBackgroundEpoch = admissionBackgroundEpoch,
                                )
                                return@withCancellationWatcher result
                            }

                            val exportId = UUID.randomUUID().toString()
                            val exportDir = staging.allocateExportDirectorySync(exportId)
                            try {
                                val preStat = captureRegularFileStat(afd.fileDescriptor)
                                val spooled =
                                    spoolAssetFdToDirectory(
                                        exportDir = exportDir,
                                        asset = asset,
                                        afd = afd,
                                        classification = classification,
                                        preStat = preStat,
                                        externalCancelCheck = {
                                            tracker.throwIfExternallyCancelled()
                                            ensureAdmissionValid(
                                                scope = options.scope,
                                                workload = options.workload,
                                                admissionScopeEpoch = admissionScopeEpoch,
                                                admissionBackgroundEpoch = admissionBackgroundEpoch,
                                            )
                                        },
                                    )
                                verifyLiveAssetAfterRead(asset = asset, options = options)
                                tracker.throwIfExternallyCancelled()
                                ensureAdmissionValid(
                                    scope = options.scope,
                                    workload = options.workload,
                                    admissionScopeEpoch = admissionScopeEpoch,
                                    admissionBackgroundEpoch = admissionBackgroundEpoch,
                                )
                                gate.release()
                                permitHeld = false
                                val stagedPfd =
                                    ParcelFileDescriptor.open(
                                        spooled.file,
                                        ParcelFileDescriptor.MODE_READ_ONLY,
                                    )
                                val result =
                                    try {
                                        block(
                                            OpenedMediaDescriptor(
                                                asset = asset,
                                                descriptor = stagedPfd,
                                                lengthBytes = spooled.byteCount,
                                                locationAccess = locationAccess,
                                                originalFormatState = formatState,
                                                wasSpooledToStaging = true,
                                            )
                                        )
                                    } finally {
                                        stagedPfd.close()
                                    }
                                verifyLiveAssetAfterRead(asset = asset, options = options)
                                tracker.throwIfExternallyCancelled()
                                ensureAdmissionValid(
                                    scope = options.scope,
                                    workload = options.workload,
                                    admissionScopeEpoch = admissionScopeEpoch,
                                    admissionBackgroundEpoch = admissionBackgroundEpoch,
                                )
                                return@withCancellationWatcher result
                            } finally {
                                staging.removeExportDirectorySync(exportDir)
                            }
                        } finally {
                            afd.close()
                        }
                    }
                } finally {
                    if (permitHeld) {
                        gate.release()
                    }
                }
            } finally {
                removeDirectDescriptor(opId)
            }
        }

    public suspend fun <T> withExternalUriDescriptor(
        uri: Uri,
        requireSeekableWholeFile: Boolean = false,
        block: suspend (OpenedExternalDescriptor) -> T,
    ): T =
        externalReader.withExternalUriDescriptor(
            uri = uri,
            requireSeekableWholeFile = requireSeekableWholeFile,
            block = block,
        )

    private fun cancelDirectDescriptors(
        predicate: (ActiveDirectDescriptor) -> Boolean,
        reason: DeviceMediaException,
    ) {
        for (descriptor in activeDirectDescriptors.values) {
            if (predicate(descriptor)) {
                descriptor.cancelExternally(reason)
            }
        }
    }

    private fun removeDirectDescriptor(opId: String) {
        activeDirectDescriptors.remove(opId)
    }

    private suspend fun spoolAssetFdToDirectory(
        exportDir: File,
        asset: DeviceAsset,
        afd: AssetFileDescriptor,
        classification: DescriptorClassification,
        preStat: FileStatStamp?,
        externalCancelCheck: (() -> Unit)?,
    ): SpooledFile {
        val ext = StagingArea.boundedExtension(asset.displayName)
        val targetFile = File(exportDir, if (ext.isEmpty()) "media" else "media.$ext")
        val copied =
            afd.createInputStream().use { input ->
                val written =
                    copyBoundedStreamToFile(
                        staging = staging,
                        inputStream = input,
                        targetFile = targetFile,
                        expectedExactLength = classification.expectedSpoolLength,
                        externalCancelCheck = externalCancelCheck,
                    )
                // Stat before use closes input (AutoCloseInputStream closes afd's underlying PFD).
                verifyRegularFileUnchanged(
                    fd = afd.fileDescriptor,
                    preStat = preStat,
                    identity = asset.identity,
                )
                written
            }
        targetFile.setReadOnly()
        return SpooledFile(file = targetFile, byteCount = copied)
    }

    private fun openMediaStoreAssetFdSync(
        identity: DeviceAssetIdentity,
        openUri: Uri,
        options: MediaReadOptions,
        signal: CancellationSignal,
        tracker: ActiveDirectDescriptor?,
    ): AssetFileDescriptor {
        val useTypedOriginal =
            options.requireOriginalFormat && Build.VERSION.SDK_INT >= Build.VERSION_CODES.S
        val afd =
            try {
                if (useTypedOriginal) {
                    val opts =
                        Bundle().apply {
                            putBoolean(MediaStore.EXTRA_ACCEPT_ORIGINAL_MEDIA_FORMAT, true)
                        }
                    contentResolver.openTypedAssetFileDescriptor(openUri, "*/*", opts, signal)
                } else {
                    contentResolver.openAssetFileDescriptor(openUri, "r", signal)
                }
            } catch (error: OperationCanceledException) {
                tracker?.throwIfExternallyCancelled()
                throw CancellationException("Asset open cancelled", error)
            } catch (error: FileNotFoundException) {
                throw error
            } catch (error: UnsupportedOperationException) {
                if (
                    options.requireUnredactedLocation &&
                        !permissions.currentReadState().permissions.hasMediaLocation
                ) {
                    throw DeviceMediaException.WaitingMediaLocationPermission(error)
                }
                if (useTypedOriginal) {
                    throw DeviceMediaException.OriginalFormatUnavailable(identity, error)
                }
                throw mapOpenException(identity, error)
            } catch (error: Exception) {
                throw mapOpenException(identity, error)
            }
        if (afd == null) {
            throw DeviceMediaException.NotVisible(identity)
        }
        return afd
    }

    private fun resolvedFormatState(options: MediaReadOptions): OriginalFormatState =
        when {
            !options.requireOriginalFormat -> OriginalFormatState.NOT_REQUESTED
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.S ->
                OriginalFormatState.REQUESTED_ORIGINAL_FORMAT

            else -> OriginalFormatState.PROVIDER_DIRECT_PRE_API_31
        }

    private fun scopeEpochCounter(scope: AccessScopeId): AtomicLong =
        scopeEpochs.computeIfAbsent(scope) { AtomicLong(0L) }

    private fun currentScopeEpoch(scope: AccessScopeId): Long = scopeEpochs[scope]?.get() ?: 0L

    private fun ensureAdmissionValid(
        scope: AccessScopeId,
        workload: MediaWorkload,
        admissionScopeEpoch: Long,
        admissionBackgroundEpoch: Long,
    ) {
        if (currentScopeEpoch(scope) != admissionScopeEpoch) {
            throw DeviceMediaException.ScopeRetired()
        }
        if (
            workload != MediaWorkload.INTERACTIVE &&
                backgroundEpoch.get() != admissionBackgroundEpoch
        ) {
            throw DeviceMediaException.BackgroundExpired()
        }
    }

    private fun captureRegularFileStat(fd: FileDescriptor): FileStatStamp? {
        val stat =
            try {
                Os.fstat(fd)
            } catch (_: ErrnoException) {
                return null
            }
        if (!OsConstants.S_ISREG(stat.st_mode)) return null
        return FileStatStamp(
            dev = stat.st_dev,
            ino = stat.st_ino,
            size = stat.st_size,
            mtimeSec = stat.st_mtim.tv_sec,
            mtimeNsec = stat.st_mtim.tv_nsec,
        )
    }

    private fun verifyRegularFileUnchanged(
        fd: FileDescriptor,
        preStat: FileStatStamp?,
        identity: DeviceAssetIdentity,
    ) {
        if (preStat == null) return
        val postStat = captureRegularFileStat(fd)
        if (postStat == null || postStat != preStat) {
            throw DeviceMediaException.AssetModifiedDuringRead(identity)
        }
    }

    private suspend fun verifyPostBlockConsistency(
        fd: FileDescriptor,
        preStat: FileStatStamp?,
        asset: DeviceAsset,
        options: MediaReadOptions,
    ) {
        if (preStat != null) {
            verifyRegularFileUnchanged(fd = fd, preStat = preStat, identity = asset.identity)
        }
        verifyLiveAssetAfterRead(asset = asset, options = options)
    }

    private suspend fun verifyLiveAssetAfterRead(
        asset: DeviceAsset,
        options: MediaReadOptions,
    ) {
        val endState = permissions.currentReadState()
        if (!endState.permissions.canRead(asset.mediaType)) {
            throw DeviceMediaException.PermissionDenied(endState.permissions)
        }
        val live =
            reader.fetchAssetCancellable(
                identity = asset.identity,
                includeTrashed = true,
                includePending = true,
            ) ?: throw DeviceMediaException.NotVisible(asset.identity)
        if (
            live.generationModified != asset.generationModified ||
                live.relativePath != asset.relativePath
        ) {
            throw DeviceMediaException.AssetModifiedDuringRead(asset.identity)
        }
        when (live.status) {
            DeviceAssetStatus.UNKNOWN ->
                throw DeviceMediaException.UnknownAssetStatus(asset.identity)
            DeviceAssetStatus.PENDING -> throw DeviceMediaException.MediaPending(asset.identity)
            DeviceAssetStatus.TRASHED ->
                if (!options.allowTrashed) {
                    throw DeviceMediaException.TrashedOnDevice(asset.identity)
                }

            DeviceAssetStatus.AVAILABLE -> Unit
        }
    }

    private suspend fun classifyOpenFileNotFound(
        asset: DeviceAsset,
        options: MediaReadOptions,
        error: FileNotFoundException,
    ): Throwable {
        val livePermissions = permissions.currentReadState().permissions
        if (!livePermissions.canRead(asset.mediaType)) {
            return DeviceMediaException.PermissionDenied(livePermissions, error)
        }
        if (reader.isPhysicalVolumeConfirmedOffline(asset.identity.volumeName)) {
            return DeviceMediaException.VolumeOffline(asset.identity.volumeName)
        }
        val live =
            try {
                reader.fetchAssetCancellable(
                    identity = asset.identity,
                    includeTrashed = true,
                    includePending = true,
                )
            } catch (fetchError: CancellationException) {
                throw fetchError
            } catch (fetchError: DeviceMediaException) {
                return fetchError
            } catch (_: Exception) {
                return DeviceMediaException.OsError(
                    "Failed to open media ${asset.identity.stableKey}: ${error.message}",
                    error,
                )
            }
        if (live == null) {
            return DeviceMediaException.NotVisible(asset.identity)
        }
        return when (live.status) {
            DeviceAssetStatus.PENDING -> DeviceMediaException.MediaPending(asset.identity)
            DeviceAssetStatus.TRASHED ->
                if (!options.allowTrashed) {
                    DeviceMediaException.TrashedOnDevice(asset.identity)
                } else {
                    DeviceMediaException.OsError(
                        "MediaStore backing file unavailable for ${asset.identity.stableKey}: " +
                            "${error.message}",
                        error,
                    )
                }

            DeviceAssetStatus.UNKNOWN -> DeviceMediaException.UnknownAssetStatus(asset.identity)
            DeviceAssetStatus.AVAILABLE ->
                DeviceMediaException.OsError(
                    "MediaStore backing file unavailable for ${asset.identity.stableKey}: " +
                        "${error.message}",
                    error,
                )
        }
    }

    private suspend fun resolveVerifiedAsset(
        identity: DeviceAssetIdentity,
        options: MediaReadOptions,
        currentPermissions: MediaPermissions,
    ): DeviceAsset {
        if (!currentPermissions.hasAnyReadAccess) {
            throw DeviceMediaException.PermissionDenied(currentPermissions)
        }
        if (options.requireUnredactedLocation && !currentPermissions.hasMediaLocation) {
            throw DeviceMediaException.WaitingMediaLocationPermission()
        }
        val asset =
            reader.fetchAssetCancellable(
                identity = identity,
                includeTrashed = true,
                includePending = true,
            ) ?: throw DeviceMediaException.NotVisible(identity)

        if (!currentPermissions.canRead(asset.mediaType)) {
            throw DeviceMediaException.PermissionDenied(currentPermissions)
        }
        when (asset.status) {
            DeviceAssetStatus.UNKNOWN -> throw DeviceMediaException.UnknownAssetStatus(identity)
            DeviceAssetStatus.PENDING -> throw DeviceMediaException.MediaPending(identity)
            DeviceAssetStatus.TRASHED ->
                if (!options.allowTrashed) {
                    throw DeviceMediaException.TrashedOnDevice(identity)
                }

            DeviceAssetStatus.AVAILABLE -> Unit
        }
        return asset
    }

    private fun prepareUri(uri: Uri, options: MediaReadOptions): Uri =
        if (options.requireUnredactedLocation) {
            MediaStore.setRequireOriginal(uri)
        } else {
            uri
        }

    private fun gateFor(workload: MediaWorkload): Semaphore =
        when (workload) {
            MediaWorkload.INTERACTIVE -> interactiveGate
            MediaWorkload.BACKGROUND_UPLOAD -> backgroundGate
            MediaWorkload.ON_DEVICE_AI -> aiGate
        }

    private fun mapOpenException(identity: DeviceAssetIdentity, error: Exception): Throwable {
        if (error is DeviceMediaException) return error
        if (error is IllegalStateException && isMediaStorePendingError(error)) {
            return DeviceMediaException.MediaPending(identity)
        }
        if (error is SecurityException) {
            return DeviceMediaException.PermissionDenied(
                permissions.currentReadState().permissions,
                error,
            )
        }
        if (isStorageFullError(error)) {
            return DeviceMediaException.StorageFull(error)
        }
        return DeviceMediaException.OsError(
            "Failed to open media ${identity.stableKey}: ${error.message}",
            error,
        )
    }

    private data class FileStatStamp(
        val dev: Long,
        val ino: Long,
        val size: Long,
        val mtimeSec: Long,
        val mtimeNsec: Long,
    )

    private data class SpooledFile(val file: File, val byteCount: Long)

    private class ActiveDirectDescriptor(
        val scope: AccessScopeId,
        val workload: MediaWorkload,
    ) {
        private val lock = Any()
        private var reason: DeviceMediaException? = null
        private var activeSignal: CancellationSignal? = null

        fun attachSignal(signal: CancellationSignal) {
            val shouldCancelNow =
                synchronized(lock) {
                    activeSignal = signal
                    reason != null
                }
            if (shouldCancelNow) {
                signal.cancel()
            }
        }

        fun detachSignal(signal: CancellationSignal) {
            synchronized(lock) {
                if (activeSignal === signal) {
                    activeSignal = null
                }
            }
        }

        fun cancelExternally(newReason: DeviceMediaException) {
            val signalToCancel =
                synchronized(lock) {
                    if (reason == null) {
                        reason = newReason
                    }
                    activeSignal
                }
            signalToCancel?.cancel()
        }

        fun throwIfExternallyCancelled() {
            val current = synchronized(lock) { reason }
            if (current != null) {
                throw current
            }
        }
    }
}
