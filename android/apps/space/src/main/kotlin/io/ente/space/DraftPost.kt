package io.ente.space

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import io.ente.space.bindings.NewPhoto
import io.ente.space.bindings.NewVideo
import java.io.File
import java.util.UUID
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

internal interface ClipExporter {
    // Gives the length of the clip it wrote.
    suspend fun export(
        source: ClipSource,
        edit: ClipEdit,
        file: File,
        onProgress: (Float) -> Unit,
    ): Int

    suspend fun cover(file: File, atMs: Long): NewPhoto
}

internal enum class Posting {
    No,
    Underway,
    Done,
}

internal class DraftClip(val source: ClipSource, val edit: ClipEdit, val file: File) {
    var load by mutableStateOf(Load.Loading)
    var progress by mutableFloatStateOf(0f)
    var problem by mutableIntStateOf(0)
    var exportedMs: Int? = null
    var job: Job? = null

    fun drop() {
        job?.cancel()
        file.delete()
    }
}

internal class DraftPost(
    private val model: SpaceModel,
    private val scope: CoroutineScope,
    private val exporter: ClipExporter,
    private val folder: File,
) {
    // Pictures and clips, a clip under the picture that covers it.
    val photos = mutableStateListOf<String>()
    var caption by mutableStateOf("")

    var posting by mutableStateOf(Posting.No)
        private set

    private val clips = mutableStateMapOf<String, DraftClip>()
    private val picks = mutableListOf<String>()
    private var request = UUID.randomUUID().toString()
    private var sent: Pair<List<String>, String>? = null
    private var sending: Deferred<Boolean>? = null

    val isPrepared
        get() = clips.values.all { it.load == Load.Ready }

    // The first clip that holds the post up, a failed one before one that is still being prepared.
    val unprepared: String?
        get() =
            photos.firstOrNull { clips[it]?.load == Load.Failed }
                ?: photos.firstOrNull { clips[it]?.load == Load.Loading }

    fun clip(id: String): DraftClip? = clips[id]

    fun add(photo: NewPhoto) {
        photos += pick(photo)
    }

    // Starts preparing it at once. `cover` stands in until the clip has one of its own.
    fun add(cover: NewPhoto, source: ClipSource, edit: ClipEdit) {
        val clip = DraftClip(source, edit, newFile())
        val id = pick(cover)
        clips[id] = clip
        photos += id
        prepare(id)
    }

    fun edit(id: String, cover: NewPhoto, edit: ClipEdit) {
        val before = clips.remove(id) ?: return
        val isCut = before.exportedMs != null && before.edit.cutsLike(edit)
        val clip = DraftClip(before.source, edit, if (isCut) before.file else newFile())
        before.job?.cancel()
        if (isCut) clip.exportedMs = before.exportedMs else before.file.delete()
        val next = pick(cover)
        clips[next] = clip
        photos[photos.indexOf(id)] = next
        prepare(next)
    }

    fun prepare(id: String) {
        val clip = clips.getValue(id)
        clip.load = Load.Loading
        clip.job = scope.launch {
            try {
                val ms =
                    clip.exportedMs
                        ?: exporter.export(clip.source, clip.edit, clip.file) { clip.progress = it }
                clip.exportedMs = ms
                val cover = exporter.cover(clip.file, clip.edit.coverIn(ms))
                model.repick(id, cover.copy(video = NewVideo(clip.file.path, ms.toUInt())))
                clip.load = Load.Ready
            } catch (failure: ClipException) {
                clip.problem = failure.line
                clip.load = Load.Failed
            }
        }
    }

    fun remove(id: String) {
        photos -= id
        clips.remove(id)?.drop()
    }

    // Goes on after its composer has closed.
    fun send() {
        posting = Posting.Underway
        scope.launch { posting = if (publish()) Posting.Done else Posting.No }
    }

    suspend fun publish(): Boolean {
        val sending = model.publish(photos.toList(), caption, request())
        this.sending = sending
        return sending.await()
    }

    // A post that is still on its way reads its clips until it is done.
    fun discard() {
        for (clip in clips.values) clip.job?.cancel()
        val files = clips.values.map { it.file }
        val sending = sending
        if (sending == null) files.forEach(File::delete)
        else sending.invokeOnCompletion { files.forEach(File::delete) }
        model.dropPicks(picks)
    }

    private fun pick(photo: NewPhoto) = model.pick(photo).also { picks += it }

    private fun newFile() = File(folder, "${UUID.randomUUID()}.mp4")

    // The server keeps one post for each request, so the same draft can be sent again safely. An
    // edited one is a different post.
    private fun request(): String {
        val post = photos.toList() to caption.trim()
        if (sent != null && sent != post) request = UUID.randomUUID().toString()
        sent = post
        return request
    }
}
