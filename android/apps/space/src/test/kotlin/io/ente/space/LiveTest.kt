package io.ente.space

import io.ente.space.bindings.FriendState
import io.ente.space.bindings.NewPhoto
import io.ente.space.bindings.Placeholder
import io.ente.space.bindings.SpaceException
import java.io.File
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import org.junit.Rule
import org.junit.rules.TemporaryFolder

// A model with a login whose server the tests decide about.
open class LiveTest {
    @get:Rule val folder = TemporaryFolder()

    internal val me = SpacePerson("me", "Noor", "noor", "")
    internal val mira = SpacePerson("mira", "Mira", "mirawalks", "avatar/mira")
    internal val sol = SpacePerson("sol", "@solbysea", "solbysea", "")
    internal val photo = NewPhoto(byteArrayOf(1), 4, 3, null)
    internal val scope
        get() = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)

    internal val space = FakeSpace()
    internal val model = SpaceModel(emptySet()) {}

    internal fun post(id: Int, author: SpacePerson = mira, caption: String = "") =
        SpacePost(
            "$id",
            author,
            listOf("photo/$id/a"),
            caption,
            createdAtMs = id.toLong(),
            liked = false,
            likes = 0,
            isNew = false,
            isVideo = false,
            unavailable = false,
        )

    internal fun people(
        friends: List<SpacePerson>,
        requests: List<SpacePerson> = emptyList(),
        sent: List<SpacePerson> = emptyList(),
    ) = SpacePeople(friends, emptySet(), emptyMap(), requests, sent, mapOf(sol.id to 7L))

    internal fun open() {
        model.show(me)
        model.attach(space, scope)
    }

    internal fun shown() = model.posts.map { it.id }

    internal fun own() = model.ownPosts.map { it.id }

    internal fun page(vararg ids: Int, next: String? = null) =
        SpaceFeed(ids.map { post(it, me) }, next)

    internal inner class FakeSpace : SpaceSource, ClipExporter {
        var photos = emptyList<NewPhoto>()
        val placeholders = mutableMapOf<String, Placeholder>()
        var saved: List<SpacePost>? = null
        var savedPeople: SpacePeople? = null
        var people = people(emptyList())
        val pages = mutableMapOf<String?, SpaceFeed>(null to SpaceFeed(emptyList(), next = null))
        var savedOwn: List<SpacePost>? = null
        val ownPages = mutableMapOf<String?, SpaceFeed>(null to SpaceFeed(emptyList(), next = null))
        val comments = mutableListOf<SpaceComment>()
        val messages = mutableListOf<SpaceMessage>()
        val older = mutableListOf<SpacePost>()
        var pageSize = 100

        // Changes wait for the gate, everything fails with the failure.
        var gate: CompletableDeferred<Unit>? = null
        var loadGate: CompletableDeferred<Unit>? = null
        var peopleGate: CompletableDeferred<Unit>? = null
        var ownGate: CompletableDeferred<Unit>? = null
        var messageGate: CompletableDeferred<Unit>? = null
        val unreadable = mutableSetOf<String>()
        var failure: SpaceException? = null
        var keepsWhatFails = false

        var seen = 0
        var postsAskedFor = 0
        val cursors = mutableListOf<String?>()
        val likes = mutableListOf<Boolean>()
        val requests = mutableListOf<String>()
        val hearts = mutableListOf<Pair<String, Boolean>>()
        val accepted = mutableListOf<Long>()

        private fun <T> answer(value: T): T {
            failure?.let { throw it }
            return value
        }

        private suspend fun change() {
            gate?.await()
            answer(Unit)
        }

        override suspend fun savedFeed() = saved

        override suspend fun feed(cursor: String?): SpaceFeed {
            cursors += cursor
            loadGate?.await()
            return answer(pages.getValue(cursor))
        }

        override suspend fun savedOwnPosts() = savedOwn

        override suspend fun ownPosts(cursor: String?): SpaceFeed {
            val page = answer(ownPages.getValue(cursor))
            ownGate?.await()
            return page
        }

        override suspend fun post(authorID: String, postID: String): SpacePost {
            postsAskedFor += 1
            answer(Unit)
            return older.find { it.id == postID } ?: throw SpaceException.NotFound()
        }

        override suspend fun markFeedSeen() {
            seen += 1
        }

        override suspend fun like(post: SpacePost, like: Boolean) {
            likes += like
            change()
        }

        override suspend fun publish(
            photos: List<NewPhoto>,
            caption: String,
            request: String,
        ): SpacePost {
            this.photos = photos
            requests += request
            change()
            val feed = pages.getValue(null)
            val post = post(99 + requests.distinct().size, me, caption)
            pages[null] =
                SpaceFeed(listOf(post) + feed.posts.filter { it.id != post.id }, feed.next)
            val own = ownPages.getValue(null)
            ownPages[null] =
                SpaceFeed(listOf(post) + own.posts.filter { it.id != post.id }, own.next)
            if (keepsWhatFails) throw SpaceException.Failed()
            return post
        }

        override suspend fun export(
            source: ClipSource,
            edit: ClipEdit,
            file: File,
            onProgress: (Float) -> Unit,
        ): Int {
            file.writeText("clip")
            return 4_990
        }

        override suspend fun cover(file: File, atMs: Long) = NewPhoto(byteArrayOf(9), 4, 3, null)

        override suspend fun deletePost(postID: String) = change()

        override suspend fun picture(id: String) = answer(byteArrayOf())

        override fun placeholder(id: String) = placeholders[id]

        override suspend fun saveVideo(picture: String, path: String) = answer(Unit)

        override suspend fun comments(post: SpacePost) = answer(comments.toList())

        override suspend fun addComment(post: SpacePost, id: String, text: String) {
            change()
            comments += SpaceComment(id, me, text, canDelete = true)
            if (keepsWhatFails) throw SpaceException.Failed()
        }

        override suspend fun deleteComment(postID: String, commentID: String) = change()

        override suspend fun savedPeople() = savedPeople

        override suspend fun people(): SpacePeople {
            peopleGate?.await()
            return answer(people)
        }

        override suspend fun addFriend(username: String) = answer(FriendState.REQUESTED)

        override suspend fun acceptRequest(requestID: Long) {
            change()
            accepted += requestID
        }

        override suspend fun removeRequest(requestID: Long) = change()

        override suspend fun unfriend(friendID: String) = change()

        override suspend fun markRead(friendID: String) = change()

        override suspend fun poke(friendID: String) = change()

        override suspend fun messages(friend: SpacePerson, before: String?): SpaceThread {
            val end = before?.toInt() ?: messages.size
            val start = (end - pageSize).coerceAtLeast(0)
            val page = messages.subList(start, end).filterNot { it.id in unreadable }
            messageGate?.await()
            return answer(SpaceThread(page, earlier = "$start".takeIf { start > 0 }))
        }

        override suspend fun love(messageID: String, love: Boolean) {
            hearts += messageID to love
            change()
        }

        override suspend fun send(friend: SpacePerson, text: String): SpaceMessage {
            change()
            return SpaceMessage("m${messages.size + 1}", me, text, quote = null).also {
                messages += it
            }
        }

        override suspend fun reply(post: SpacePost, picture: String?, text: String) =
            send(post.author, text)
    }
}
