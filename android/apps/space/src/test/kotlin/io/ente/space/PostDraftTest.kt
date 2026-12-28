package io.ente.space

import io.ente.space.bindings.SpaceException
import io.ente.space.ui.Audience
import io.ente.space.ui.PostDraft
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PostDraftTest : LiveTest() {
    private val draft = PostDraft()
    private val post = post(1)
    private val quote = SpaceQuote("1", 0, "photo/1/a")

    private fun open(isFriend: Boolean) {
        space.people = people(if (isFriend) listOf(mira) else emptyList())
        space.pages[null] = SpaceFeed(listOf(post), next = null)
        open()
        model.loadComments("1")
    }

    private fun send(canReply: Boolean) = draft.send(model, post, draft.audience(canReply), quote)

    @Test
    fun aPrivateReplyStaysPrivateWhenItsAuthorStopsBeingAFriend() {
        open(isFriend = true)
        draft.choose(Audience.OnlyYou)
        draft.type("Only for you", draft.audience(canReply = true))

        // The box is now the one for everyone.
        assertEquals(Audience.Friends, draft.audience(canReply = false))
        assertEquals("", draft.words(draft.audience(canReply = false)))
        assertFalse(send(canReply = false))
        assertTrue(space.comments.isEmpty() && space.messages.isEmpty())

        assertEquals("Only for you", draft.words(draft.audience(canReply = true)))
        assertTrue(send(canReply = true))
        assertEquals(listOf("Only for you"), space.messages.map { it.text })
        assertEquals(listOf("Only for you"), draft.receipts.toList())
        assertTrue(space.comments.isEmpty())
    }

    @Test
    fun aCommentAndAReplyDoNotMix() {
        open(isFriend = true)
        draft.type("For everyone", Audience.Friends)
        draft.type("Only for you", Audience.OnlyYou)
        assertTrue(send(canReply = true))
        assertEquals(listOf("For everyone"), space.comments.map { it.text })
        assertTrue(space.messages.isEmpty())
        assertEquals("", draft.words(Audience.Friends))
        assertEquals("Only for you", draft.words(Audience.OnlyYou))
    }

    @Test
    fun whatFailsGoesBackToTheBoxItCameFrom() {
        open(isFriend = true)
        space.failure = SpaceException.Network()
        draft.choose(Audience.OnlyYou)
        draft.type("Only for you", Audience.OnlyYou)
        assertTrue(send(canReply = true))
        assertEquals("Only for you", draft.words(Audience.OnlyYou))
        assertEquals("", draft.words(Audience.Friends))
        assertTrue(draft.receipts.isEmpty())
    }
}
