package io.ente.photos.lab

import androidx.test.platform.app.InstrumentationRegistry
import io.ente.localmedia.bindings.RustLocalGalleryStore
import java.io.File
import java.util.UUID
import org.junit.Assert.assertTrue
import org.junit.Test

class BindingTest {
    @Test
    fun testAccountAndLocalGalleryBindings() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val app = context.applicationContext as PhotosLab
        app.accounts.rustStore.snapshot()

        val dir = File(context.noBackupFilesDir, "binding-test-${UUID.randomUUID()}")
        try {
            val db = File(dir, "local_gallery.db")
            RustLocalGalleryStore.openOrReset(db.absolutePath).use { store ->
                assertTrue(store.identity().storeId.isNotEmpty())
            }
        } finally {
            dir.deleteRecursively()
        }
    }
}
