package io.ente.ensu.todo

import androidx.lifecycle.SavedStateHandle
import io.ente.ensu.bindings.TodoItem
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class TodoEditorViewModelTest {
    @Test
    fun interruptedTaskDraftsRecoverIndependently() {
        val saved = SavedStateHandle()
        val editor = TodoEditorViewModel(saved)
        val newTask = TodoDraft(null, 0u, "Renew pass", 123)
        editor.open(null)
        editor.updateDraft(newTask)
        editor.save { _, _ -> }

        val editingState = saved.snapshot()
        val editing = TodoEditorViewModel(editingState)
        assertNull(editing.draft)
        val task = TodoItem("a", "First", null, null, 0, 3u)
        editing.open(task)
        assertEquals(task.title, editing.draft?.title)
        val edits = TodoDraft(task.id, task.version, "Revised", 456)
        editing.updateDraft(edits)
        editing.save { _, done -> done(false) }
        assertEquals(edits, TodoEditorViewModel(editingState.snapshot()).draft)
        editing.save { _, _ -> }

        val latest = task.copy(title = "Updated", version = 4u)
        val afterUpdate = TodoEditorViewModel(editingState.snapshot())
        afterUpdate.open(latest)
        assertEquals(TodoDraft(task.id, 4u, "Updated", null), afterUpdate.draft)

        val restoredState = editingState.snapshot()
        val restored = TodoEditorViewModel(restoredState)
        assertNull(restored.draft)
        restored.open(task)
        assertEquals(edits, restored.draft)
        restored.updateDraft(null)
        restored.open(null)
        assertEquals(newTask, restored.draft)

        val empty = TodoDraft(null, 0u, "", null)
        val cancelled = TodoEditorViewModel(restoredState.snapshot())
        cancelled.updateDraft(null)
        cancelled.open(null)
        assertEquals(empty, cancelled.draft)
        restored.save { _, done -> done(true) }
        val afterSave = TodoEditorViewModel(restoredState.snapshot())
        assertNull(afterSave.draft)
        afterSave.open(null)
        assertEquals(empty, afterSave.draft)
    }

    private fun SavedStateHandle.snapshot() =
        SavedStateHandle(keys().associateWith { get<Any?>(it) })
}
