package io.ente.photos.lab

import android.Manifest
import android.content.ContentValues
import android.graphics.Bitmap
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import androidx.test.platform.app.InstrumentationRegistry
import io.ente.localmedia.bindings.RustLocalGalleryStore
import io.ente.localmedia.bindings.TimelineCursor
import java.io.File
import java.util.UUID
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class LocalGallerySyncTest {
    @Test
    fun resumeReconcilesMissedDeletionAndRestoresUnchangedPhotosAfterQuarantine() = runBlocking {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val context = instrumentation.targetContext
        val library = (context.applicationContext as PhotosLab).deviceMedia
        val permissions =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                listOf(Manifest.permission.READ_MEDIA_IMAGES, Manifest.permission.READ_MEDIA_VIDEO)
            } else {
                listOf(Manifest.permission.READ_EXTERNAL_STORAGE)
            }
        for (permission in permissions) {
            instrumentation.uiAutomation.grantRuntimePermission(context.packageName, permission)
        }

        val tag = "sync-" + UUID.randomUUID()
        val dir = File(context.noBackupFilesDir, tag)
        val resolver = context.contentResolver
        val volume = MediaStore.VOLUME_EXTERNAL_PRIMARY
        val added = mutableListOf<Uri>()
        fun add(name: String): Uri {
            val values =
                ContentValues().apply {
                    put(MediaStore.MediaColumns.DISPLAY_NAME, "$tag-$name.jpg")
                    put(MediaStore.MediaColumns.MIME_TYPE, "image/jpeg")
                }
            val uri =
                checkNotNull(resolver.insert(MediaStore.Images.Media.getContentUri(volume), values))
            added.add(uri)
            checkNotNull(resolver.openOutputStream(uri)).use {
                Bitmap.createBitmap(1, 1, Bitmap.Config.ARGB_8888)
                    .compress(Bitmap.CompressFormat.JPEG, 90, it)
            }
            return uri
        }

        try {
            RustLocalGalleryStore.openOrReset(File(dir, "gallery.db").absolutePath).use { store ->
                fun visibleNames(): List<String> {
                    val names = mutableListOf<String>()
                    var cursor: TimelineCursor? = null
                    do {
                        val page = store.queryVisiblePage(volume, cursor, 500u)
                        names.addAll(
                            page.items.mapNotNull { it.displayName }.filter { it.startsWith(tag) }
                        )
                        cursor = page.nextCursor
                    } while (cursor != null)
                    return names.sorted()
                }

                add("kept")
                val removed = add("removed")
                AndroidLocalGallerySync(store, library).syncAllVolumes()
                assertEquals(listOf("$tag-kept.jpg", "$tag-removed.jpg"), visibleNames())

                assertEquals(1, resolver.delete(removed, null, null))
                added.remove(removed)
                val resumed = AndroidLocalGallerySync(store, library)
                val metrics = resumed.syncAllVolumes()
                assertTrue(metrics.hardDeleted >= 1)
                assertEquals(listOf("$tag-kept.jpg"), visibleNames())

                resumed.notifyPermissionNarrowedOrRevoked()
                assertEquals(emptyList<String>(), visibleNames())
                AndroidLocalGallerySync(store, library).syncAllVolumes()
                assertEquals(listOf("$tag-kept.jpg"), visibleNames())
            }
        } finally {
            for (uri in added) resolver.delete(uri, null, null)
            dir.deleteRecursively()
        }
    }
}
