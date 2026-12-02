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
) : Serializable {
    private companion object {
        private const val serialVersionUID = 664499598207745402L
    }
}

internal class TodoEditorViewModel(private val state: SavedStateHandle) : ViewModel() {
    var draft by mutableStateOf(state.get<TodoDraft>("draft"))
        private set

    var saving by mutableStateOf(false)
        private set

    fun open(todo: TodoItem?) {
        val version = todo?.version ?: 0uL
        val recovered =
            state.remove<TodoDraft>(pendingDraftKey(todo?.id))?.takeIf { it.version == version }
        updateDraft(recovered ?: TodoDraft(todo?.id, version, todo?.title.orEmpty(), todo?.dueAtMs))
    }

    fun updateDraft(value: TodoDraft?) {
        draft = value
        state["draft"] = value
    }

    fun save(write: (TodoDraft, (Boolean) -> Unit) -> Unit) {
        val current = draft ?: return
        if (saving || current.title.isBlank()) return
        saving = true
        val pendingKey = pendingDraftKey(current.id)
        state[pendingKey] = current
        state.remove<TodoDraft>("draft")
        write(current) { saved ->
            state.remove<TodoDraft>(pendingKey)
            saving = false
            updateDraft(if (saved) null else current)
        }
    }

    private fun pendingDraftKey(taskId: String?) = "pendingDraft:${taskId ?: "new"}"
}
