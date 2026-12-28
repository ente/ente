package io.ente.space

import io.ente.space.bindings.NewPhoto
import java.io.File
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class DraftClipTest {
    @get:Rule val folder = TemporaryFolder()

    private val model = SpaceModel(emptySet()) {}
    private val exporter = FakeExporter()
    private val source =
        ClipSource("content://clip", durationMs = 60_000, 1920, 1080, hasSound = true)
    private val edit = ClipEdit(source.durationMs, rules = testLimits)
    private val cover = NewPhoto(byteArrayOf(1), 960, 540, null)
    private val draft by lazy {
        DraftPost(
            model,
            CoroutineScope(SupervisorJob() + Dispatchers.Unconfined),
            exporter,
            folder.root,
        )
    }

    private fun files() = folder.root.list().orEmpty().size

    @Test
    fun thePostWaitsForEveryClip() {
        draft.add(cover)
        assertTrue(draft.isPrepared)
        val gate = CompletableDeferred<Unit>()
        exporter.gate = gate
        draft.add(cover, source, edit)
        val clip = checkNotNull(draft.clip(draft.photos[1]))
        assertFalse(draft.isPrepared)
        assertEquals(0.5f, clip.progress)
        gate.complete(Unit)
        assertTrue(draft.isPrepared)
        assertEquals(1, files())
    }

    @Test
    fun aClipThatFailsCanBePreparedAgain() {
        exporter.failure = ClipException(R.string.clip_failed)
        draft.add(cover, source, edit)
        val id = draft.photos.single()
        assertEquals(Load.Failed, draft.clip(id)?.load)
        assertEquals(R.string.clip_failed, draft.clip(id)?.problem)
        assertFalse(draft.isPrepared)
        exporter.failure = null
        draft.prepare(id)
        assertTrue(draft.isPrepared)
    }

    @Test
    fun anotherCoverKeepsTheExportAndAnotherCutReplacesIt() {
        draft.add(cover)
        draft.add(cover, source, edit)
        draft.add(cover)
        val first = draft.photos[1]
        draft.edit(first, cover, edit.coveredAt(4_000))
        val second = draft.photos[1]
        assertTrue(first != second && draft.photos.size == 3)
        assertEquals(1, exporter.exports)
        assertEquals(listOf(0L, 4_000L), exporter.covers)

        draft.edit(second, cover, edit.movedTo(10_000).coveredAt(12_000))
        assertEquals(2, exporter.exports)
        assertEquals(2_000L, exporter.covers.last())
        assertTrue(draft.isPrepared)
        assertEquals(1, files())
    }

    @Test
    fun removingAClipStopsItsExportAndDeletesItsFile() {
        exporter.gate = CompletableDeferred()
        draft.add(cover, source, edit)
        assertEquals(1, files())
        val clip = checkNotNull(draft.clip(draft.photos.single()))
        draft.remove(draft.photos.single())
        assertTrue(clip.job?.isCancelled == true)
        assertEquals(0, files())
        assertTrue(draft.isPrepared && draft.photos.isEmpty())
    }

    @Test
    fun discardingADraftDeletesItsFiles() {
        draft.add(cover, source, edit)
        draft.add(cover, source, edit)
        assertEquals(2, files())
        draft.discard()
        assertEquals(0, files())
    }

    private class FakeExporter : ClipExporter {
        var gate: CompletableDeferred<Unit>? = null
        var failure: ClipException? = null
        var exports = 0
        val covers = mutableListOf<Long>()

        override suspend fun export(
            source: ClipSource,
            edit: ClipEdit,
            file: File,
            onProgress: (Float) -> Unit,
        ): Int {
            exports += 1
            file.writeText("clip")
            onProgress(0.5f)
            gate?.await()
            failure?.let { throw it }
            return edit.lengthMs.toInt()
        }

        override suspend fun cover(file: File, atMs: Long): NewPhoto {
            covers += atMs
            return NewPhoto(byteArrayOf(2), 960, 540, null)
        }
    }
}
