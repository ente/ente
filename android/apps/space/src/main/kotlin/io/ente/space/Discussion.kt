package io.ente.space

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import io.ente.space.bindings.Comment
import io.ente.space.bindings.Person
import kotlinx.coroutines.sync.Mutex

internal class Discussion {
    val edits = Mutex()
    var comments by mutableStateOf(emptyList<Comment>())
    var load by mutableStateOf(Load.Loading)

    fun show(incoming: List<Comment>, sending: Set<String>) {
        val loaded = incoming.mapTo(HashSet()) { it.id }
        comments = incoming + comments.filter { it.id in sending && it.id !in loaded }
        load = Load.Ready
    }

    fun update(person: Person) {
        comments = comments.map { comment ->
            val updatedReactions =
                comment.reactions.map { reaction ->
                    if (reaction.actor.id == person.id) reaction.copy(actor = person) else reaction
                }
            if (comment.author.id == person.id) {
                comment.copy(author = person, reactions = updatedReactions)
            } else {
                comment.copy(reactions = updatedReactions)
            }
        }
    }
}
