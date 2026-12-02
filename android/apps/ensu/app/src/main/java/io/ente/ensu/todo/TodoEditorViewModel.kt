package io.ente.ensu.todo

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.lifecycle.SavedStateHandle
import androidx.lifecycle.ViewModel
import io.ente.ensu.bindings.TodoItem
import java.io.Serializable

internal data class TodoDraft(
    val id: String?,
    val version: ULong,
    val title: String,
    val dueAtMs: Long?,
) : Serializable

internal class TodoEditorViewModel(private val state: SavedStateHandle) : ViewModel() {
    var draft by mutableStateOf(state.get<TodoDraft>("draft"))
        private set

    var saving by mutableStateOf(false)
        private set

    fun open(todo: TodoItem?) {
        updateDraft(TodoDraft(todo?.id, todo?.version ?: 0u, todo?.title.orEmpty(), todo?.dueAtMs))
    }

    fun updateDraft(value: TodoDraft?) {
        draft = value
        state["draft"] = value
    }

    fun save(store: TodoStore) {
        val current = draft ?: return
        if (saving || current.title.isBlank()) return
        saving = true
        state.remove<TodoDraft>("draft")
        val finished: (Boolean) -> Unit = { saved ->
            saving = false
            updateDraft(if (saved) null else current)
        }
        if (current.id == null) store.create(current.title, current.dueAtMs, finished)
        else store.update(current.id, current.version, current.title, current.dueAtMs, finished)
    }
}
