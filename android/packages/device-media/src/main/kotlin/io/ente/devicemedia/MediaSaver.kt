package io.ente.devicemedia

import android.content.ContentResolver
import android.content.ContentValues
import android.content.Context
import android.net.Uri
import android.os.Bundle
import android.os.CancellationSignal
import android.os.OperationCanceledException
import android.provider.MediaStore
import java.io.File
import java.io.FileInputStream
import java.io.InputStream
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext

public sealed interface MediaSaveSource {
    public data class FileSource(
        public val file: File,
        public val expectedByteCount: Long? = null,
    ) : MediaSaveSource

    public data class StreamProvider(
        public val expectedByteCount: Long,
        public val filenameHint: String? = null,
        public val openStream: () -> InputStream,
    ) : MediaSaveSource

    public fun expectedByteCount(): Long? =
        when (this) {
            is FileSource -> expectedByteCount ?: file.length().takeIf { file.exists() }
            is StreamProvider -> expectedByteCount
        }

    public fun hintFilename(): String? =
        when (this) {
            is FileSource -> file.name
            is StreamProvider -> filenameHint
        }

    public fun openFreshStream(): InputStream =
        when (this) {
            is FileSource -> {
                if (!file.exists()) {
                    throw DeviceMediaException.InvalidInput(
                        "Source file does not exist: ${file.name}"
                    )
                }
                FileInputStream(file)
            }

            is StreamProvider -> openStream()
        }
}

/** DATE_TAKEN is read-only on API 30+ and indexed from embedded file metadata. */
public data class SaveMediaRequest(
    public val displayName: String,
    public val mimeType: String,
    public val mediaType: DeviceMediaType,
    public val relativePath: String? = null,
)

public data class SavedMediaResult(
    public val contentUri: Uri,
    public val mediaStoreId: Long,
    public val volumeName: String,
    public val byteCount: Long,
    public val asset: DeviceAsset?,
)

public data class PendingSaveRecord(
    public val contentUri: Uri,
    public val volumeName: String,
    public val mediaStoreVersion: String?,
    public val generationAdded: Long?,
)

public sealed interface PendingSaveReconciliation {
    public data class Published(public val result: SavedMediaResult) : PendingSaveReconciliation

    public data object StillPending : PendingSaveReconciliation

    public data object Missing : PendingSaveReconciliation

    public data class Replaced(public val reason: String) : PendingSaveReconciliation

    public data class Unknown(public val reason: String) : PendingSaveReconciliation
}

public class MediaSaver(
    context: Context,
    private val ioDispatcher: CoroutineDispatcher = Dispatchers.IO,
) {
    private val appContext: Context = context.applicationContext
    private val contentResolver: ContentResolver = appContext.contentResolver

    public suspend fun saveMedia(
        request: SaveMediaRequest,
        source: MediaSaveSource,
        onPendingCreated: (suspend (PendingSaveRecord) -> Unit)? = null,
    ): SavedMediaResult =
        withContext(ioDispatcher) {
            if (request.displayName.isBlank() || request.displayName.startsWith(".")) {
                throw DeviceMediaException.InvalidInput(
                    "displayName must not be blank or start with '.'"
                )
            }
            val expectedLength = source.expectedByteCount()
            if (expectedLength != null && expectedLength <= 0L) {
                throw DeviceMediaException.EmptyMedia("save source expectedLength=$expectedLength")
            }

            val collection =
                when (request.mediaType) {
                    DeviceMediaType.IMAGE ->
                        MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)

                    DeviceMediaType.VIDEO ->
                        MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
                }

            val values =
                ContentValues().apply {
                    put(MediaStore.MediaColumns.DISPLAY_NAME, request.displayName)
                    put(MediaStore.MediaColumns.MIME_TYPE, request.mimeType)
                    put(MediaStore.MediaColumns.IS_PENDING, 1)
                    if (!request.relativePath.isNullOrBlank()) {
                        put(MediaStore.MediaColumns.RELATIVE_PATH, request.relativePath)
                    }
                }

            currentCoroutineContext().ensureActive()
            var insertedUri: Uri? = null
            var publishAttempted = false
            var committed = false
            var copiedBytes = 0L
            var createdId = -1L
            var pendingRecord: PendingSaveRecord? = null
            var postPublishStatus: PendingStatusQueryResult? = null

            try {
                val createdUri =
                    try {
                        contentResolver.insert(collection, values)
                    } catch (error: IllegalArgumentException) {
                        throw DeviceMediaException.InvalidInput(
                            "Invalid media save destination or parameters: ${error.message}",
                            error,
                        )
                    } ?: throw DeviceMediaException.OsError("MediaStore.insert returned null")
                insertedUri = createdUri
                createdId =
                    createdUri.lastPathSegment?.toLongOrNull()
                        ?: throw DeviceMediaException.OsError(
                            "Inserted MediaStore URI has no numeric ID: $createdUri"
                        )

                val initialStatus = queryPendingStatusSync(createdUri, cancellationSignal = null)
                val resolvedVolumeName =
                    when (initialStatus) {
                        is PendingStatusQueryResult.StillPending -> initialStatus.volumeName
                        is PendingStatusQueryResult.Published -> initialStatus.volumeName
                        PendingStatusQueryResult.ConfirmedMissing,
                        is PendingStatusQueryResult.Unavailable -> null
                    } ?: MediaStore.VOLUME_EXTERNAL_PRIMARY
                val resolvedGenerationAdded =
                    when (initialStatus) {
                        is PendingStatusQueryResult.StillPending -> initialStatus.generationAdded
                        is PendingStatusQueryResult.Published -> initialStatus.generationAdded
                        PendingStatusQueryResult.ConfirmedMissing,
                        is PendingStatusQueryResult.Unavailable -> null
                    }
                val resolvedVersion = mediaStoreVersion(resolvedVolumeName)
                if (
                    initialStatus !is PendingStatusQueryResult.StillPending ||
                        resolvedGenerationAdded == null ||
                        resolvedVersion.isNullOrBlank()
                ) {
                    throw DeviceMediaException.OsError(
                        "Could not verify incarnation of pending MediaStore item: $createdUri"
                    )
                }
                val record =
                    PendingSaveRecord(
                        contentUri = createdUri,
                        volumeName = resolvedVolumeName,
                        mediaStoreVersion = resolvedVersion,
                        generationAdded = resolvedGenerationAdded,
                    )
                pendingRecord = record

                currentCoroutineContext().ensureActive()

                if (onPendingCreated != null) {
                    onPendingCreated.invoke(record)
                    currentCoroutineContext().ensureActive()
                    val postCallbackStatus =
                        queryPendingStatusSync(createdUri, cancellationSignal = null)
                    if (
                        postCallbackStatus !is PendingStatusQueryResult.StillPending ||
                            !matchesPendingIncarnation(
                                record = record,
                                actualVolumeName = postCallbackStatus.volumeName,
                                actualGenerationAdded = postCallbackStatus.generationAdded,
                            )
                    ) {
                        throw DeviceMediaException.OsError(
                            "Pending MediaStore item incarnation changed before write: $createdUri"
                        )
                    }
                }

                source.openFreshStream().use { input ->
                    val output = contentResolver.openOutputStream(createdUri)
                    if (output == null) {
                        throw DeviceMediaException.OsError(
                            "ContentResolver.openOutputStream returned null for $createdUri"
                        )
                    }
                    val buffer = ByteArray(COPY_BUFFER_BYTES)
                    var consecutiveZeroReads = 0
                    try {
                        while (true) {
                            currentCoroutineContext().ensureActive()
                            val read = input.read(buffer)
                            if (read < 0) break
                            if (read == 0) {
                                consecutiveZeroReads += 1
                                if (consecutiveZeroReads >= MAX_CONSECUTIVE_ZERO_READS) {
                                    throw DeviceMediaException.OsError(
                                        "Save source stream repeatedly returned 0 bytes"
                                    )
                                }
                                continue
                            }
                            consecutiveZeroReads = 0
                            copiedBytes += read
                            if (expectedLength != null && copiedBytes > expectedLength) {
                                throw DeviceMediaException.LengthMismatch(
                                    expectedLength,
                                    copiedBytes,
                                )
                            }
                            output.write(buffer, 0, read)
                        }
                        output.flush()
                    } finally {
                        output.close()
                    }
                }

                if (copiedBytes <= 0L) {
                    throw DeviceMediaException.EmptyMedia("save source delivered 0 bytes")
                }
                if (expectedLength != null && copiedBytes != expectedLength) {
                    throw DeviceMediaException.LengthMismatch(expectedLength, copiedBytes)
                }

                currentCoroutineContext().ensureActive()
                val prePublishVersion = mediaStoreVersion(record.volumeName)
                if (prePublishVersion == null || prePublishVersion != resolvedVersion) {
                    throw DeviceMediaException.OsError(
                        "MediaStore volume version changed before publish: $createdUri"
                    )
                }

                publishAttempted = true
                val publishValues =
                    ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }
                val updated =
                    contentResolver.update(
                        createdUri,
                        publishValues,
                        "${MediaStore.MediaColumns.IS_PENDING} = 1 AND " +
                            "${MediaStore.MediaColumns.GENERATION_ADDED} = ?",
                        arrayOf(resolvedGenerationAdded.toString()),
                    )
                if (updated <= 0) {
                    val status = queryPendingStatusSync(createdUri, cancellationSignal = null)
                    postPublishStatus = status
                    when (status) {
                        is PendingStatusQueryResult.Published -> {
                            if (
                                matchesPendingIncarnation(
                                    record = record,
                                    actualVolumeName = status.volumeName,
                                    actualGenerationAdded = status.generationAdded,
                                )
                            ) {
                                committed = true
                            } else {
                                throw DeviceMediaException.OsError(
                                    "Pending MediaStore item incarnation changed during publish: " +
                                        "$createdUri"
                                )
                            }
                        }

                        is PendingStatusQueryResult.StillPending ->
                            throw DeviceMediaException.OsError(
                                "Failed to publish pending MediaStore item $createdUri"
                            )

                        is PendingStatusQueryResult.ConfirmedMissing ->
                            throw DeviceMediaException.OsError(
                                "Pending MediaStore item disappeared before publish: $createdUri"
                            )

                        is PendingStatusQueryResult.Unavailable ->
                            throw DeviceMediaException.OsError(
                                "Ambiguous publish status for $createdUri: ${status.reason}"
                            )
                    }
                } else {
                    committed = true
                }
            } catch (error: CancellationException) {
                throw error
            } catch (error: DeviceMediaException) {
                throw error
            } catch (error: Exception) {
                val record = pendingRecord
                val createdUri = insertedUri
                if (publishAttempted && record != null && createdUri != null) {
                    val status = queryPendingStatusSync(createdUri, cancellationSignal = null)
                    postPublishStatus = status
                    if (
                        status is PendingStatusQueryResult.Published &&
                            matchesPendingIncarnation(
                                record = record,
                                actualVolumeName = status.volumeName,
                                actualGenerationAdded = status.generationAdded,
                            )
                    ) {
                        committed = true
                    }
                }
                if (!committed) {
                    if (isStorageFullError(error)) {
                        throw DeviceMediaException.StorageFull(error)
                    }
                    throw DeviceMediaException.OsError(
                        "Failed to save media: ${error.message}",
                        error,
                    )
                }
            } finally {
                if (!committed) {
                    val record = pendingRecord
                    val createdUri = insertedUri
                    // Never delete by bare URI. DATE_EXPIRES cleans unverified pending rows.
                    if (record != null && createdUri != null) {
                        if (!publishAttempted) {
                            deletePendingIfStillPendingSync(record)
                        } else {
                            val status =
                                postPublishStatus
                                    ?: queryPendingStatusSync(
                                        createdUri,
                                        cancellationSignal = null,
                                    )
                            if (
                                status is PendingStatusQueryResult.StillPending &&
                                    matchesPendingIncarnation(
                                        record = record,
                                        actualVolumeName = status.volumeName,
                                        actualGenerationAdded = status.generationAdded,
                                    )
                            ) {
                                deletePendingIfStillPendingSync(record)
                            }
                        }
                    }
                }
            }

            // Readback is best-effort and must not fail a committed save.
            val finalUri =
                insertedUri ?: throw DeviceMediaException.OsError("MediaStore.insert returned null")
            val finalVolumeName = pendingRecord?.volumeName ?: MediaStore.VOLUME_EXTERNAL_PRIMARY
            val asset =
                MediaLibraryReader.fetchOwnedAssetByUriSync(
                    context = appContext,
                    uri = finalUri,
                    fallbackVolumeName = finalVolumeName,
                    fallbackMediaType = request.mediaType,
                )
            SavedMediaResult(
                contentUri = finalUri,
                mediaStoreId = createdId,
                volumeName = finalVolumeName,
                byteCount = copiedBytes,
                asset = asset,
            )
        }

    public suspend fun reconcilePendingSave(
        record: PendingSaveRecord,
        mediaType: DeviceMediaType,
    ): PendingSaveReconciliation =
        withContext(ioDispatcher) {
            currentCoroutineContext().ensureActive()
            val expectedVersion =
                record.mediaStoreVersion?.takeIf { it.isNotBlank() }
                    ?: return@withContext PendingSaveReconciliation.Unknown(
                        "Pending save record lacks MediaStore volume version"
                    )
            val expectedGeneration =
                record.generationAdded
                    ?: return@withContext PendingSaveReconciliation.Unknown(
                        "Pending save record lacks GENERATION_ADDED"
                    )
            if (record.volumeName != MediaStore.VOLUME_EXTERNAL_PRIMARY) {
                val mounted =
                    tryMountedVolumes()
                        ?: return@withContext PendingSaveReconciliation.Unknown(
                            "Mounted volumes unavailable"
                        )
                if (record.volumeName !in mounted) {
                    return@withContext PendingSaveReconciliation.Unknown(
                        "Volume ${record.volumeName} is offline"
                    )
                }
            }
            val startVersion =
                mediaStoreVersion(record.volumeName)
                    ?: return@withContext PendingSaveReconciliation.Unknown(
                        "MediaStore version unavailable for ${record.volumeName}"
                    )
            if (startVersion != expectedVersion) {
                return@withContext PendingSaveReconciliation.Replaced(
                    "MediaStore volume version changed"
                )
            }

            val status = queryPendingStatus(record.contentUri)

            if (record.volumeName != MediaStore.VOLUME_EXTERNAL_PRIMARY) {
                val mounted =
                    tryMountedVolumes()
                        ?: return@withContext PendingSaveReconciliation.Unknown(
                            "Mounted volumes unavailable"
                        )
                if (record.volumeName !in mounted) {
                    return@withContext PendingSaveReconciliation.Unknown(
                        "Volume ${record.volumeName} went offline"
                    )
                }
            }
            val endVersion =
                mediaStoreVersion(record.volumeName)
                    ?: return@withContext PendingSaveReconciliation.Unknown(
                        "MediaStore version unavailable for ${record.volumeName}"
                    )
            if (endVersion != expectedVersion) {
                return@withContext PendingSaveReconciliation.Replaced(
                    "MediaStore volume version changed"
                )
            }

            when (status) {
                PendingStatusQueryResult.ConfirmedMissing -> PendingSaveReconciliation.Missing

                is PendingStatusQueryResult.Unavailable ->
                    PendingSaveReconciliation.Unknown(status.reason)

                is PendingStatusQueryResult.StillPending -> {
                    if (status.volumeName != null && status.volumeName != record.volumeName) {
                        PendingSaveReconciliation.Replaced("MediaStore row volume changed")
                    } else if (status.generationAdded == null) {
                        PendingSaveReconciliation.Unknown("MediaStore row omitted GENERATION_ADDED")
                    } else if (status.generationAdded != expectedGeneration) {
                        PendingSaveReconciliation.Replaced("MediaStore row incarnation changed")
                    } else {
                        PendingSaveReconciliation.StillPending
                    }
                }

                is PendingStatusQueryResult.Published -> {
                    if (status.volumeName != null && status.volumeName != record.volumeName) {
                        return@withContext PendingSaveReconciliation.Replaced(
                            "MediaStore row volume changed"
                        )
                    }
                    if (status.generationAdded == null) {
                        return@withContext PendingSaveReconciliation.Unknown(
                            "MediaStore row omitted GENERATION_ADDED"
                        )
                    }
                    if (status.generationAdded != expectedGeneration) {
                        return@withContext PendingSaveReconciliation.Replaced(
                            "MediaStore row incarnation changed"
                        )
                    }
                    val createdId =
                        record.contentUri.lastPathSegment?.toLongOrNull()
                            ?: return@withContext PendingSaveReconciliation.Unknown(
                                "Published MediaStore URI has no numeric ID: ${record.contentUri}"
                            )
                    val asset =
                        MediaLibraryReader.fetchOwnedAssetByUriSync(
                            context = appContext,
                            uri = record.contentUri,
                            fallbackVolumeName = record.volumeName,
                            fallbackMediaType = mediaType,
                        )
                    PendingSaveReconciliation.Published(
                        SavedMediaResult(
                            contentUri = record.contentUri,
                            mediaStoreId = createdId,
                            volumeName = record.volumeName,
                            byteCount = asset?.sizeBytes ?: status.sizeBytes ?: 0L,
                            asset = asset,
                        )
                    )
                }
            }
        }

    public suspend fun deletePendingIfStillPending(record: PendingSaveRecord): Boolean =
        withContext(ioDispatcher) { deletePendingIfStillPendingSync(record) }

    private fun tryMountedVolumes(): Set<String>? =
        try {
            MediaStore.getExternalVolumeNames(appContext)
        } catch (error: CancellationException) {
            throw error
        } catch (_: Exception) {
            null
        }

    private fun mediaStoreVersion(volumeName: String): String? =
        try {
            MediaStore.getVersion(appContext, volumeName)
        } catch (_: Exception) {
            null
        }

    private suspend fun queryPendingStatus(uri: Uri): PendingStatusQueryResult =
        withCancellationWatcher { signal, finishWatching ->
            val result = queryPendingStatusSync(uri, cancellationSignal = signal)
            finishWatching()
            if (signal.isCanceled) {
                throw CancellationException("Pending save reconciliation cancelled")
            }
            result
        }

    private fun queryPendingStatusSync(
        uri: Uri,
        cancellationSignal: CancellationSignal?,
    ): PendingStatusQueryResult {
        val queryArgs =
            Bundle().apply { putInt(MediaStore.QUERY_ARG_MATCH_PENDING, MediaStore.MATCH_INCLUDE) }
        val cursor =
            try {
                contentResolver.query(
                    uri,
                    arrayOf(
                        MediaStore.MediaColumns.IS_PENDING,
                        MediaStore.MediaColumns.SIZE,
                        MediaStore.MediaColumns.VOLUME_NAME,
                        MediaStore.MediaColumns.GENERATION_ADDED,
                    ),
                    queryArgs,
                    cancellationSignal,
                )
            } catch (error: CancellationException) {
                throw error
            } catch (error: OperationCanceledException) {
                throw CancellationException("Pending save query cancelled", error)
            } catch (error: Exception) {
                return PendingStatusQueryResult.Unavailable(
                    "MediaStore query failed: ${error.message ?: error::class.simpleName}"
                )
            }
        if (cursor == null) {
            return PendingStatusQueryResult.Unavailable("MediaStore returned null cursor")
        }
        try {
            if (cancellationSignal?.isCanceled == true) {
                throw CancellationException("Pending save query cancelled")
            }
            if (!cursor.moveToFirst()) {
                return PendingStatusQueryResult.ConfirmedMissing
            }
            val pending =
                cursor.intOrNull(cursor.getColumnIndex(MediaStore.MediaColumns.IS_PENDING))
            val size = cursor.longOrNull(cursor.getColumnIndex(MediaStore.MediaColumns.SIZE))
            val volumeName =
                cursor.stringOrNull(cursor.getColumnIndex(MediaStore.MediaColumns.VOLUME_NAME))
            val generationAdded =
                cursor.longOrNull(cursor.getColumnIndex(MediaStore.MediaColumns.GENERATION_ADDED))
            return when (pending) {
                0 ->
                    PendingStatusQueryResult.Published(
                        sizeBytes = size,
                        volumeName = volumeName,
                        generationAdded = generationAdded,
                    )

                1 ->
                    PendingStatusQueryResult.StillPending(
                        volumeName = volumeName,
                        generationAdded = generationAdded,
                    )

                null ->
                    PendingStatusQueryResult.Unavailable("MediaStore row omitted IS_PENDING column")

                else ->
                    PendingStatusQueryResult.Unavailable(
                        "MediaStore row returned unexpected IS_PENDING=$pending"
                    )
            }
        } catch (error: CancellationException) {
            throw error
        } catch (error: OperationCanceledException) {
            throw CancellationException("Pending save query cancelled", error)
        } catch (error: Exception) {
            return PendingStatusQueryResult.Unavailable(
                "Failed reading MediaStore pending status: ${error.message ?: error::class.simpleName}"
            )
        } finally {
            cursor.close()
        }
    }

    private fun matchesPendingIncarnation(
        record: PendingSaveRecord,
        actualVolumeName: String?,
        actualGenerationAdded: Long?,
    ): Boolean {
        val expectedVersion = record.mediaStoreVersion?.takeIf { it.isNotBlank() } ?: return false
        val expectedGeneration = record.generationAdded ?: return false
        if (actualVolumeName != null && actualVolumeName != record.volumeName) return false
        if (actualGenerationAdded == null || actualGenerationAdded != expectedGeneration) {
            return false
        }
        val liveVersion = mediaStoreVersion(record.volumeName) ?: return false
        return liveVersion == expectedVersion
    }

    private fun deletePendingIfStillPendingSync(record: PendingSaveRecord): Boolean {
        val expectedVersion = record.mediaStoreVersion?.takeIf { it.isNotBlank() } ?: return false
        val expectedGeneration = record.generationAdded ?: return false
        val liveVersion = mediaStoreVersion(record.volumeName) ?: return false
        if (liveVersion != expectedVersion) return false
        return try {
            val deleted =
                contentResolver.delete(
                    record.contentUri,
                    "${MediaStore.MediaColumns.IS_PENDING} = 1 AND " +
                        "${MediaStore.MediaColumns.GENERATION_ADDED} = ?",
                    arrayOf(expectedGeneration.toString()),
                )
            deleted > 0
        } catch (_: Exception) {
            false
        }
    }

    private sealed interface PendingStatusQueryResult {
        data class Published(
            val sizeBytes: Long?,
            val volumeName: String?,
            val generationAdded: Long?,
        ) : PendingStatusQueryResult

        data class StillPending(
            val volumeName: String?,
            val generationAdded: Long?,
        ) : PendingStatusQueryResult

        data object ConfirmedMissing : PendingStatusQueryResult

        data class Unavailable(val reason: String) : PendingStatusQueryResult
    }

    private companion object {
        const val COPY_BUFFER_BYTES: Int = 64 * 1024
    }
}
