package io.ente.space

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import io.ente.space.bindings.Message
import kotlinx.coroutines.sync.Mutex

internal class Conversation {
    val edits = Mutex()
    var messages by mutableStateOf(emptyList<Message>())
    var load by mutableStateOf(Load.Loading)
    var earlier by mutableStateOf<String?>(null)
        private set

    var earlierFailed by mutableStateOf(false)

    val earlierLoad: Load?
        get() =
            when {
                earlier == null -> null
                earlierFailed -> Load.Failed
                else -> Load.Loading
            }

    fun show(incoming: List<Message>, before: String?) {
        val start = messages.indexOfFirst { it.id == incoming.firstOrNull()?.id }
        if (start <= 0) earlier = before
        messages =
            messages.take(start.coerceAtLeast(0)) +
                incoming +
                messages.filter { it.id.startsWith(LocalID) }
        load = Load.Ready
    }

    fun prepend(incoming: List<Message>, before: String?) {
        messages = incoming + messages
        earlier = before
    }

    companion object {
        const val LocalID = "local-"
    }
}
