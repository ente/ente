package io.ente.photos.lab

import android.content.Context
import io.ente.localmedia.bindings.RustLocalGalleryStore
import java.io.File

internal object LocalGalleryRoots {
    fun ensureLocalDirectory(context: Context): File {
        val dir = File(context.noBackupFilesDir, "local")
        check(dir.exists() || dir.mkdirs()) { "Unable to create local gallery root: ${dir.path}" }
        return dir
    }

    fun openLocalGalleryStore(context: Context): RustLocalGalleryStore {
        val dbFile = File(ensureLocalDirectory(context), "local_gallery.db")
        return RustLocalGalleryStore.openOrReset(dbFile.absolutePath)
    }
}
