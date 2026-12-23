package io.ente.devicemedia

import android.app.Activity
import android.content.ContentResolver
import android.content.Context
import android.content.Intent
import android.content.res.AssetFileDescriptor
import android.database.Cursor
import android.database.sqlite.SQLiteException
import android.net.Uri
import android.os.Build
import android.os.CancellationSignal
import android.os.OperationCanceledException
import android.os.ParcelFileDescriptor
import android.os.ext.SdkExtensions
import android.provider.MediaStore
import android.provider.OpenableColumns
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream
import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext

public enum class SystemMediaPickerFilter {
    IMAGES,
    VIDEOS,
    IMAGES_AND_VIDEOS,
}

public data class SystemMediaPickerOptions(
    public val filter: SystemMediaPickerFilter = SystemMediaPickerFilter.IMAGES_AND_VIDEOS,
    public val maxItems: Int = 1,
)

public sealed interface SystemMediaPickerResult {
    public data object Cancelled : SystemMediaPickerResult

    public data class Selected(public val uris: List<Uri>) : SystemMediaPickerResult

    public data class LimitExceeded(
        public val uris: List<Uri>,
        public val maxItems: Int,
    ) : SystemMediaPickerResult
}

public data class ExternalMediaMetadata(
    public val uri: Uri,
    public val displayName: String?,
    public val mimeType: String?,
    public val sizeBytes: Long?,
)

public data class OpenedExternalDescriptor(
    public val uri: Uri,
    public val descriptor: ParcelFileDescriptor,
    public val lengthBytes: Long,
    public val wasSpooledToStaging: Boolean,
)

public object SystemMediaPicker {
    private const val PHOTO_PICKER_R_EXTENSION_VERSION: Int = 2

    public fun isNativePhotoPickerAvailable(): Boolean =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU ||
            SdkExtensions.getExtensionVersion(Build.VERSION_CODES.R) >=
                PHOTO_PICKER_R_EXTENSION_VERSION

    public fun maxNativeMultiSelectLimit(): Int =
        if (
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU ||
                SdkExtensions.getExtensionVersion(Build.VERSION_CODES.R) >=
                    PHOTO_PICKER_R_EXTENSION_VERSION
        ) {
            MediaStore.getPickImagesMaxLimit()
        } else {
            Int.MAX_VALUE
        }

    public fun createPickIntent(
        options: SystemMediaPickerOptions = SystemMediaPickerOptions()
    ): Intent {
        val clampedMax = options.maxItems.coerceAtLeast(1)
        if (
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU ||
                SdkExtensions.getExtensionVersion(Build.VERSION_CODES.R) >=
                    PHOTO_PICKER_R_EXTENSION_VERSION
        ) {
            return Intent(MediaStore.ACTION_PICK_IMAGES).apply {
                when (options.filter) {
                    SystemMediaPickerFilter.IMAGES -> type = "image/*"
                    SystemMediaPickerFilter.VIDEOS -> type = "video/*"
                    SystemMediaPickerFilter.IMAGES_AND_VIDEOS -> Unit
                }
                if (clampedMax > 1) {
                    putExtra(
                        MediaStore.EXTRA_PICK_IMAGES_MAX,
                        minOf(clampedMax, MediaStore.getPickImagesMaxLimit()),
                    )
                }
            }
        }
        return Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            when (options.filter) {
                SystemMediaPickerFilter.IMAGES -> type = "image/*"
                SystemMediaPickerFilter.VIDEOS -> type = "video/*"
                SystemMediaPickerFilter.IMAGES_AND_VIDEOS -> {
                    type = "*/*"
                    putExtra(Intent.EXTRA_MIME_TYPES, arrayOf("image/*", "video/*"))
                }
            }
            if (clampedMax > 1) {
                putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
            }
        }
    }

    public fun parseResult(
        resultCode: Int,
        data: Intent?,
        options: SystemMediaPickerOptions,
    ): SystemMediaPickerResult {
        val uris = extractUris(resultCode, data)
        if (uris.isEmpty()) return SystemMediaPickerResult.Cancelled
        val maxItems = options.maxItems.coerceAtLeast(1)
        return if (uris.size > maxItems) {
            SystemMediaPickerResult.LimitExceeded(uris = uris, maxItems = maxItems)
        } else {
            SystemMediaPickerResult.Selected(uris = uris)
        }
    }

    private fun extractUris(resultCode: Int, data: Intent?): List<Uri> {
        if (resultCode != Activity.RESULT_OK || data == null) return emptyList()
        val uris = LinkedHashSet<Uri>()
        data.data?.let { uris.add(it) }
        val clip = data.clipData
        if (clip != null) {
            for (index in 0 until clip.itemCount) {
                clip.getItemAt(index)?.uri?.let { uris.add(it) }
            }
        }
        return uris.toList()
    }
}

public class ExternalMediaReader(
    context: Context,
    private val staging: StagingArea = StagingArea.sharedOwner(context),
    private val ioDispatcher: CoroutineDispatcher = Dispatchers.IO,
) {
    private val contentResolver: ContentResolver = context.applicationContext.contentResolver

    public suspend fun inspectMetadata(uri: Uri): ExternalMediaMetadata =
        withContext(ioDispatcher) {
            withCancellationWatcher { signal, finishWatching ->
                var mimeType: String? = null
                var displayName: String? = null
                var sizeBytes: Long? = null
                try {
                    mimeType = readMimeType(uri)
                    queryMetadataCursor(uri, signal)?.use { cursor ->
                        if (signal.isCanceled) {
                            throw CancellationException("External URI metadata query cancelled")
                        }
                        if (cursor.moveToFirst()) {
                            val nameIdx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                            val sizeIdx = cursor.getColumnIndex(OpenableColumns.SIZE)
                            displayName = cursor.stringOrNull(nameIdx)
                            sizeBytes = cursor.longOrNull(sizeIdx)?.takeIf { it >= 0L }
                            if (mimeType == null) {
                                val mimeIdx =
                                    cursor.getColumnIndex(MediaStore.MediaColumns.MIME_TYPE)
                                mimeType = cursor.stringOrNull(mimeIdx)
                            }
                        }
                    }
                } catch (error: CancellationException) {
                    throw error
                } catch (error: OperationCanceledException) {
                    throw CancellationException("External URI metadata query cancelled", error)
                } catch (error: SecurityException) {
                    throw DeviceMediaException.ExternalUriAccessDenied(uri, error)
                } catch (error: Exception) {
                    throw DeviceMediaException.OsError(
                        "Failed to inspect external URI: ${error.message}",
                        error,
                    )
                } finally {
                    finishWatching()
                }
                ExternalMediaMetadata(
                    uri = uri,
                    displayName = displayName,
                    mimeType = mimeType,
                    sizeBytes = sizeBytes,
                )
            }
        }

    private fun readMimeType(uri: Uri): String? =
        try {
            contentResolver.getType(uri)
        } catch (error: Exception) {
            if (isMetadataQueryUnsupported(error)) null else throw error
        }

    private fun queryMetadataCursor(uri: Uri, signal: CancellationSignal): Cursor? {
        try {
            return contentResolver.query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE),
                null,
                null,
                null,
                signal,
            )
        } catch (error: Exception) {
            if (!isMetadataQueryUnsupported(error)) throw error
        }
        return try {
            contentResolver.query(uri, null, null, null, null, signal)
        } catch (error: Exception) {
            if (isMetadataQueryUnsupported(error)) null else throw error
        }
    }

    private fun isMetadataQueryUnsupported(error: Exception): Boolean =
        error is IllegalArgumentException ||
            error is SQLiteException ||
            error is UnsupportedOperationException

    // The library closes the descriptor when the block returns.
    public suspend fun <T> withExternalUriDescriptor(
        uri: Uri,
        requireSeekableWholeFile: Boolean = false,
        block: suspend (OpenedExternalDescriptor) -> T,
    ): T =
        withContext(ioDispatcher) {
            withCancellationWatcher { signal, finishWatching ->
                val afd =
                    try {
                        if (
                            uri.scheme == ContentResolver.SCHEME_CONTENT &&
                                uri.authority == MediaStore.AUTHORITY &&
                                (Build.VERSION.SDK_INT >= Build.VERSION_CODES.BAKLAVA ||
                                    SdkExtensions.getExtensionVersion(Build.VERSION_CODES.R) >= 15)
                        ) {
                            MediaStore.openAssetFileDescriptor(contentResolver, uri, "r", signal)
                        } else {
                            contentResolver.openAssetFileDescriptor(uri, "r", signal)
                        }
                    } catch (error: CancellationException) {
                        throw error
                    } catch (error: OperationCanceledException) {
                        throw CancellationException("External URI open cancelled", error)
                    } catch (error: SecurityException) {
                        throw DeviceMediaException.ExternalUriAccessDenied(uri, error)
                    } catch (error: Exception) {
                        throw DeviceMediaException.OsError(
                            "Failed to open external URI: ${error.message}",
                            error,
                        )
                    } finally {
                        finishWatching()
                    }
                if (afd == null) {
                    throw DeviceMediaException.InvalidInput(
                        "Provider returned null descriptor for URI"
                    )
                }
                try {
                    if (signal.isCanceled) {
                        throw CancellationException("External URI open cancelled")
                    }
                    val classification = classifyAssetDescriptor(afd)
                    if (classification.isWholeSeekableFile) {
                        val pfd = afd.parcelFileDescriptor
                        val size = pfd.statSize
                        if (size <= 0L) {
                            throw DeviceMediaException.EmptyMedia("external URI")
                        }
                        return@withCancellationWatcher block(
                            OpenedExternalDescriptor(
                                uri = uri,
                                descriptor = pfd,
                                lengthBytes = size,
                                wasSpooledToStaging = false,
                            )
                        )
                    }
                    if (!requireSeekableWholeFile && !classification.hasExactSubrange) {
                        return@withCancellationWatcher block(
                            OpenedExternalDescriptor(
                                uri = uri,
                                descriptor = afd.parcelFileDescriptor,
                                lengthBytes = afd.declaredLength,
                                wasSpooledToStaging = false,
                            )
                        )
                    }
                    withStagedDescriptor(
                        staging,
                        afd,
                        classification,
                        "external",
                        accessDenied = { DeviceMediaException.ExternalUriAccessDenied(uri, it) },
                    ) { staged, copied ->
                        block(
                            OpenedExternalDescriptor(
                                uri = uri,
                                descriptor = staged,
                                lengthBytes = copied,
                                wasSpooledToStaging = true,
                            )
                        )
                    }
                } finally {
                    afd.close()
                }
            }
        }
}

internal data class DescriptorClassification(
    val isWholeSeekableFile: Boolean,
    val hasExactSubrange: Boolean,
    val expectedSpoolLength: Long?,
)

internal fun classifyAssetDescriptor(afd: AssetFileDescriptor): DescriptorClassification {
    val startOffset = afd.startOffset
    if (startOffset < 0L) {
        throw DeviceMediaException.InvalidInput("Negative descriptor startOffset=$startOffset")
    }
    val declared = afd.declaredLength
    if (declared == 0L) {
        throw DeviceMediaException.EmptyMedia("declaredLength=0")
    }

    val statSize = afd.parcelFileDescriptor.statSize
    val isSeekable = statSize >= 0L
    if (isSeekable) {
        if (statSize == 0L) {
            throw DeviceMediaException.EmptyMedia("statSize=0")
        }
        if (startOffset >= statSize) {
            if (declared > 0L) {
                throw DeviceMediaException.LengthMismatch(
                    expectedBytes = declared,
                    actualBytes = 0L,
                )
            }
            throw DeviceMediaException.EmptyMedia("startOffset=$startOffset >= statSize=$statSize")
        }
        val availableRemainder = statSize - startOffset
        if (declared > availableRemainder) {
            throw DeviceMediaException.LengthMismatch(
                expectedBytes = declared,
                actualBytes = availableRemainder,
            )
        }
        val hasExactSubrange = startOffset > 0L || (declared >= 0L && declared < availableRemainder)
        val expectedSpoolLength =
            when {
                declared > 0L -> declared
                startOffset > 0L -> availableRemainder
                else -> statSize
            }
        return DescriptorClassification(
            isWholeSeekableFile = !hasExactSubrange,
            hasExactSubrange = hasExactSubrange,
            expectedSpoolLength = expectedSpoolLength,
        )
    }

    val hasExactSubrange = startOffset > 0L || declared > 0L
    return DescriptorClassification(
        isWholeSeekableFile = false,
        hasExactSubrange = hasExactSubrange,
        expectedSpoolLength = declared.takeIf { it > 0L },
    )
}

internal suspend fun <T> withStagedDescriptor(
    staging: StagingArea,
    source: AssetFileDescriptor,
    classification: DescriptorClassification,
    filename: String,
    accessDenied: (SecurityException) -> DeviceMediaException,
    verifySource: () -> Unit = {},
    block: suspend (ParcelFileDescriptor, Long) -> T,
): T {
    val directory = staging.allocateExportDirectorySync(UUID.randomUUID().toString())
    try {
        val file = File(directory, filename)
        val copied: Long
        val descriptor =
            try {
                copied =
                    source.createInputStream().use { input ->
                        withCancellationWatcher { signal, finishWatching ->
                            signal.setOnCancelListener {
                                try {
                                    input.close()
                                } catch (_: IOException) {
                                    // Cancellation already owns this stream.
                                }
                            }
                            try {
                                val count =
                                    copyBoundedStreamToFile(
                                        staging,
                                        input,
                                        file,
                                        classification.expectedSpoolLength,
                                    )
                                currentCoroutineContext().ensureActive()
                                verifySource()
                                count
                            } finally {
                                finishWatching()
                            }
                        }
                    }
                file.setReadOnly()
                ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
            } catch (error: IOException) {
                currentCoroutineContext().ensureActive()
                if (isStorageFullError(error)) throw DeviceMediaException.StorageFull(error)
                throw DeviceMediaException.OsError("Failed to stage media", error)
            } catch (error: SecurityException) {
                currentCoroutineContext().ensureActive()
                throw accessDenied(error)
            }
        return descriptor.use {
            currentCoroutineContext().ensureActive()
            block(it, copied)
        }
    } finally {
        staging.removeExportDirectorySync(directory)
    }
}

private suspend fun copyBoundedStreamToFile(
    staging: StagingArea,
    inputStream: InputStream,
    targetFile: File,
    expectedExactLength: Long?,
): Long {
    if (expectedExactLength != null && expectedExactLength <= 0L) {
        throw DeviceMediaException.EmptyMedia("declaredLength=$expectedExactLength")
    }
    staging.verifyDiskHeadroomSync(expectedExactLength ?: 0L)

    var copied = 0L
    var sinceHeadroomCheck = 0L
    var consecutiveZeroReads = 0
    val buffer = ByteArray(SPOOL_COPY_BUFFER_BYTES)
    FileOutputStream(targetFile).use { output ->
        while (true) {
            currentCoroutineContext().ensureActive()
            val toRead =
                if (expectedExactLength != null) {
                    minOf(buffer.size.toLong(), expectedExactLength - copied).toInt()
                } else {
                    buffer.size
                }
            if (toRead <= 0) break
            val read = inputStream.read(buffer, 0, toRead)
            if (read < 0) break
            if (read == 0) {
                consecutiveZeroReads += 1
                if (consecutiveZeroReads >= MAX_CONSECUTIVE_ZERO_READS) {
                    throw DeviceMediaException.OsError(
                        "Provider stream repeatedly returned 0 bytes"
                    )
                }
                continue
            }
            consecutiveZeroReads = 0
            copied += read
            sinceHeadroomCheck += read
            if (sinceHeadroomCheck >= StagingArea.HEADROOM_CHECK_INTERVAL_BYTES) {
                staging.verifyDiskHeadroomSync(read.toLong())
                sinceHeadroomCheck = 0L
            }
            output.write(buffer, 0, read)
        }
        output.flush()
    }
    if (copied <= 0L) {
        throw DeviceMediaException.EmptyMedia("stream delivered 0 bytes")
    }
    if (expectedExactLength != null && copied != expectedExactLength) {
        throw DeviceMediaException.LengthMismatch(expectedExactLength, copied)
    }
    return copied
}

private const val SPOOL_COPY_BUFFER_BYTES: Int = 64 * 1024
