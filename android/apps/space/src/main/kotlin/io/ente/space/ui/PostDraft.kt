package io.ente.space.ui

import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import io.ente.space.SpaceModel
import io.ente.space.SpacePost
import io.ente.space.SpaceQuote

// What is being written under an open post. A comment and a private reply are two texts, so that
// neither can become the other.
@Stable
internal class PostDraft {
    private var chosen by mutableStateOf(Audience.Friends)
    private var comment by mutableStateOf("")
    private var reply by mutableStateOf("")

    // The replies that went from here, in the order they were sent.
    val receipts = mutableStateListOf<String>()
    var sends by mutableIntStateOf(0)
        private set

    fun audience(canReply: Boolean) = if (canReply) chosen else Audience.Friends

    fun choose(audience: Audience) {
        chosen = audience
    }

    fun words(to: Audience) = if (to == Audience.Friends) comment else reply

    fun type(words: String, to: Audience) {
        if (to == Audience.Friends) comment = words else reply = words
    }

    // False when there is nothing to send.
    fun send(model: SpaceModel, post: SpacePost, to: Audience, quote: SpaceQuote): Boolean {
        val text = words(to).trim()
        if (text.isEmpty()) return false
        type("", to)
        when (to) {
            Audience.Friends -> model.addComment(post.id, text) { giveBack(text, to) }
            Audience.OnlyYou -> {
                receipts += text
                model.send(post.author.id, text, quote) {
                    receipts -= text
                    giveBack(text, to)
                }
            }
        }
        sends += 1
        return true
    }

    private fun giveBack(text: String, to: Audience) = type(givenBack(text, words(to)), to)
}
