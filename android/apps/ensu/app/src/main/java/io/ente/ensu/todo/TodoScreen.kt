package io.ente.ensu.todo

import android.app.DatePickerDialog
import android.app.TimePickerDialog
import android.content.Context
import android.text.format.DateFormat
import android.text.format.DateUtils
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CheckboxDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.unit.dp
import io.ente.ensu.bindings.TodoItem
import io.ente.ensu.components.CompactButton
import io.ente.ensu.components.PrimaryButton
import io.ente.ensu.designsystem.EnsuColor
import io.ente.ensu.designsystem.EnsuCornerRadius
import io.ente.ensu.designsystem.EnsuSpacing
import io.ente.ensu.designsystem.EnsuTypography
import io.ente.ensu.designsystem.HugeIcons
import java.util.Calendar

@Composable
fun TodoScreen(store: TodoStore) {
    val state by store.state.collectAsState()
    var creating by rememberSaveable { mutableStateOf(false) }
    var editing by remember { mutableStateOf<TodoItem?>(null) }
    var saving by remember { mutableStateOf(false) }
    val todos = state.todos

    LaunchedEffect(store) { store.reload() }

    Column(modifier = Modifier.fillMaxSize().padding(horizontal = EnsuSpacing.pageHorizontal.dp)) {
        LazyColumn(
            modifier = Modifier.weight(1f).fillMaxWidth(),
            contentPadding = PaddingValues(vertical = EnsuSpacing.lg.dp),
            verticalArrangement = Arrangement.spacedBy(EnsuSpacing.sm.dp),
        ) {
            state.error?.let { error ->
                item { Text(error, style = EnsuTypography.small, color = EnsuColor.error) }
            }
            if (state.loaded && todos.isEmpty()) {
                item {
                    Text(
                        "No tasks yet. You can also add tasks in chat.",
                        style = EnsuTypography.small,
                        color = EnsuColor.textMuted(),
                        modifier = Modifier.padding(top = EnsuSpacing.md.dp),
                    )
                }
            }
            items(todos, key = { it.id }) { todo ->
                TodoRow(
                    todo = todo,
                    onToggle = { store.setCompleted(todo, it) },
                    onEdit = {
                        store.dismissError()
                        editing = todo
                    },
                    onDelete = { store.delete(todo) },
                )
            }
        }
        Column(modifier = Modifier.padding(vertical = EnsuSpacing.md.dp)) {
            PrimaryButton(text = "Add a task", isEnabled = true, isLoading = false) {
                store.dismissError()
                creating = true
            }
        }
    }

    if (creating || editing != null) {
        val todo = editing
        TodoEditorDialog(
            todo = todo,
            saving = saving,
            error = state.error,
            onDismiss = {
                creating = false
                editing = null
                store.dismissError()
            },
            onSave = { title, due ->
                if (!saving) {
                    saving = true
                    val finished: (Boolean) -> Unit = { saved ->
                        saving = false
                        if (saved) {
                            creating = false
                            editing = null
                        }
                    }
                    if (todo == null) store.create(title, due, finished)
                    else store.update(todo, title, due, finished)
                }
            },
        )
    }
}

@Composable
private fun TodoRow(
    todo: TodoItem,
    onToggle: (Boolean) -> Unit,
    onEdit: () -> Unit,
    onDelete: () -> Unit,
) {
    val context = LocalContext.current
    val open = todo.isOpen
    Row(verticalAlignment = Alignment.CenterVertically) {
        Checkbox(
            checked = !open,
            onCheckedChange = onToggle,
            modifier = Modifier.semantics { contentDescription = todo.title },
            colors =
                CheckboxDefaults.colors(
                    checkedColor = EnsuColor.action(),
                    uncheckedColor = EnsuColor.textMuted(),
                    checkmarkColor = EnsuColor.backgroundBase(),
                ),
        )
        Column(
            modifier =
                Modifier.weight(1f)
                    .clickable(onClickLabel = "Edit", onClick = onEdit)
                    .padding(vertical = EnsuSpacing.sm.dp),
            verticalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            Text(
                text = todo.title,
                style = EnsuTypography.body,
                color = if (open) EnsuColor.textPrimary() else EnsuColor.textMuted(),
                textDecoration = if (open) TextDecoration.None else TextDecoration.LineThrough,
            )
            todo.dueAtMs?.let { due ->
                Text(
                    text = formatDue(context, due),
                    style = EnsuTypography.mini,
                    color =
                        if (open && due < System.currentTimeMillis()) EnsuColor.error
                        else EnsuColor.textMuted(),
                )
            }
        }
        IconButton(onClick = onDelete, modifier = Modifier.size(48.dp)) {
            Icon(
                painter = painterResource(HugeIcons.Delete01Icon),
                contentDescription = "Delete ${todo.title}",
                modifier = Modifier.size(18.dp),
                tint = EnsuColor.textMuted(),
            )
        }
    }
}

@Composable
private fun TodoEditorDialog(
    todo: TodoItem?,
    saving: Boolean,
    error: String?,
    onDismiss: () -> Unit,
    onSave: (String, Long?) -> Unit,
) {
    var title by rememberSaveable(todo?.id) { mutableStateOf(todo?.title.orEmpty()) }
    var dueAtMs by rememberSaveable(todo?.id) { mutableStateOf(todo?.dueAtMs) }
    val focus = remember { FocusRequester() }
    val canSave = title.isNotBlank() && !saving
    AlertDialog(
        onDismissRequest = { if (!saving) onDismiss() },
        title = {
            Text(if (todo == null) "Add a task" else "Edit task", style = EnsuTypography.h3)
        },
        text = {
            Column(
                modifier = Modifier.verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(EnsuSpacing.sm.dp),
            ) {
                OutlinedTextField(
                    value = title,
                    onValueChange = { title = it },
                    enabled = !saving,
                    modifier = Modifier.fillMaxWidth().focusRequester(focus),
                    label = { Text("Task name") },
                    colors =
                        OutlinedTextFieldDefaults.colors(
                            focusedLabelColor = EnsuColor.action(),
                            cursorColor = EnsuColor.action(),
                        ),
                    singleLine = true,
                    textStyle = EnsuTypography.body,
                    keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done),
                    keyboardActions =
                        KeyboardActions(onDone = { if (canSave) onSave(title, dueAtMs) }),
                    shape = RoundedCornerShape(EnsuCornerRadius.input.dp),
                )
                DueButton(dueAtMs = dueAtMs, enabled = !saving, onChange = { dueAtMs = it })
                error?.let { Text(it, style = EnsuTypography.small, color = EnsuColor.error) }
                LaunchedEffect(Unit) { focus.requestFocus() }
            }
        },
        confirmButton = {
            CompactButton(
                label = if (todo == null) "Add a task" else "Save",
                onClick = { onSave(title, dueAtMs) },
                enabled = canSave,
            )
        },
        dismissButton = {
            TextButton(
                onClick = onDismiss,
                enabled = !saving,
                colors = ButtonDefaults.textButtonColors(contentColor = EnsuColor.action()),
            ) {
                Text("Cancel")
            }
        },
        containerColor = EnsuColor.backgroundBase(),
    )
}

@Composable
private fun DueButton(
    dueAtMs: Long?,
    enabled: Boolean,
    onChange: (Long?) -> Unit,
) {
    val context = LocalContext.current
    Row(verticalAlignment = Alignment.CenterVertically) {
        TextButton(
            onClick = { pickDue(context, dueAtMs, onChange) },
            enabled = enabled,
            modifier = Modifier.weight(1f, fill = false),
        ) {
            Text(
                text = dueAtMs?.let { formatDue(context, it) } ?: "Set a due date (optional)",
                style = EnsuTypography.small,
                color = EnsuColor.action(),
            )
        }
        if (dueAtMs != null) {
            Spacer(modifier = Modifier.width(EnsuSpacing.xs.dp))
            IconButton(
                onClick = { onChange(null) },
                enabled = enabled,
                modifier = Modifier.size(36.dp),
            ) {
                Icon(
                    painter = painterResource(HugeIcons.Cancel01Icon),
                    contentDescription = "Clear due date",
                    modifier = Modifier.size(16.dp),
                    tint = EnsuColor.textMuted(),
                )
            }
        }
    }
}

private fun pickDue(context: Context, current: Long?, onChange: (Long?) -> Unit) {
    val calendar =
        Calendar.getInstance().apply {
            if (current != null) {
                timeInMillis = current
            } else {
                add(Calendar.HOUR_OF_DAY, 1)
                set(Calendar.MINUTE, 0)
            }
            set(Calendar.SECOND, 0)
            set(Calendar.MILLISECOND, 0)
        }
    DatePickerDialog(
            context,
            { _, year, month, day ->
                calendar.set(year, month, day)
                TimePickerDialog(
                        context,
                        { _, hour, minute ->
                            calendar.set(Calendar.HOUR_OF_DAY, hour)
                            calendar.set(Calendar.MINUTE, minute)
                            onChange(calendar.timeInMillis)
                        },
                        calendar.get(Calendar.HOUR_OF_DAY),
                        calendar.get(Calendar.MINUTE),
                        DateFormat.is24HourFormat(context),
                    )
                    .show()
            },
            calendar.get(Calendar.YEAR),
            calendar.get(Calendar.MONTH),
            calendar.get(Calendar.DAY_OF_MONTH),
        )
        .show()
}

private fun formatDue(context: Context, dueAtMs: Long): String =
    DateUtils.formatDateTime(
        context,
        dueAtMs,
        DateUtils.FORMAT_SHOW_WEEKDAY or
            DateUtils.FORMAT_ABBREV_WEEKDAY or
            DateUtils.FORMAT_SHOW_DATE or
            DateUtils.FORMAT_ABBREV_MONTH or
            DateUtils.FORMAT_SHOW_TIME,
    )
