package io.ente.space

import io.ente.space.bindings.NewVideo
import io.ente.space.bindings.Placeholder
import io.ente.space.bindings.SpaceException
import io.ente.space.ui.SpaceNav
import java.io.File
import java.io.IOException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class LiveModelTest : LiveTest() {
    @Test
    fun startsEmptyAndShowsWhatWasSavedUntilTheServerAnswers() {
        assertEquals(Load.Loading, model.opening)
        assertTrue(model.posts.isEmpty() && model.friends.isEmpty())

        space.saved = listOf(post(1))
        space.savedPeople = people(listOf(mira))
        space.failure = SpaceException.Network()
        open()
        assertEquals(Load.Ready, model.opening)
        assertEquals(listOf("1"), shown())
        assertNull(model.notice)

        model.pullToRefresh()
        assertEquals(R.string.wall_offline, model.notice?.text)

        model.detach()
        assertEquals(Load.Loading, model.opening)
        assertTrue(model.posts.isEmpty() && model.friends.isEmpty())
        assertEquals("", model.me.id)
    }

    @Test
    fun aFirstLoadThatFailsCanBeTriedAgain() {
        space.failure = SpaceException.Network()
        open()
        assertEquals(Load.Failed, model.opening)
        space.failure = null
        space.pages[null] = SpaceFeed(listOf(post(1)), next = null)
        model.open()
        assertEquals(Load.Ready, model.opening)
        assertEquals(listOf("1"), shown())
    }

    @Test
    fun pagesFollowOnAndSurviveARefresh() {
        space.pages[null] = SpaceFeed(listOf(post(5), post(4)), next = "older")
        space.pages["older"] = SpaceFeed(listOf(post(4), post(3)), next = "oldest")
        space.pages["oldest"] = SpaceFeed(listOf(post(2)), next = null)
        open()
        model.loadMore()
        assertEquals(listOf("5", "4", "3"), shown())

        space.pages[null] = SpaceFeed(listOf(post(6), post(5)), next = "after 5")
        model.enterForeground()
        assertEquals(listOf("6", "5", "4", "3"), shown())
        model.loadMore()
        model.loadMore()
        assertEquals(listOf("6", "5", "4", "3", "2"), shown())
        assertEquals(listOf("older", "oldest"), space.cursors.filterNotNull())
    }

    @Test
    fun aBackgroundRefreshLeavesWhatItFindsNew() = runBlocking {
        space.saved = listOf(post(1))
        space.savedPeople = people(listOf(mira))
        space.pages[null] = SpaceFeed(listOf(post(1)), next = null)
        open()
        space.pages[null] = SpaceFeed(listOf(post(2).copy(isNew = true), post(1)), next = null)
        assertTrue(model.refresh())
        assertEquals(listOf("2", "1"), shown())
        assertTrue(model.posts.first().isNew)
        assertEquals(0, space.seen)

        space.failure = SpaceException.Network()
        assertFalse(model.refresh())
        assertEquals(listOf("2", "1"), shown())
        assertNull(model.notice)
        model.leaveForeground()
        assertEquals(1, space.seen)
    }

    @Test
    fun aBackgroundRefreshThatIsStoppedStopsLoadingAndCanStartAgain() {
        space.pages[null] = SpaceFeed(listOf(post(1)), next = null)
        val gate = CompletableDeferred<Unit>()
        space.loadGate = gate
        open()
        val run = CoroutineScope(Dispatchers.Unconfined).launch { model.refresh() }
        run.cancel()
        gate.complete(Unit)
        assertEquals(Load.Loading, model.opening)
        assertTrue(model.posts.isEmpty())
        space.loadGate = null
        model.enterForeground()
        assertEquals(Load.Ready, model.opening)
        assertEquals(listOf("1"), shown())
    }

    @Test
    fun aTapOnTheWidgetWaitsForTheFeedAndIsForgottenWithTheLogin() {
        model.openWidget(WidgetTap(mira.id, "1", image = 2))
        assertNull(model.deepLinkPost)
        open()
        assertEquals(WidgetTap(mira.id, "1", image = 2), model.deepLinkPost)
        model.deepLinkPost = null

        model.detach()
        model.openWidget(WidgetTap(mira.id, "1", image = 0))
        model.detach()
        open()
        assertNull(model.deepLinkPost)
        assertFalse(model.deepLinkSettings)

        // One that has arrived can still be held back by an open composer.
        model.openWidget(WidgetTap(mira.id, "1", image = 0))
        model.openWidget(null)
        assertTrue(model.deepLinkPost != null && model.deepLinkSettings)
        model.detach()
        assertNull(model.deepLinkPost)
        assertFalse(model.deepLinkSettings)
    }

    @Test
    fun aLikeShowsAtOnceAndIsUndoneWhenItFails() {
        space.pages[null] = SpaceFeed(listOf(post(1)), next = null)
        open()
        space.gate = CompletableDeferred()
        model.toggleLike("1")
        assertTrue(model.posts.single().liked)
        model.enterForeground()
        assertTrue(model.posts.single().liked)
        space.gate?.completeExceptionally(SpaceException.Failed())
        assertFalse(model.posts.single().liked)
        assertEquals(R.string.wall_like_failed, model.notice?.text)
    }

    @Test
    fun theLastTapDecidesALike() {
        space.pages[null] = SpaceFeed(listOf(post(1)), next = null)
        open()
        val gate = CompletableDeferred<Unit>()
        space.gate = gate
        repeat(4) { model.toggleLike("1") }
        space.gate = null
        gate.complete(Unit)
        assertEquals(listOf(true, false), space.likes)
        assertFalse(model.posts.single().liked)
    }

    @Test
    fun aCommentIsUndoneAndGivenBackWhenItFails() {
        space.pages[null] = SpaceFeed(listOf(post(1)), next = null)
        open()
        model.loadComments("1")
        var returned = false
        space.gate = CompletableDeferred()
        model.addComment("1", "Where is this?") { returned = true }
        assertEquals("Where is this?", model.comments("1").single().text)
        space.gate?.completeExceptionally(SpaceException.Failed())
        assertTrue(returned)
        assertTrue(model.comments("1").isEmpty())
        assertEquals(R.string.post_comment_failed, model.notice?.text)
        assertEquals(Load.Ready, model.commentsLoad("1"))
    }

    @Test
    fun aCommentTheServerKeptIsNotGivenBack() {
        space.pages[null] = SpaceFeed(listOf(post(1)), next = null)
        open()
        model.loadComments("1")
        space.keepsWhatFails = true
        model.addComment("1", "Where is this?") { error("It was posted") }
        assertEquals(space.comments.single().id, model.comments("1").single().id)
        assertNull(model.notice)
    }

    @Test
    fun aDeletedCommentComesBackWhenThatFails() {
        space.pages[null] = SpaceFeed(listOf(post(1)), next = null)
        val comments =
            listOf("a", "b", "c").map { SpaceComment(it, mira, it, canDelete = it == "b") }
        space.comments += comments
        open()
        model.loadComments("1")
        assertTrue(model.comments("1")[1].canDelete)
        assertFalse(model.comments("1")[0].canDelete)
        space.failure = SpaceException.Failed()
        model.deleteComment("1", comments[1])
        assertEquals(comments, model.comments("1"))
        assertEquals(R.string.post_comment_delete_failed, model.notice?.text)
    }

    private suspend fun publish(draft: DraftPost) = draft.publish()

    private fun draft(caption: String) =
        DraftPost(model, scope, space, folder.root).apply {
            add(photo)
            this.caption = caption
        }

    @Test
    fun publishingPutsTheReturnedPostFirst() = runBlocking {
        space.pages[null] = SpaceFeed(listOf(post(1)), next = null)
        open()
        assertTrue(publish(draft(" Lunch ")))
        assertEquals(listOf("100", "1"), shown())
        assertEquals("Lunch", model.posts.first().caption)
        assertTrue(model.posts.first().isNew)
    }

    @Test
    fun aRetryAfterAFailureCannotPostTwice() = runBlocking {
        space.pages[null] = SpaceFeed(listOf(post(1)), next = null)
        open()
        val draft = draft("Lunch")
        space.keepsWhatFails = true
        assertFalse(publish(draft))
        assertEquals(listOf("1"), shown())
        assertEquals(R.string.compose_failed, model.notice?.text)

        space.keepsWhatFails = false
        assertTrue(publish(draft))
        assertEquals(listOf("100", "1"), shown())
        assertEquals(1, space.requests.distinct().size)
    }

    @Test
    fun aClipIsPostedWithItsCoverAndKeptForARetry() = runBlocking {
        open()
        val draft = draft("Waves")
        val source = ClipSource("content://clip", durationMs = 5_000, 4, 3, hasSound = true)
        draft.add(photo, source, ClipEdit(5_000, rules = testLimits))
        space.keepsWhatFails = true
        assertFalse(publish(draft))
        val video = checkNotNull(space.photos.last().video)
        val file = File(video.path)
        assertTrue(file.exists())

        space.keepsWhatFails = false
        val gate = CompletableDeferred<Unit>()
        space.gate = gate
        val sending = CoroutineScope(Dispatchers.Unconfined).launch { publish(draft) }
        draft.discard()
        assertTrue(file.exists())
        gate.complete(Unit)
        sending.join()
        assertFalse(file.exists())

        assertEquals(1, space.requests.distinct().size)
        assertEquals(listOf(null, NewVideo(file.path, 4_990u)), space.photos.map { it.video })
        assertEquals(listOf<Byte>(1, 9), space.photos.map { it.bytes.single() })
    }

    @Test
    fun aClipThatIsRefusedCanBeRemovedAndTheRestPosted() = runBlocking {
        open()
        val draft = draft("Waves")
        val source = ClipSource("content://clip", durationMs = 5_000, 4, 3, hasSound = true)
        draft.add(photo, source, ClipEdit(5_000, rules = testLimits))
        space.failure = SpaceException.Invalid()
        assertFalse(publish(draft))
        assertEquals(R.string.compose_failed, model.notice?.text)

        space.failure = null
        draft.remove(draft.photos.last())
        assertTrue(publish(draft))
        assertEquals(listOf(photo), space.photos)
        assertEquals(2, space.requests.distinct().size)
    }

    @Test
    fun placeholdersComeFromTheLoginThatIsOpen() {
        val blur = Placeholder(byteArrayOf(1, 2, 3, 4), 1u, 1u)
        space.placeholders["photo/1/a"] = blur
        assertNull(model.placeholder("photo/1/a"))
        open()
        assertEquals(blur, model.placeholder("photo/1/a"))
        assertNull(model.placeholder("avatar/mira"))
        model.detach()
        assertNull(model.placeholder("photo/1/a"))
    }

    @Test
    fun anEditAfterAFailureIsAnotherPost() = runBlocking {
        open()
        val draft = draft("Lunch")
        space.failure = SpaceException.Network()
        publish(draft)
        draft.caption = "Late lunch"
        publish(draft)
        draft.add(photo)
        publish(draft)
        assertEquals(3, space.requests.distinct().size)
    }

    @Test
    fun aPostBeingDeletedStaysAwayAndReturnsWhenThatFails() {
        space.pages[null] = SpaceFeed(listOf(post(2), post(1, me)), next = null)
        open()
        space.gate = CompletableDeferred()
        model.removePost("1")
        model.enterForeground()
        assertEquals(listOf("2"), shown())
        space.gate?.completeExceptionally(SpaceException.Failed())
        assertEquals(listOf("2", "1"), shown())
        assertEquals(R.string.post_remove_failed, model.notice?.text)
    }

    @Test
    fun ownPostsJoinTheSavedAndFetchedOnesWithThoseInTheFeed() {
        space.pages[null] = SpaceFeed(listOf(post(9, me), post(8)), next = "feed")
        space.savedOwn = listOf(post(5, me))
        val hidden = post(4, me).copy(unavailable = true)
        space.ownPages[null] =
            SpaceFeed(listOf(post(9, me), post(5, me), hidden, post(3, me)), next = "older")
        space.ownPages["older"] = page(3, 1)
        open()
        assertEquals(listOf("9"), own())
        assertNull(model.post("5"))

        val gate = CompletableDeferred<Unit>()
        space.ownGate = gate
        model.openOwnPosts()
        assertEquals(listOf("9", "5"), own())
        gate.complete(Unit)
        assertEquals(listOf("9", "5", "3"), own())
        model.loadMoreOwnPosts()
        assertEquals(listOf("9", "5", "3", "1"), own())
        assertEquals("1", model.post("1")?.id)
        assertEquals(listOf("9", "8"), shown())

        model.openOwnPosts()
        assertEquals(listOf("9", "5", "3", "1"), own())
        model.detach()
        assertTrue(model.ownPosts.isEmpty())
    }

    @Test
    fun ownPostsThatNeverLoadedCanBeTriedAgain() {
        open()
        space.failure = SpaceException.Network()
        model.openOwnPosts()
        assertEquals(Load.Failed, model.ownPostsLoad)
        space.failure = null
        space.ownPages[null] = page(1)
        model.openOwnPosts()
        assertEquals(Load.Ready, model.ownPostsLoad)
        assertEquals(listOf("1"), own())
    }

    @Test
    fun aPublishedPostStaysWhenAnOlderLoadOfOwnPostsArrivesLate() = runBlocking {
        space.ownPages[null] = page(1)
        open()
        val late = CompletableDeferred<Unit>()
        space.ownGate = late
        model.openOwnPosts()
        space.ownGate = null
        assertTrue(publish(draft("Lunch")))
        assertEquals(listOf("100", "1"), own())

        // Friends have since pushed it off the part of the feed that is loaded.
        space.pages[null] = SpaceFeed(listOf(post(200)), next = "older")
        model.pullToRefresh()
        assertEquals(listOf("200"), shown())
        late.complete(Unit)
        assertEquals(listOf("100", "1"), own())
    }

    @Test
    fun aDeletedPostStaysAwayWhenAnOlderLoadOfOwnPostsArrivesLate() {
        space.ownPages[null] = page(2, 1)
        open()
        model.openOwnPosts()
        val late = CompletableDeferred<Unit>()
        space.ownGate = late
        model.openOwnPosts()
        val deleting = CompletableDeferred<Unit>()
        space.gate = deleting
        model.removePost("2")
        assertEquals(listOf("1"), own())
        assertNull(model.post("2"))
        late.complete(Unit)
        assertEquals(listOf("1"), own())

        space.ownGate = null
        space.ownPages[null] = page(1)
        deleting.complete(Unit)
        assertEquals(listOf("1"), own())
        assertNull(model.notice)

        space.gate = null
        space.failure = SpaceException.Failed()
        model.removePost("1")
        assertEquals(listOf("1"), own())
        assertEquals(R.string.post_remove_failed, model.notice?.text)
    }

    @Test
    fun acceptingARequestMovesThePersonAndLoadsTheirPosts() {
        space.people = people(listOf(mira), listOf(sol))
        space.pages[null] = SpaceFeed(listOf(post(1)), next = null)
        open()
        assertEquals(listOf(sol), model.requests)

        val named = sol.copy(name = "Sol")
        space.people = people(listOf(mira, named))
        space.pages[null] = SpaceFeed(listOf(post(2, named), post(1)), next = null)
        space.gate = CompletableDeferred()
        model.accept(sol.id)
        assertTrue(model.requests.isEmpty())
        assertEquals(listOf(mira, sol), model.friends)
        space.gate?.complete(Unit)
        assertEquals(listOf(7L), space.accepted)
        assertEquals(listOf(mira, named), model.friends)
        assertEquals(listOf("2", "1"), shown())
    }

    @Test
    fun aRequestReturnsWhenAcceptingOrDecliningFails() {
        space.people = people(listOf(mira), listOf(sol))
        open()
        space.failure = SpaceException.Network()
        model.accept(sol.id)
        assertEquals(listOf(sol), model.requests)
        assertEquals(listOf(mira), model.friends)
        assertEquals(R.string.friends_accept_failed, model.notice?.text)
        model.decline(sol.id)
        assertEquals(listOf(sol), model.requests)
        assertEquals(R.string.friends_decline_failed, model.notice?.text)
    }

    @Test
    fun aMessageKeepsItsPlaceAndIsGivenBackWhenItFails() = runBlocking {
        space.people = people(listOf(mira))
        open()
        model.loadMessages(mira.id)
        model.send(mira.id, "Hello", quote = null)
        val sent = model.messages(mira.id).single()
        assertEquals("m1", sent.id)
        model.loadMessages(mira.id)
        assertEquals(sent.key, model.messages(mira.id).single().key)
        assertEquals("Hello", model.latestMessage(mira.id)?.text)

        var returned = false
        space.failure = SpaceException.Network()
        model.send(mira.id, "Again", quote = null) { returned = true }
        assertTrue(returned)
        assertEquals(listOf("Hello"), model.messages(mira.id).map { it.text })
        assertEquals(R.string.chat_send_failed, model.notice?.text)
    }

    @Test
    fun aHeartShowsAtOnceAndIsUndoneWhenItFails() = runBlocking {
        val theirs = SpaceMessage("m1", mira, "Always.", quote = null)
        val mine = SpaceMessage("m2", me, "Great.", quote = null, loved = true)
        space.people = people(listOf(mira))
        space.messages += listOf(theirs, mine)
        open()
        model.loadMessages(mira.id)
        fun loved() = model.messages(mira.id).map { it.loved }
        assertEquals(listOf(false, true), loved())

        model.toggleHeart(mira.id, mine.id)
        space.gate = CompletableDeferred()
        model.toggleHeart(mira.id, theirs.id)
        assertEquals(listOf(true, true), loved())
        space.gate?.completeExceptionally(SpaceException.Failed())
        assertEquals(listOf(false, true), loved())
        assertEquals(R.string.chat_heart_failed, model.notice?.text)

        space.gate = null
        model.toggleHeart(mira.id, theirs.id)
        assertEquals(listOf(true, true), loved())
        assertEquals(listOf("m1" to true, "m1" to true), space.hearts)
    }

    @Test
    fun olderMessagesJoinTheThreadAndStayThroughARefresh() = runBlocking {
        fun arrive(numbers: IntRange) {
            space.messages += numbers.map { SpaceMessage("m$it", mira, "$it", quote = null) }
        }
        fun thread() = model.messages(mira.id).map { it.text.toInt() }
        space.people = people(listOf(mira))
        space.pageSize = 3
        arrive(1..7)
        open()
        model.loadMessages(mira.id)
        assertEquals((5..7).toList(), thread())
        assertEquals(Load.Loading, model.earlierLoad(mira.id))

        space.failure = SpaceException.Network()
        model.loadEarlier(mira.id)
        assertEquals(Load.Failed, model.earlierLoad(mira.id))
        assertEquals((5..7).toList(), thread())
        space.failure = null
        model.loadEarlier(mira.id)
        assertEquals((2..7).toList(), thread())

        arrive(8..8)
        model.loadMessages(mira.id)
        assertEquals((2..8).toList(), thread())
        model.loadEarlier(mira.id)
        assertEquals((1..8).toList(), thread())
        assertNull(model.earlierLoad(mira.id))

        arrive(9..12)
        model.loadMessages(mira.id)
        assertEquals((10..12).toList(), thread())
        assertEquals(Load.Loading, model.earlierLoad(mira.id))
    }

    @Test
    fun removingAFriendForgetsAChatThatHadMoreToLoad() = runBlocking {
        space.people = people(listOf(mira))
        space.pageSize = 3
        space.messages += (1..7).map { SpaceMessage("m$it", mira, "$it", quote = null) }
        open()
        model.loadMessages(mira.id)
        assertEquals(Load.Loading, model.earlierLoad(mira.id))

        space.people = people(emptyList())
        model.unfriend(mira.id)
        assertEquals(emptyList<SpaceMessage>(), model.messages(mira.id))
        assertNull(model.earlierLoad(mira.id))
        assertNull(model.earlierPage(mira.id))
        assertEquals(Load.Loading, model.messagesLoad(mira.id))
    }

    @Test
    fun aPageOfTheChatThatComesTooLateStaysOut() = runBlocking {
        space.people = people(listOf(mira))
        space.messages += SpaceMessage("m1", mira, "1", quote = null)
        open()
        space.messageGate = CompletableDeferred()
        val loading = scope.launch { model.loadMessages(mira.id) }
        space.people = people(emptyList())
        model.unfriend(mira.id)
        space.messageGate?.complete(Unit)
        loading.join()
        assertEquals(emptyList<SpaceMessage>(), model.messages(mira.id))
    }

    @Test
    fun aPageOfTheChatWithNothingToShowLeadsToTheNext() = runBlocking {
        space.people = people(listOf(mira))
        space.pageSize = 2
        space.messages += (1..6).map { SpaceMessage("m$it", mira, "$it", quote = null) }
        space.unreadable += listOf("m3", "m4")
        open()
        model.loadMessages(mira.id)
        val page = model.earlierPage(mira.id)
        model.loadEarlier(mira.id)
        assertEquals(listOf("5", "6"), model.messages(mira.id).map { it.text })
        assertTrue(model.earlierPage(mira.id) != page)
        model.loadEarlier(mira.id)
        assertEquals(listOf("1", "2", "5", "6"), model.messages(mira.id).map { it.text })
        assertNull(model.earlierLoad(mira.id))
    }

    @Test
    fun anOpenedPostOutlivesTheRefreshThatPushesItOffThePage() {
        space.savedPeople = people(listOf(mira))
        space.saved = listOf(post(2), post(1))
        space.pages[null] = SpaceFeed(listOf(post(3), post(2)), next = "older")
        space.loadGate = CompletableDeferred()
        open()
        SpaceNav { error("unused") }.openPost("1", model)
        model.toggleLike("1")
        space.loadGate?.complete(Unit)
        assertEquals(listOf("3", "2"), shown())
        assertEquals(true, model.post("1")?.liked)
    }

    @Test
    fun onePersonIsOnlyInOneOfTheLists() {
        space.people = people(listOf(mira, sol), requests = listOf(sol), sent = listOf(sol, mira))
        open()
        assertEquals(listOf(mira, sol), model.friends)
        assertEquals(emptyList<SpacePerson>(), model.requests)
        assertEquals(emptyList<SpacePerson>(), model.sent)
    }

    @Test
    fun aCancelThatFailsDoesNotBringBackSomeoneWhoHasBecomeAFriend() {
        space.people = people(listOf(mira), sent = listOf(sol))
        open()
        space.gate = CompletableDeferred()
        model.cancelRequest(sol.id)
        space.people = people(listOf(mira, sol))
        model.pullToRefresh()
        space.failure = SpaceException.Failed()
        space.gate?.complete(Unit)
        assertEquals(listOf(mira, sol), model.friends)
        assertEquals(emptyList<SpacePerson>(), model.sent)
    }

    @Test
    fun aPageThatFailsSaysSoAndCanBeAskedForAgain() {
        space.pages[null] = SpaceFeed(listOf(post(2)), next = "older")
        space.pages["older"] = SpaceFeed(listOf(post(1)), next = null)
        open()
        space.failure = SpaceException.Network()
        model.loadMore()
        assertEquals(Load.Failed, model.moreLoad)
        space.failure = null
        model.pullToRefresh()
        assertEquals(Load.Ready, model.moreLoad)
        model.loadMore()
        assertEquals(listOf("2", "1"), shown())
    }

    @Test
    fun aFriendWithoutKeysIsNamedInWhatToDo() {
        space.people = people(listOf(mira), listOf(sol))
        open()
        space.failure = SpaceException.FriendNotReady()
        model.accept(sol.id)
        assertEquals(R.string.friends_not_ready, model.notice?.text)
        assertEquals("solbysea", model.notice?.name)
        assertEquals(listOf(sol), model.requests)
    }

    @Test
    fun aDraftGoesOnWithoutItsComposerAndKeepsItsPhotosWhenItFails() = runBlocking {
        open()
        val draft = draft("On its way")
        val source = ClipSource("content://clip", durationMs = 5_000, 4, 3, hasSound = true)
        draft.add(photo, source, ClipEdit(5_000, rules = testLimits))
        val clip = checkNotNull(draft.clip(draft.photos.last())).file
        space.gate = CompletableDeferred()
        space.failure = SpaceException.PostLimit()
        val nav = SpaceNav { draft }
        nav.compose()
        draft.send()
        nav.closeComposer()
        nav.leave(draft)
        assertEquals(Posting.Underway, draft.posting)
        assertEquals(draft, nav.draft)
        space.gate?.complete(Unit)
        assertEquals(Posting.No, draft.posting)
        assertTrue(clip.exists())

        nav.compose()
        assertEquals(draft, nav.composer?.draft)
        assertEquals(R.string.compose_post_limit, model.notice?.text)
        space.failure = null
        draft.send()
        assertEquals(Posting.Done, draft.posting)
        assertEquals(2, space.photos.size)

        nav.posted(draft, "100")
        assertEquals("100", nav.droppedPostId)
        assertFalse(nav.composing)
        nav.leave(draft)
        assertFalse(clip.exists())
    }

    @Test
    fun onlyAPictureTheServerNoLongerHasIsGone() = runBlocking {
        var gone = 0
        suspend fun arrive(failure: Exception?) =
            arrived(onGone = { gone += 1 }) { failure?.let { throw it } ?: byteArrayOf(1) }
        assertEquals(1, arrive(null)?.size)
        for (failure in listOf(SpaceException.Network(), SpaceException.Failed(), IOException())) {
            assertNull(arrive(failure))
        }
        assertEquals(0, gone)
        assertNull(arrive(SpaceException.NotFound()))
        assertEquals(1, gone)
    }

    @Test
    fun aQuotedPostOpensWithoutTheFeedUnlessItIsGone() = runBlocking {
        space.pages[null] = SpaceFeed(listOf(post(9)), next = "older")
        space.older += post(1, caption = "Old")
        open()
        assertNull(model.post("1"))
        assertEquals("Old", model.findPost(mira.id, "1")?.caption)
        model.toggleLike("1")
        assertEquals(true, model.post("1")?.liked)
        assertEquals(listOf("9"), shown())
        assertNull(model.findPost(mira.id, "2"))
    }

    @Test
    fun aVideoThatWillNotDownloadSaysSo() = runBlocking {
        open()
        assertTrue(model.saveVideo("photo/1/a", "/clip.mp4"))
        assertNull(model.notice)
        space.failure = SpaceException.Network()
        assertFalse(model.saveVideo("photo/1/a", "/clip.mp4"))
        assertEquals(R.string.post_video_failed, model.notice?.text)
    }

    @Test
    fun aStoppedBackgroundRefreshDoesNotCancelAForegroundLoad() {
        space.pages[null] = SpaceFeed(listOf(post(1)), next = null)
        open()
        val gate = CompletableDeferred<Unit>()
        space.pages[null] = SpaceFeed(listOf(post(2), post(1)), next = null)
        space.loadGate = gate
        model.enterForeground()
        val run = CoroutineScope(Dispatchers.Unconfined).launch { model.refresh() }
        run.cancel()
        gate.complete(Unit)
        assertEquals(listOf("2", "1"), shown())

        // The same holds when the background refresh started before the app opened.
        model.leaveForeground()
        val second = CompletableDeferred<Unit>()
        space.pages[null] = SpaceFeed(listOf(post(3), post(2), post(1)), next = null)
        space.loadGate = second
        val background = CoroutineScope(Dispatchers.Unconfined).launch { model.refresh() }
        model.enterForeground()
        background.cancel()
        second.complete(Unit)
        assertEquals(listOf("3", "2", "1"), shown())
    }

    @Test
    fun anAnswerFromBeforeAChangeDoesNotUndoIt() {
        val eli = SpacePerson("eli", "@eli", "eli", "")
        space.people =
            SpacePeople(
                friends = listOf(mira),
                unreadIDs = setOf(mira.id),
                latest = emptyMap(),
                requests = listOf(sol),
                sent = listOf(eli),
                requestIDs = mapOf(sol.id to 7L, eli.id to 8L),
            )
        val changes =
            listOf<Pair<() -> Unit, () -> Boolean>>(
                { model.accept(sol.id) } to { sol in model.friends && model.requests.isEmpty() },
                { model.decline(sol.id) } to { model.requests.isEmpty() },
                { model.cancelRequest(eli.id) } to { model.sent.isEmpty() },
                { model.markRead(mira.id) } to { model.unreadIDs.isEmpty() },
                { model.unfriend(mira.id) } to { model.friends.isEmpty() },
            )
        for ((change, isShown) in changes) {
            space.peopleGate = null
            space.gate = null
            model.detach()
            open()
            space.peopleGate = CompletableDeferred()
            model.enterForeground()
            space.gate = CompletableDeferred()
            change()
            assertTrue(isShown())
            space.peopleGate?.complete(Unit)
            assertTrue(isShown())
        }
    }

    @Test
    fun theWidgetPicksOnlyFromTheFirstFeedPage() {
        val other = SpacePerson("other", "Other", "other", "")
        space.people = people(listOf(mira, other))
        space.pages[null] = SpaceFeed(listOf(post(2, other)), next = "older")
        space.pages["older"] = SpaceFeed(listOf(post(1, mira)), next = null)
        open()
        model.saveWidget(setOf(mira.id))
        assertNull(model.widgetPost)

        model.loadMore()
        assertEquals(listOf("2", "1"), shown())
        assertNull(model.widgetPost)
        assertNull(model.previewPost(setOf(mira.id)))
    }

    @Test
    fun aWidgetTapFetchesAPostThatIsNotLoaded() {
        space.pages[null] = SpaceFeed(listOf(post(9)), next = "older")
        space.older += post(1, mira, caption = "Old")
        open()
        assertNull(model.post("1"))

        model.openWidget(WidgetTap(mira.id, "1", image = 0))
        assertEquals(WidgetTap(mira.id, "1", image = 0), model.deepLinkPost)
        assertEquals("Old", model.post("1")?.caption)
        model.deepLinkPost = null

        model.openWidget(WidgetTap(mira.id, "2", image = 0))
        assertEquals(WidgetTap(mira.id, "2", image = 0), model.deepLinkPost)
        assertNull(model.post("2"))
        model.deepLinkPost = null

        space.failure = SpaceException.Network()
        model.openWidget(WidgetTap(mira.id, "3", image = 0))
        assertNull(model.deepLinkPost)
        assertEquals(R.string.account_error_offline, model.notice?.text)
    }
}
