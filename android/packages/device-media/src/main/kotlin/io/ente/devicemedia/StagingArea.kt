package io.ente.devicemedia

import android.app.Application
import android.content.Context
import android.os.StatFs
import java.io.File
import java.io.FileOutputStream
import java.lang.ref.WeakReference
import java.nio.file.Files
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext

public data class StagingConfiguration(
    public val minFreeDiskHeadroomBytes: Long = 256L * 1024L * 1024L
)

public data class AcceptedImportRecord(
    public val importId: String,
    public val scope: AccessScopeId,
    public val file: File,
    public val byteCount: Long,
    public val originalFilename: String?,
)

public class StagingArea
private constructor(
    private val rootDirectoryProvider: () -> File,
    public val minFreeDiskHeadroomBytes: Long,
    private val ioDispatcher: CoroutineDispatcher = Dispatchers.IO,
) {
    public val rootDirectory: File by
        lazy(LazyThreadSafetyMode.SYNCHRONIZED) { rootDirectoryProvider() }
    public val leasesDirectory: File
        get() = File(rootDirectory, "leases")

    public val importsDirectory: File
        get() = File(rootDirectory, "imports")

    private val currentRunDirName: String = "$RUN_PREFIX${UUID.randomUUID()}"
    private val currentRunDirectory: File
        get() = File(leasesDirectory, currentRunDirName)

    private val hasReclaimedPriorRuns = AtomicBoolean(false)

    public suspend fun reclaimPriorRunsOnce(): Int =
        withContext(ioDispatcher) { reclaimPriorRunsOnceSync() }

    /** Caller must persist (importId, scope) first. Refuses to overwrite existing imports. */
    public suspend fun acceptImport(
        importId: String,
        source: MediaSaveSource,
        scope: AccessScopeId,
        originalFilename: String? = null,
    ): AcceptedImportRecord =
        withContext(ioDispatcher) {
            validateImportId(importId)
            if (!importsDirectory.exists() && !importsDirectory.mkdirs()) {
                throw DeviceMediaException.OsError(
                    "Could not create imports directory: ${importsDirectory.absolutePath}"
                )
            }
            val expectedLength = source.expectedByteCount()
            if (expectedLength != null && expectedLength <= 0L) {
                throw DeviceMediaException.EmptyMedia("import expectedByteCount=$expectedLength")
            }
            verifyDiskHeadroomSync(expectedLength ?: 0L)

            val importDir = File(importsDirectory, importId)
            if (!importDir.mkdir()) {
                if (importDir.exists()) {
                    throw DeviceMediaException.InvalidInput(
                        "Accepted import already exists for importId=$importId"
                    )
                }
                throw DeviceMediaException.OsError(
                    "Could not create exclusive import directory: ${importDir.absolutePath}"
                )
            }
            val ext = boundedExtension(originalFilename ?: source.hintFilename())
            val destFile = File(importDir, if (ext.isEmpty()) "input" else "input.$ext")
            val partialFile = File(importDir, ".partial-${UUID.randomUUID()}")

            var committed = false
            try {
                File(importDir, IMPORT_SCOPE_FILENAME).writeText(scope.rawValue)
                val copied =
                    source.openFreshStream().use { input ->
                        var total = 0L
                        var sinceHeadroomCheck = 0L
                        var consecutiveZeroReads = 0
                        val buffer = ByteArray(COPY_BUFFER_BYTES)
                        FileOutputStream(partialFile).use { output ->
                            while (true) {
                                currentCoroutineContext().ensureActive()
                                val read = input.read(buffer)
                                if (read < 0) break
                                if (read == 0) {
                                    consecutiveZeroReads += 1
                                    if (consecutiveZeroReads >= MAX_CONSECUTIVE_ZERO_READS) {
                                        throw DeviceMediaException.OsError(
                                            "Import stream repeatedly returned 0 bytes"
                                        )
                                    }
                                    continue
                                }
                                consecutiveZeroReads = 0
                                total += read
                                sinceHeadroomCheck += read
                                if (sinceHeadroomCheck >= HEADROOM_CHECK_INTERVAL_BYTES) {
                                    verifyDiskHeadroomSync(read.toLong())
                                    sinceHeadroomCheck = 0L
                                }
                                if (expectedLength != null && total > expectedLength) {
                                    throw DeviceMediaException.LengthMismatch(expectedLength, total)
                                }
                                output.write(buffer, 0, read)
                            }
                            output.flush()
                            output.fd.sync()
                        }
                        total
                    }
                if (copied <= 0L) {
                    throw DeviceMediaException.EmptyMedia("import source produced 0 bytes")
                }
                if (expectedLength != null && copied != expectedLength) {
                    throw DeviceMediaException.LengthMismatch(expectedLength, copied)
                }
                partialFile.setReadOnly()
                if (!partialFile.renameTo(destFile)) {
                    throw DeviceMediaException.OsError(
                        "Could not finalize accepted import file: ${destFile.name}"
                    )
                }
                committed = true
                AcceptedImportRecord(
                    importId = importId,
                    scope = scope,
                    file = destFile,
                    byteCount = copied,
                    originalFilename = originalFilename,
                )
            } catch (error: CancellationException) {
                throw error
            } catch (error: DeviceMediaException) {
                throw error
            } catch (error: Exception) {
                if (isStorageFullError(error)) {
                    throw DeviceMediaException.StorageFull(error)
                }
                throw DeviceMediaException.OsError(
                    "Failed to accept import: ${error.message}",
                    error,
                )
            } finally {
                if (!committed) {
                    importDir.deleteRecursively()
                }
            }
        }

    public suspend fun findAcceptedImport(
        importId: String,
        scope: AccessScopeId,
    ): AcceptedImportRecord? =
        withContext(ioDispatcher) {
            validateImportId(importId)
            val importDir = File(importsDirectory, importId)
            if (!importDir.isDirectory) return@withContext null
            val storedScope = readStoredScopeSync(importDir)
            if (storedScope != scope.rawValue) return@withContext null
            val finalized = findFinalizedImportFileSync(importDir) ?: return@withContext null
            AcceptedImportRecord(
                importId = importId,
                scope = scope,
                file = finalized,
                byteCount = finalized.length(),
                originalFilename = null,
            )
        }

    public suspend fun retireAcceptedImport(
        importId: String,
        expectedScope: AccessScopeId? = null,
    ): Boolean =
        withContext(ioDispatcher) {
            validateImportId(importId)
            val importDir = File(importsDirectory, importId)
            if (!importDir.exists()) return@withContext false
            if (expectedScope != null) {
                val storedScope = readStoredScopeSync(importDir)
                if (storedScope != null) {
                    if (storedScope != expectedScope.rawValue) {
                        return@withContext false
                    }
                } else if (findFinalizedImportFileSync(importDir) != null) {
                    return@withContext false
                }
            }
            importDir.deleteRecursively()
        }

    internal fun allocateExportDirectorySync(exportId: String): File {
        reclaimPriorRunsOnceSync()
        ensureOwnedRunDirectorySync()
        verifyDiskHeadroomSync(0L)

        val exportDir = File(currentRunDirectory, exportId)
        if (!exportDir.mkdirs()) {
            throw DeviceMediaException.OsError(
                "Could not create export directory: ${exportDir.absolutePath}"
            )
        }
        return exportDir
    }

    internal fun removeExportDirectorySync(directory: File) {
        directory.deleteRecursively()
    }

    internal fun verifyDiskHeadroomSync(additionalBytes: Long) {
        val probe = if (rootDirectory.exists()) rootDirectory else rootDirectory.parentFile
        if (probe == null || !probe.exists()) return
        val available =
            try {
                StatFs(probe.absolutePath).availableBytes
            } catch (_: IllegalArgumentException) {
                return
            }
        val required = minFreeDiskHeadroomBytes + additionalBytes.coerceAtLeast(0L)
        if (available < required) {
            throw DeviceMediaException.StorageFull()
        }
    }

    private fun ensureOwnedRunDirectorySync() {
        if (!currentRunDirectory.exists() && !currentRunDirectory.mkdirs()) {
            throw DeviceMediaException.OsError(
                "Could not create staging run directory: ${currentRunDirectory.absolutePath}"
            )
        }
        val marker = File(currentRunDirectory, RUN_MARKER_FILENAME)
        if (!marker.isFile) {
            try {
                marker.createNewFile()
            } catch (error: Exception) {
                throw DeviceMediaException.OsError(
                    "Could not create staging run marker: ${marker.absolutePath}",
                    error,
                )
            }
            if (!marker.isFile) {
                throw DeviceMediaException.OsError(
                    "Could not verify staging run marker: ${marker.absolutePath}"
                )
            }
        }
    }

    private fun reclaimPriorRunsOnceSync(): Int {
        if (!hasReclaimedPriorRuns.compareAndSet(false, true)) {
            return 0
        }
        if (
            Files.isSymbolicLink(rootDirectory.toPath()) ||
                Files.isSymbolicLink(leasesDirectory.toPath())
        ) {
            return 0
        }
        val entries = leasesDirectory.listFiles() ?: return 0
        var removed = 0
        for (entry in entries) {
            if (isOwnedPriorRunDirectory(entry) && entry.deleteRecursively()) {
                removed += 1
            }
        }
        return removed
    }

    private fun isOwnedPriorRunDirectory(entry: File): Boolean {
        if (Files.isSymbolicLink(entry.toPath()) || !entry.isDirectory) return false
        val name = entry.name
        if (name == currentRunDirName || !name.startsWith(RUN_PREFIX)) return false
        val uuidSuffix = name.removePrefix(RUN_PREFIX)
        if (!isStrictUuid(uuidSuffix)) return false
        val marker = File(entry, RUN_MARKER_FILENAME)
        return !Files.isSymbolicLink(marker.toPath()) && marker.isFile
    }

    private fun readStoredScopeSync(importDir: File): String? {
        val scopeFile = File(importDir, IMPORT_SCOPE_FILENAME)
        if (!scopeFile.isFile) return null
        return try {
            scopeFile.readText()
        } catch (_: Exception) {
            null
        }
    }

    private fun findFinalizedImportFileSync(importDir: File): File? =
        importDir.listFiles()?.firstOrNull {
            it.isFile && !it.name.startsWith(".") && it.length() > 0L
        }

    public companion object {
        private const val RUN_PREFIX: String = "run-"
        private const val RUN_MARKER_FILENAME: String = ".ente-staging-run"
        private const val IMPORT_SCOPE_FILENAME: String = ".ente-import-scope"
        private const val MAX_IMPORT_ID_LENGTH: Int = 64
        private const val UUID_CANONICAL_LENGTH: Int = 36
        private const val COPY_BUFFER_BYTES: Int = 64 * 1024
        internal const val HEADROOM_CHECK_INTERVAL_BYTES: Long = 4L * 1024L * 1024L

        private const val MAX_PROCESS_DIR_LENGTH: Int = 200
        private const val TRUNCATED_PROCESS_PREFIX_LENGTH: Int = 130
        private const val HEX_DIGITS: String = "0123456789ABCDEF"
        private const val BYTE_MASK: Int = 0xFF
        private const val NIBBLE_SHIFT: Int = 4
        private const val NIBBLE_MASK: Int = 0x0F

        private val ownerLock = Any()
        private var ownerAppContext: WeakReference<Context>? = null
        private var processOwner: StagingArea? = null

        public fun sharedOwner(
            context: Context,
            configuration: StagingConfiguration = StagingConfiguration(),
            ioDispatcher: CoroutineDispatcher = Dispatchers.IO,
        ): StagingArea {
            val appContext = context.applicationContext
            return synchronized(ownerLock) {
                val existing = processOwner
                if (existing != null && ownerAppContext?.get() === appContext) {
                    existing
                } else {
                    val created =
                        StagingArea(
                            rootDirectoryProvider = {
                                File(
                                    File(appContext.noBackupFilesDir, "ente-device-media"),
                                    processDirectoryName(),
                                )
                            },
                            minFreeDiskHeadroomBytes =
                                configuration.minFreeDiskHeadroomBytes.coerceAtLeast(0L),
                            ioDispatcher = ioDispatcher,
                        )
                    ownerAppContext = WeakReference(appContext)
                    processOwner = created
                    created
                }
            }
        }

        /** Injective encoding so distinct Android process names never share a staging root. */
        internal fun processDirectoryName(
            rawProcessName: String? = runCatching { Application.getProcessName() }.getOrNull()
        ): String {
            val raw = rawProcessName?.takeIf { it.isNotEmpty() } ?: "default"
            val bytes = raw.toByteArray(Charsets.UTF_8)
            val encoded =
                buildString(bytes.size + 8) {
                    append("proc-v-")
                    for (b in bytes) {
                        val v = b.toInt() and BYTE_MASK
                        val ch = v.toChar()
                        val safe =
                            (v < 128) &&
                                (ch.isLetterOrDigit() || ch == '.' || ch == '-' || ch == '_')
                        if (safe) {
                            append(ch)
                        } else {
                            append('%')
                            append(HEX_DIGITS[v ushr NIBBLE_SHIFT])
                            append(HEX_DIGITS[v and NIBBLE_MASK])
                        }
                    }
                }
            if (encoded.length <= MAX_PROCESS_DIR_LENGTH) return encoded
            val digest = MessageDigest.getInstance("SHA-256").digest(bytes)
            val hex =
                buildString(digest.size * 2) {
                    for (b in digest) {
                        val v = b.toInt() and BYTE_MASK
                        append(HEX_DIGITS[v ushr NIBBLE_SHIFT])
                        append(HEX_DIGITS[v and NIBBLE_MASK])
                    }
                }
            val body = encoded.removePrefix("proc-v-").take(TRUNCATED_PROCESS_PREFIX_LENGTH)
            return "proc-h-$body-$hex"
        }

        internal fun validateImportId(importId: String) {
            val valid =
                importId.isNotEmpty() &&
                    importId.length <= MAX_IMPORT_ID_LENGTH &&
                    importId.all {
                        it.code < 128 && (it.isLetterOrDigit() || it == '-' || it == '_')
                    }
            if (!valid) {
                throw DeviceMediaException.InvalidInput(
                    "importId must be 1..$MAX_IMPORT_ID_LENGTH ASCII alphanumeric, '-' or '_' characters"
                )
            }
        }

        internal fun isStrictUuid(raw: String): Boolean {
            if (raw.length != UUID_CANONICAL_LENGTH) return false
            return try {
                UUID.fromString(raw).toString().equals(raw, ignoreCase = true)
            } catch (_: IllegalArgumentException) {
                false
            }
        }

        internal fun boundedExtension(filename: String?): String {
            if (filename.isNullOrBlank()) return ""
            val dot = filename.lastIndexOf('.')
            if (dot < 0 || dot == filename.length - 1) return ""
            return filename
                .substring(dot + 1)
                .filter { it.code < 128 && it.isLetterOrDigit() }
                .take(16)
        }
    }
}
