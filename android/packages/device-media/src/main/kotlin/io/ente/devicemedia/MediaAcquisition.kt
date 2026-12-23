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
import java.io.FileDescriptor
import java.io.FileNotFoundException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.job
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

    private val activeDirectDescriptors = mutableMapOf<Job, MediaReadOptions>()

    public fun retireScope(scope: AccessScopeId) {
        cancelReads(DeviceMediaException.ScopeRetired()) { it.scope == scope }
    }

    public fun cancelBackgroundWork() {
        cancelReads(DeviceMediaException.BackgroundExpired()) {
            it.workload != MediaWorkload.INTERACTIVE
        }
    }

    private fun cancelReads(reason: DeviceMediaException, matches: (MediaReadOptions) -> Boolean) {
        val jobs =
            synchronized(activeDirectDescriptors) {
                activeDirectDescriptors.filterValues(matches).keys
            }
        for (job in jobs) job.cancel(ReadCancelled(reason))
    }

    private class ReadCancelled(val reason: DeviceMediaException) :
        CancellationException(reason.message)

    // The library closes the descriptor when the block returns.
    public suspend fun <T> withOwnedFileDescriptor(
        identity: DeviceAssetIdentity,
        options: MediaReadOptions = MediaReadOptions(),
        block: suspend (OpenedMediaDescriptor) -> T,
    ): T =
        try {
            coroutineScope {
                val read = coroutineContext.job
                synchronized(activeDirectDescriptors) { activeDirectDescriptors[read] = options }
                try {
                    withContext(ioDispatcher) { readDescriptor(identity, options, block) }
                } finally {
                    synchronized(activeDirectDescriptors) { activeDirectDescriptors.remove(read) }
                }
            }
        } catch (error: ReadCancelled) {
            currentCoroutineContext().ensureActive()
            throw error.reason
        }

    private suspend fun <T> readDescriptor(
        identity: DeviceAssetIdentity,
        options: MediaReadOptions,
        block: suspend (OpenedMediaDescriptor) -> T,
    ): T {
        val gate = gateFor(options.workload)
        gate.acquire()
        var permitHeld = true
        try {
            val startState = permissions.currentReadState()
            val asset = resolveVerifiedAsset(identity, options, startState.permissions)
            val openUri = prepareUri(asset.contentUri, options)
            val locationAccess =
                when {
                    options.requireUnredactedLocation -> LocationAccessState.REQUIRED_ORIGINAL
                    startState.permissions.hasMediaLocation ->
                        LocationAccessState.PERMISSION_GRANTED_DEFAULT
                    else -> LocationAccessState.PERMISSION_NOT_GRANTED
                }
            val format = resolvedFormatState(options)

            return withCancellationWatcher { signal, finishWatching ->
                val afd =
                    try {
                        openMediaStoreAssetFdSync(identity, openUri, options, signal)
                    } catch (error: FileNotFoundException) {
                        throw classifyOpenFileNotFound(asset, options, error)
                    } finally {
                        finishWatching()
                    }
                afd.use {
                    currentCoroutineContext().ensureActive()
                    val classification = classifyAssetDescriptor(afd)
                    val fd = afd.parcelFileDescriptor
                    val preStat = captureRegularFileStat(fd.fileDescriptor)
                    if (
                        classification.isWholeSeekableFile ||
                            (!options.requireSeekableWholeFile && !classification.hasExactSubrange)
                    ) {
                        val length =
                            if (classification.isWholeSeekableFile) fd.statSize
                            else afd.declaredLength
                        if (classification.isWholeSeekableFile && length <= 0L) {
                            throw DeviceMediaException.EmptyMedia(identity.stableKey)
                        }
                        verifyLiveAssetAfterRead(asset, options)
                        currentCoroutineContext().ensureActive()
                        gate.release()
                        permitHeld = false
                        val result =
                            block(
                                OpenedMediaDescriptor(
                                    asset,
                                    fd,
                                    length,
                                    locationAccess,
                                    format,
                                    wasSpooledToStaging = false,
                                )
                            )
                        verifyPostBlockConsistency(fd.fileDescriptor, preStat, asset, options)
                        result
                    } else {
                        val ext = StagingArea.boundedExtension(asset.displayName)
                        withStagedDescriptor(
                            staging,
                            afd,
                            classification,
                            if (ext.isEmpty()) "media" else "media.$ext",
                            accessDenied = { error ->
                                DeviceMediaException.PermissionDenied(
                                    permissions.currentReadState().permissions,
                                    error,
                                )
                            },
                            verifySource = {
                                verifyRegularFileUnchanged(afd.fileDescriptor, preStat, identity)
                            },
                        ) { staged, copied ->
                            verifyLiveAssetAfterRead(asset, options)
                            currentCoroutineContext().ensureActive()
                            gate.release()
                            permitHeld = false
                            val result =
                                block(
                                    OpenedMediaDescriptor(
                                        asset,
                                        staged,
                                        copied,
                                        locationAccess,
                                        format,
                                        wasSpooledToStaging = true,
                                    )
                                )
                            verifyLiveAssetAfterRead(asset, options)
                            result
                        }
                    }
                }
            }
        } finally {
            if (permitHeld) gate.release()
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

    private suspend fun openMediaStoreAssetFdSync(
        identity: DeviceAssetIdentity,
        openUri: Uri,
        options: MediaReadOptions,
        signal: CancellationSignal,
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
                currentCoroutineContext().ensureActive()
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
}
