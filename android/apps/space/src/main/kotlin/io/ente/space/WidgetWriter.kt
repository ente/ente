package io.ente.space

import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.unit.IntSize
import io.ente.space.bindings.SpaceException
import io.ente.space.ui.FaceNeutral
import io.ente.space.ui.FacePhoto
import io.ente.space.ui.WidgetFace
import io.ente.space.ui.photoFace
import io.ente.space.ui.widgetFace
import java.io.IOException
import java.time.Duration
import java.time.Instant
import java.util.UUID
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.withContext

private val GoodFor = Duration.ofHours(24)
private val RenewAfter = Duration.ofHours(6)

internal const val WidgetAvatar = "avatar"

internal fun widgetPhoto(position: Int) = "photo$position"

internal sealed interface WidgetContent {
    data class Note(val text: String) : WidgetContent

    // Everything that shows, so that two of these are the same when the widget would be. Only the
    // tap, which stands for this one publication, is always another.
    data class Post(
        val id: String,
        val authorID: String,
        val name: String,
        val username: String,
        val author: String,
        val avatarID: String,
        val pictures: List<String>,
        val videos: List<Boolean>,
        val isAlbum: Boolean,
        val postedAt: Long,
        val tap: String = "",
    ) : WidgetContent
}

internal sealed interface Published {
    data object Nothing : Published

    data object Expired : Published

    class Current(val content: WidgetContent, val expires: Instant) : Published
}

// What the rules below need from Android.
internal interface WidgetHost {
    // Goes up when the first widget is added.
    val pins: Flow<Int>
    val stacks: Boolean
    val screen: IntSize

    fun isPinned(): Boolean

    fun text(line: Int): String

    fun published(): Published

    suspend fun publish(content: WidgetContent, files: Map<String, ByteArray>, expires: Instant)

    suspend fun renew(expires: Instant)

    suspend fun revoke()

    suspend fun draw(firstCard: Boolean)

    // Null when it did not load.
    suspend fun jpeg(id: String, pixels: Int): ByteArray?
}

internal fun runsOutSoon(expires: Instant, now: Instant): Boolean =
    now > expires - GoodFor + RenewAfter

internal class WidgetWriter(private val host: WidgetHost) {
    private data class Wanted(val face: WidgetFace, val chosen: Set<String>, val answers: Int)

    suspend fun follow(model: SpaceModel) {
        // Nothing is written while there is no widget, so the first one asks for it.
        combine(snapshotFlow { wanted(model) }.filterNotNull(), host.pins) { wanted, _ -> wanted }
            .collectLatest { write(model, it) }
    }

    // Nothing observes the model without the app on screen.
    suspend fun update(model: SpaceModel) {
        wanted(model)?.let { write(model, it) }
    }

    suspend fun revoke() {
        try {
            change { host.revoke() }
        } catch (_: IOException) {}
    }

    suspend fun redraw() = host.draw(firstCard = false)

    // Stopped between the two, the Home Screen would keep what is no longer published, and the next
    // time round would find nothing left to do.
    private suspend fun change(firstCard: Boolean = false, work: suspend () -> Unit) =
        withContext(NonCancellable) {
            work()
            host.draw(firstCard)
        }

    private fun wanted(model: SpaceModel): Wanted? =
        if (model.opening != Load.Ready) null
        else Wanted(widgetFace(model, model.widgetIDs), model.widgetIDs, model.refreshes)

    // Whatever goes wrong, what is already published stays.
    private suspend fun write(model: SpaceModel, wanted: Wanted) {
        if (!host.isPinned()) return
        try {
            val published = host.published()
            val shown = (published as? Published.Current)?.content as? WidgetContent.Post
            val isByChosen = shown != null && shown.authorID in wanted.chosen
            // Saved content does not prove that its author still shares it, so showing it again
            // must not renew what is already published.
            val isSaved = wanted.answers == 0
            if (isSaved && (published == Published.Expired || isByChosen)) return
            val face =
                if (shown != null && isByChosen) settled(model, wanted.face, published, shown)
                else wanted.face
            when (face) {
                null -> {}
                is FacePhoto -> publish(face, published, shown, isByChosen)
                is FaceNeutral ->
                    if (face.line != R.string.widget_select) publish(face.line, published)
                    else if (published != Published.Nothing) revoke()
            }
        } catch (_: IOException) {}
    }

    // The first page of the feed can hold nothing by anyone who is chosen. Then what is published
    // stays for as long as its author still shares it, which is only asked when it is due to be
    // renewed. Null when there is nothing to change.
    private suspend fun settled(
        model: SpaceModel,
        face: WidgetFace,
        published: Published.Current,
        shown: WidgetContent.Post,
    ): WidgetFace? {
        if ((face as? FaceNeutral)?.line != R.string.widget_empty) return face
        if (!runsOutSoon(published.expires, Instant.now())) return null
        val post =
            try {
                model.fetchPost(shown.authorID, shown.id)
            } catch (_: SpaceException) {
                return null
            }
        return if (post == null || post.unavailable) face else photoFace(model, post)
    }

    private suspend fun publish(line: Int, published: Published) {
        val content = WidgetContent.Note(host.text(line))
        if (!isUpToDate(published, content)) publish(content, emptyMap())
    }

    private suspend fun publish(
        face: FacePhoto,
        published: Published,
        shown: WidgetContent.Post?,
        isByChosen: Boolean,
    ) {
        val post = face.post
        val ids = widgetPictures(post, host.stacks)
        if (isUpToDate(published, content(face, ids, post.author.avatar))) return
        val photos = photos(ids)
        val isSamePost = shown?.id == post.id
        val before = if (isSamePost) shown.pictures.size else 0
        if (photos.isEmpty() || photos.size < before) {
            // A picture that will not load can wait for the next time, with the last one in place.
            if (!isByChosen) publish(R.string.widget_expired, published)
            return
        }
        val files =
            photos.withIndex().associateTo(mutableMapOf()) { widgetPhoto(it.index) to it.value }
        val avatar =
            post.author.avatar.takeIf { it.isNotEmpty() }?.let { host.jpeg(it, AvatarPixels) }
        if (avatar != null) files[WidgetAvatar] = avatar
        val avatarID = if (avatar == null) "" else post.author.avatar
        val content = content(face, ids.take(photos.size), avatarID)
        publish(content.copy(tap = UUID.randomUUID().toString()), files, firstCard = !isSamePost)
    }

    private fun content(face: FacePhoto, ids: List<String>, avatarID: String): WidgetContent.Post {
        val post = face.post
        val author = post.author
        return WidgetContent.Post(
            id = post.id,
            authorID = author.id,
            name = author.name,
            username = author.username,
            author = face.author,
            avatarID = avatarID,
            pictures = ids,
            videos = ids.map { it in post.videos },
            isAlbum = post.images.size > 1,
            postedAt = post.createdAtMs,
        )
    }

    private suspend fun isUpToDate(published: Published, content: WidgetContent): Boolean {
        if (published !is Published.Current) return false
        val shown = published.content
        if ((if (shown is WidgetContent.Post) shown.copy(tap = "") else shown) != content)
            return false
        val now = Instant.now()
        if (runsOutSoon(published.expires, now)) host.renew(now + GoodFor)
        return true
    }

    // Stops at the first that will not load, so that a place in the stack is a place in the post.
    private suspend fun photos(ids: List<String>): List<ByteArray> {
        val pixels = if (ids.size == 1) photoPixels(host.screen) else cardPixels(host.screen)
        return buildList { for (id in ids) add(host.jpeg(id, pixels) ?: break) }
    }

    private suspend fun publish(
        content: WidgetContent,
        files: Map<String, ByteArray>,
        firstCard: Boolean = false,
    ) = change(firstCard) { host.publish(content, files, Instant.now() + GoodFor) }
}
