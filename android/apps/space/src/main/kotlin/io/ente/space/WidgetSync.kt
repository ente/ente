package io.ente.space

import android.content.Context
import android.graphics.Bitmap
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.unit.IntSize
import io.ente.space.bindings.Post
import io.ente.space.bindings.SpaceException
import io.ente.widgets.WidgetSnapshot
import io.ente.widgets.pinnedWidgets
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.time.Duration
import java.time.Instant
import java.util.UUID
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

private val GoodFor = Duration.ofHours(24)
private val RenewAfter = Duration.ofHours(6)

internal sealed interface WidgetFace {
    data class Photo(val post: Post, val author: String) : WidgetFace

    data class Neutral(val line: String) : WidgetFace
}

internal fun widgetFace(model: SpaceModel, ids: Set<String>): WidgetFace {
    val post = model.previewPost(ids)
    return when {
        post != null -> photoFace(model, post)
        ids.isEmpty() -> WidgetFace.Neutral(Strings.widgetSelect)
        else -> WidgetFace.Neutral(Strings.widgetEmpty)
    }
}

internal fun photoFace(model: SpaceModel, post: Post): WidgetFace.Photo {
    val author = post.author
    val namesake =
        model.friends.any {
            it.person.id != author.id && it.person.displayName == author.displayName
        }
    return WidgetFace.Photo(post, if (namesake) "@${author.username}" else author.displayName)
}

internal class WidgetSync(private val context: Context, private val pictures: Pictures) {
    private data class Wanted(val face: WidgetFace, val chosen: Set<String>, val answers: Int)

    private val store = widgetStore(context)
    private val publishing = Mutex()
    private val generation = AtomicInteger(0)

    suspend fun follow(model: SpaceModel) {
        combine(snapshotFlow { wanted(model) }.filterNotNull(), SpaceWidget.pins) { wanted, _ ->
                wanted
            }
            .collectLatest { write(model, it) }
    }

    suspend fun update(model: SpaceModel) {
        wanted(model)?.let { write(model, it) }
    }

    suspend fun revoke() {
        val gen = generation.incrementAndGet()
        try {
            publishing.withLock {
                if (generation.get() == gen) change(firstCard = false) { store.revoke() }
            }
        } catch (_: IOException) {}
    }

    suspend fun redraw() =
        withContext(Dispatchers.IO) { SpaceWidget.refresh(context, firstCard = false) }

    private suspend fun change(firstCard: Boolean = false, work: suspend () -> Unit) =
        withContext(NonCancellable) {
            work()
            withContext(Dispatchers.IO) { SpaceWidget.refresh(context, firstCard) }
        }

    private fun wanted(model: SpaceModel): Wanted? =
        if (model.opening != Load.Ready) null
        else Wanted(widgetFace(model, model.widgetIDs), model.widgetIDs, model.refreshes)

    private suspend fun write(model: SpaceModel, wanted: Wanted) {
        val gen = generation.incrementAndGet()
        val pinned =
            withContext(Dispatchers.IO) {
                context.pinnedWidgets(SpaceWidget::class.java).isNotEmpty()
            }
        try {
            var snapshot = publishing.withLock { withContext(Dispatchers.IO) { store.read() } }
            val shown =
                (snapshot as? WidgetSnapshot.Current)?.let {
                    decodeWidget(it.content) as? WidgetContent.Post
                }
            val isByChosen = shown != null && shown.authorID in wanted.chosen
            if (!pinned) {
                if (
                    (shown != null && !isByChosen) ||
                        (wanted.chosen.isEmpty() && snapshot != WidgetSnapshot.Missing)
                ) {
                    publishing.withLock {
                        if (generation.get() == gen) change(firstCard = false) { store.revoke() }
                    }
                }
                return
            }
            val isSaved = wanted.answers == 0
            if (isSaved && (snapshot == WidgetSnapshot.Expired || isByChosen)) return
            if (shown != null && !isByChosen) {
                publishing.withLock {
                    if (generation.get() != gen) return
                    val next =
                        if (wanted.chosen.isEmpty()) {
                            change(firstCard = false) { store.revoke() }
                            WidgetSnapshot.Missing
                        } else {
                            val note = WidgetContent.Note(Strings.widgetEmpty)
                            change(firstCard = false) {
                                store.publish(
                                    encodeWidget(note),
                                    emptyMap(),
                                    Instant.now() + GoodFor,
                                )
                            }
                            withContext(Dispatchers.IO) { store.read() }
                        }
                    snapshot = next
                }
            }
            val face =
                if (snapshot is WidgetSnapshot.Current && shown != null && isByChosen) {
                    settled(model, wanted.face, snapshot.expires, shown)
                } else wanted.face
            when (face) {
                null -> {}
                is WidgetFace.Photo -> publishPost(model, gen, face, snapshot, shown, isByChosen)
                is WidgetFace.Neutral ->
                    publishing.withLock {
                        if (generation.get() != gen) return
                        if (face.line != Strings.widgetSelect) {
                            publishNote(face.line, snapshot)
                        } else if (snapshot != WidgetSnapshot.Missing) {
                            change(firstCard = false) { store.revoke() }
                        }
                    }
            }
        } catch (_: IOException) {}
    }

    private suspend fun settled(
        model: SpaceModel,
        face: WidgetFace,
        expires: Instant,
        shown: WidgetContent.Post,
    ): WidgetFace? {
        if ((face as? WidgetFace.Neutral)?.line != Strings.widgetEmpty) return face
        if (!runsOutSoon(expires, Instant.now())) return null
        val post =
            try {
                model.fetchPost(shown.authorID, shown.id)
            } catch (_: SpaceException) {
                return null
            }
        return if (post == null || !post.isShowable) face else photoFace(model, post)
    }

    private suspend fun publishNote(line: String, snapshot: WidgetSnapshot) {
        val content = WidgetContent.Note(line)
        if (!isUpToDate(snapshot, content)) publish(content, emptyMap())
    }

    private suspend fun publishPost(
        model: SpaceModel,
        gen: Int,
        face: WidgetFace.Photo,
        snapshot: WidgetSnapshot,
        shown: WidgetContent.Post?,
        isByChosen: Boolean,
    ) {
        val post = face.post
        val ids = post.photos.take(if (stacksWidgets) MostWidgetPictures else 1).map { it.picture }
        val upToDate = publishing.withLock {
            if (generation.get() != gen) return@withLock true
            isUpToDate(snapshot, content(face, ids, post.author.avatar))
        }
        if (upToDate) return
        val screen =
            context.resources.displayMetrics.let { IntSize(it.widthPixels, it.heightPixels) }
        val pixels =
            if (ids.size == 1) screen.width * screen.height / 2
            else screen.width * screen.height / 8
        val photos = buildList { for (id in ids) add(jpeg(id, pixels) ?: break) }
        val isSamePost = shown?.id == post.id
        val isShort = photos.size < ids.size
        if (photos.isEmpty() || (isShort && isSamePost && shown.pictures == ids)) {
            if (!isByChosen) {
                publishing.withLock {
                    if (generation.get() == gen) publishNote(Strings.widgetExpired, snapshot)
                }
            }
            return
        }
        val files =
            photos.withIndex().associateTo(mutableMapOf()) { widgetPhoto(it.index) to it.value }
        val avatar = post.author.avatar.takeIf { it.isNotEmpty() }?.let { jpeg(it, AvatarPixels) }
        if (avatar != null) files[WidgetAvatar] = avatar
        val avatarID = if (avatar == null) "" else post.author.avatar
        val payload = content(face, ids.take(photos.size), avatarID)
        publishing.withLock {
            if (
                generation.get() != gen ||
                    model.opening != Load.Ready ||
                    post.author.id !in model.widgetIDs
            ) {
                return
            }
            publish(
                payload.copy(tap = UUID.randomUUID().toString()),
                files,
                firstCard = !isSamePost,
            )
        }
    }

    private fun content(
        face: WidgetFace.Photo,
        ids: List<String>,
        avatarID: String,
    ): WidgetContent.Post {
        val post = face.post
        val author = post.author
        val videos = post.videos
        return WidgetContent.Post(
            id = post.id,
            authorID = author.id,
            name = author.displayName,
            username = author.username,
            author = face.author,
            avatarID = avatarID,
            pictures = ids,
            videos = ids.map { it in videos },
            isAlbum = post.photos.size > 1,
            postedAt = post.createdAtMs,
        )
    }

    private suspend fun isUpToDate(snapshot: WidgetSnapshot, content: WidgetContent): Boolean {
        if (snapshot !is WidgetSnapshot.Current) return false
        val shown = decodeWidget(snapshot.content) ?: return false
        if ((if (shown is WidgetContent.Post) shown.copy(tap = "") else shown) != content) {
            return false
        }
        val now = Instant.now()
        if (runsOutSoon(snapshot.expires, now)) store.renew(now + GoodFor)
        return true
    }

    private suspend fun jpeg(id: String, pixels: Int): ByteArray? {
        val picture = pictures.load(id, coverBox(pixels)) ?: return null
        return withContext(Dispatchers.Default) {
            val size = IntSize(picture.width, picture.height).within(pixels)
            val bytes = ByteArrayOutputStream()
            Bitmap.createScaledBitmap(picture.asAndroidBitmap(), size.width, size.height, true)
                .compress(Bitmap.CompressFormat.JPEG, 85, bytes)
            bytes.toByteArray()
        }
    }

    private suspend fun publish(
        content: WidgetContent,
        files: Map<String, ByteArray>,
        firstCard: Boolean = false,
    ) = change(firstCard) { store.publish(encodeWidget(content), files, Instant.now() + GoodFor) }

    private fun runsOutSoon(expires: Instant, now: Instant): Boolean =
        now > expires - GoodFor + RenewAfter
}
