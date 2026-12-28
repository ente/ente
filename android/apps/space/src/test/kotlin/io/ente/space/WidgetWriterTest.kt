package io.ente.space

import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.unit.IntSize
import io.ente.space.bindings.SpaceException
import java.io.IOException
import java.time.Duration
import java.time.Instant
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class WidgetWriterTest : LiveTest() {
    private val host = FakeHost()
    private val writer = WidgetWriter(host)

    private fun album(id: Int, pictures: Int) =
        post(id).copy(images = List(pictures) { "photo/$id/$it" })

    // Signed in as Noor, who has chosen Mira.
    private fun choose(vararg posts: SpacePost) {
        space.people = people(listOf(mira))
        space.pages[null] = SpaceFeed(posts.toList(), next = null)
        open()
        model.saveWidget(setOf(mira.id))
    }

    private fun answer(vararg posts: SpacePost) {
        space.pages[null] = SpaceFeed(posts.toList(), next = null)
        model.enterForeground()
    }

    private fun write() = runBlocking { writer.update(model) }

    private fun current() = (host.published as Published.Current).content as WidgetContent.Post

    private fun age(hours: Long) {
        val content = (host.published as Published.Current).content
        host.published = Published.Current(content, Instant.now() + Duration.ofHours(24 - hours))
    }

    @Test
    fun nothingIsWrittenWithoutAWidget() {
        choose(post(1))
        host.pinned = false
        write()
        assertTrue(host.events.isEmpty())
        host.pinned = true
        write()
        assertEquals(listOf("publish", "draw first"), host.events)
        assertEquals("1", current().id)
    }

    @Test
    fun aWidgetThatIsAddedAsksForItsPictureAtOnce() {
        choose(post(1))
        host.pinned = false
        val following = CoroutineScope(Dispatchers.Unconfined).launch { writer.follow(model) }
        assertTrue(host.events.isEmpty())
        host.pinned = true
        host.pins.value += 1
        assertEquals(listOf("publish", "draw first"), host.events)
        following.cancel()
    }

    @Test
    fun whatIsUpToDateIsOnlyRenewedAndOnlyAfterSixHours() {
        choose(post(1))
        write()
        val tap = current().tap
        host.events.clear()

        write()
        age(hours = 5)
        write()
        assertTrue(host.events.isEmpty())

        age(hours = 7)
        write()
        assertEquals(listOf("renew"), host.events)
        assertEquals(tap, current().tap)
        val left = Duration.between(Instant.now(), (host.published as Published.Current).expires)
        assertTrue(left > Duration.ofHours(23))
    }

    @Test
    fun anotherPostReplacesTheOneThatShowsAndStartsAtItsFirstPicture() {
        choose(post(1))
        write()
        val tap = current().tap
        host.events.clear()
        answer(post(2), post(1))
        write()
        assertEquals(listOf("publish", "draw first"), host.events)
        assertEquals("2", current().id)
        assertNotEquals(tap, current().tap)

        host.events.clear()
        answer(post(2).copy(createdAtMs = 5), post(1))
        write()
        assertEquals(listOf("publish", "draw"), host.events)
    }

    @Test
    fun savedContentDoesNotRenewWhatIsPublishedNorBringBackWhatHasRunOut() {
        space.saved = listOf(post(2))
        space.savedPeople = people(listOf(mira))
        choose(post(1))
        write()
        assertEquals("1", current().id)
        age(hours = 7)
        host.events.clear()

        model.detach()
        space.failure = SpaceException.Network()
        open()
        model.saveWidget(setOf(mira.id))
        write()
        host.published = Published.Expired
        write()
        assertTrue(host.events.isEmpty())

        host.published = Published.Nothing
        write()
        assertEquals("2", current().id)
    }

    @Test
    fun aPostThatLeftTheFirstPageStaysAndIsAskedForOnlyWhenItIsDue() {
        val old = post(1)
        choose(old)
        write()
        space.older += old
        host.events.clear()
        answer(post(2, sol))
        write()
        assertEquals(0, space.postsAskedFor)
        assertTrue(host.events.isEmpty())

        age(hours = 7)
        space.failure = SpaceException.Network()
        write()
        assertTrue(host.events.isEmpty())
        space.failure = null
        write()
        assertEquals(listOf("renew"), host.events)
        assertEquals("1", current().id)
        assertEquals(2, space.postsAskedFor)

        age(hours = 7)
        space.older.clear()
        write()
        assertEquals(WidgetContent.Note("${R.string.widget_empty}"), host.content())
        assertTrue(host.files.isEmpty())
    }

    @Test
    fun aPostOfSomeoneWhoIsNoLongerChosenGoesAtOnce() {
        choose(post(1))
        write()
        host.events.clear()
        model.saveWidget(emptySet())
        write()
        assertEquals(listOf("revoke", "draw"), host.events)
        assertEquals(Published.Nothing, host.published)
        write()
        assertEquals(listOf("revoke", "draw"), host.events)
    }

    @Test
    fun aPictureThatWillNotLoadLeavesTheLastOneUnlessItsAuthorIsNoLongerChosen() {
        choose(album(1, pictures = 3))
        write()
        assertEquals(setOf("photo0", "photo1", "photo2", WidgetAvatar), host.files.keys)
        host.events.clear()

        host.missing += "photo/1/2"
        answer(album(1, pictures = 3).copy(createdAtMs = 5))
        write()
        host.missing += "photo/2/a"
        answer(post(2))
        write()
        assertTrue(host.events.isEmpty())
        assertEquals("1", current().id)

        space.people = people(listOf(mira, sol))
        answer(post(3, sol))
        host.missing += "photo/3/a"
        model.saveWidget(setOf(sol.id))
        write()
        assertEquals(WidgetContent.Note("${R.string.widget_expired}"), host.content())
    }

    @Test
    fun picturesAreMadeForTheirPlaceAndStopAtTheFirstThatIsMissing() {
        host.missing += "photo/1/1"
        choose(album(1, pictures = 3))
        write()
        assertEquals(listOf("photo/1/0"), current().pictures)
        assertEquals(setOf("photo0", WidgetAvatar), host.files.keys)
        assertEquals(cardPixels(host.screen), host.sizes["photo/1/0"])
        assertEquals(AvatarPixels, host.sizes[mira.avatar])

        answer(post(2))
        write()
        assertEquals(photoPixels(host.screen), host.sizes["photo/2/a"])
    }

    @Test
    fun aChangeThatIsInterruptedIsStillDrawn() {
        choose(post(1))
        val gate = CompletableDeferred<Unit>()
        host.gate = gate
        val writing = CoroutineScope(Dispatchers.Unconfined).launch { writer.update(model) }
        writing.cancel()
        gate.complete(Unit)
        assertEquals(listOf("publish", "draw first"), host.events)

        host.events.clear()
        host.gate = CompletableDeferred()
        val revoking = CoroutineScope(Dispatchers.Unconfined).launch { writer.revoke() }
        revoking.cancel()
        host.gate?.complete(Unit)
        assertEquals(listOf("revoke", "draw"), host.events)
    }

    @Test
    fun aFullDiskLeavesWhatIsPublished() {
        choose(post(1))
        write()
        host.failure = IOException()
        answer(post(2), post(1))
        write()
        runBlocking { writer.revoke() }
        assertEquals("1", current().id)
    }

    @Test
    fun theOpenAppWritesEveryAnswer() {
        choose(post(1))
        val following = CoroutineScope(Dispatchers.Unconfined).launch { writer.follow(model) }
        answer(post(2), post(1))
        Snapshot.sendApplyNotifications()
        assertEquals("2", current().id)
        following.cancel()
    }

    private class FakeHost : WidgetHost {
        override val pins = MutableStateFlow(0)
        override val stacks = true
        override val screen = IntSize(1080, 2424)

        var pinned = true
        var published: Published = Published.Nothing
        var files = emptyMap<String, ByteArray>()
        val missing = mutableSetOf<String>()
        val sizes = mutableMapOf<String, Int>()
        var gate: CompletableDeferred<Unit>? = null
        var failure: IOException? = null
        val events = mutableListOf<String>()

        fun content() = (published as Published.Current).content

        private suspend fun change(event: String) {
            gate?.await()
            failure?.let { throw it }
            events += event
        }

        override fun isPinned() = pinned

        override fun text(line: Int) = "$line"

        override fun published() = published

        override suspend fun publish(
            content: WidgetContent,
            files: Map<String, ByteArray>,
            expires: Instant,
        ) {
            change("publish")
            published = Published.Current(content, expires)
            this.files = files
        }

        override suspend fun renew(expires: Instant) {
            change("renew")
            published = Published.Current(content(), expires)
        }

        override suspend fun revoke() {
            change("revoke")
            published = Published.Nothing
        }

        override suspend fun draw(firstCard: Boolean) {
            events += if (firstCard) "draw first" else "draw"
        }

        override suspend fun jpeg(id: String, pixels: Int): ByteArray? {
            sizes[id] = pixels
            return if (id in missing) null else byteArrayOf(1)
        }
    }
}
