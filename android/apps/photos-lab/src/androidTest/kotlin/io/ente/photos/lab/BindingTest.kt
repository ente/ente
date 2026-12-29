package io.ente.photos.lab

import androidx.test.platform.app.InstrumentationRegistry
import io.ente.localmedia.bindings.AndroidIdentity
import io.ente.localmedia.bindings.AssetAvailability
import io.ente.localmedia.bindings.AssetLocator
import io.ente.localmedia.bindings.MediaType
import io.ente.localmedia.bindings.PlaybackStyle
import io.ente.localmedia.bindings.RustLocalGalleryStore
import io.ente.localmedia.bindings.ScanCompletionOutcome
import io.ente.localmedia.bindings.ScanKind
import io.ente.localmedia.bindings.ScannedAsset
import io.ente.localmedia.bindings.SourceKind
import io.ente.localmedia.bindings.UnseenPolicy
import java.io.File
import java.util.UUID
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class BindingTest {
    @Test
    fun testExternalLoginStoreAndLocalGalleryStoreRoundTrip() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val app = context.applicationContext as PhotosLab

        LocalGalleryRoots.selectedLoginId(app.accounts)

        val tempDir = File(context.noBackupFilesDir, "binding-test-${UUID.randomUUID()}")
        try {
            val store =
                RustLocalGalleryStore.openOrReset(File(tempDir, "local_gallery.db").absolutePath)
            val id = store.identity()
            assertTrue(id.storeId.isNotEmpty())
            assertEquals(1L, id.schemaVersion)

            val ticket =
                store.beginScan(
                    scopeKey = "external_primary",
                    sourceKind = SourceKind.MEDIA_STORE,
                    scanId = "scan-1",
                    kind = ScanKind.FULL,
                    mediaStoreVersion = "v1",
                    nowUs = 1000L,
                )
            val batch =
                listOf(
                    sampleAndroidAsset(10L, 100L, "IMG_10.jpg", 10_000L),
                    sampleAndroidAsset(20L, 101L, "IMG_20.jpg", 20_000L),
                )
            val report = store.applyAssetBatch(ticket, batch)
            assertEquals(2UL, report.upserted)

            val completed =
                store.completeScan(
                    ticket,
                    ScanCompletionOutcome.FullCompleted(
                        checkpointBlob = "cp-1".toByteArray(),
                        unseenPolicy = UnseenPolicy.MARK_DELETED_OR_HIDDEN,
                        mediaStoreVersion = "v1",
                        androidAlbums = emptyList(),
                        completedAtUs = 2000L,
                    ),
                )
            assertTrue(completed.checkpointAdvanced)

            val page = store.queryVisiblePage("external_primary", null, 10u)
            assertEquals(2, page.items.size)
            val item20 = page.items.first { it.displayName == "IMG_20.jpg" }
            assertTrue(store.checkAssetVisible(item20.sourceId, item20.visibilityEpoch))

            val beforeNarrow = store.changesSince(id.storeId, 0L, 10u).maxChangeSeq
            val newEpoch =
                store.notifyPermissionNarrowed("external_primary", SourceKind.MEDIA_STORE, 3000L)
            assertEquals(item20.visibilityEpoch + 1L, newEpoch)
            assertTrue(store.queryVisiblePage("external_primary", null, 10u).items.isEmpty())
            assertTrue(store.listAlbums("external_primary").isEmpty())
            assertFalse(store.checkAssetVisible(item20.sourceId, item20.visibilityEpoch))
            val delta = store.changesSince(id.storeId, beforeNarrow, 10u)
            assertEquals(1, delta.scopes.size)
            assertEquals("external_primary", delta.scopes[0].scopeKey)
            assertEquals(newEpoch, delta.scopes[0].visibilityEpoch)
            assertFalse(delta.scopes[0].isVisible)
        } finally {
            tempDir.deleteRecursively()
        }
    }

    private fun sampleAndroidAsset(
        mediaStoreId: Long,
        genAdded: Long,
        name: String,
        captureUs: Long,
    ): ScannedAsset =
        ScannedAsset(
            locator =
                AssetLocator.MediaStore(
                    identity = AndroidIdentity("external_primary", mediaStoreId, genAdded)
                ),
            mediaType = MediaType.IMAGE,
            subtypesMask = 0L,
            playbackStyle = PlaybackStyle.UNKNOWN,
            sourceType = 0L,
            isIcloudShared = false,
            isHidden = false,
            isFavorite = false,
            isDrm = false,
            captureTimeUs = captureUs,
            modifiedAtUs = captureUs,
            addedAtUs = captureUs,
            pixelW = 4000,
            pixelH = 3000,
            orientation = 0,
            durationMs = null,
            captureFpsMilli = null,
            relativePath = "DCIM/Camera/",
            mimeType = "image/jpeg",
            documentId = null,
            originalDocumentId = null,
            instanceId = null,
            revisionStamp = null,
            generationModified = genAdded,
            burstId = null,
            representsBurst = false,
            hasAdjustments = false,
            displayName = name,
            sizeBytes = 123_456L,
            cloudId = null,
            availability = AssetAvailability.AVAILABLE,
        )
}
