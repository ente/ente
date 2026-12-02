package io.ente.ensu.todo

import androidx.lifecycle.SavedStateHandle
import io.ente.ensu.bindings.TodoItem
import org.junit.Assert.assertEquals
import org.junit.Test

class TodoEditorViewModelTest {
    @Test
    fun restoredEditsKeepTheirOriginalTaskAndVersion() {
        val saved = SavedStateHandle()
        val editor = TodoEditorViewModel(saved)
        val original = TodoItem("a", "First", null, null, 0, 3u)
        editor.open(original)
        val edits = requireNotNull(editor.draft).copy(title = "Revised", dueAtMs = 123)
        editor.updateDraft(edits)

        val restored =
            TodoEditorViewModel(
                SavedStateHandle(saved.keys().associateWith { saved.get<Any?>(it) })
            )
        assertEquals(TodoDraft("a", 3u, "Revised", 123), restored.draft)

        restored.open(null)
        assertEquals(TodoDraft(null, 0u, "", null), restored.draft)
    }
}
