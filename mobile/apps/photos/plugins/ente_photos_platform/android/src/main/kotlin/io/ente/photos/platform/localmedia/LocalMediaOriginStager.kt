package io.ente.photos.platform.localmedia

import android.content.ContentResolver
import android.os.Build
import android.provider.MediaStore
import androidx.annotation.RequiresApi
import java.io.File
import java.io.FileOutputStream

/**
 * Stages a MediaStore asset to an app-private file via [ContentResolver] when
 * direct POSIX access to the underlying path fails with EACCES under FUSE.
 */
internal class LocalMediaOriginStager(
    private val contentResolver: ContentResolver,
) {
    private val uriResolver = MediaStoreUriResolver(contentResolver)

    @RequiresApi(Build.VERSION_CODES.R)
    fun stageOriginFile(localId: String, targetPath: String): String {
        val uri = uriResolver.resolve(listOf(localId), includeTrashed = false)
            .existing.firstOrNull()?.uri
            ?: throw IllegalStateException("MediaStore asset not found for localID=$localId")
        val originalUri = MediaStore.setRequireOriginal(uri)
        val targetFile = File(targetPath)
        try {
            val inputStream = contentResolver.openInputStream(originalUri)
                ?: throw IllegalStateException(
                    "ContentResolver returned null input stream for localID=$localId",
                )
            targetFile.parentFile?.mkdirs()
            inputStream.use { input ->
                FileOutputStream(targetFile).use { output ->
                    input.copyTo(output)
                }
            }
            return targetFile.absolutePath
        } catch (error: Exception) {
            targetFile.delete()
            throw error
        }
    }
}
