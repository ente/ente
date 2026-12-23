package io.ente.components

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable

@Composable
public fun MessageDialog(title: String?, message: String, dismiss: () -> Unit) {
    EnteDialog(title, message, dismiss) { ActionButton(Strings.ok, dismiss) }
}

@Composable
public fun ConfirmDialog(
    title: String,
    message: String,
    action: String,
    dismiss: () -> Unit,
    variant: ActionVariant = ActionVariant.Critical,
    confirm: () -> Unit,
) {
    EnteDialog(title, message, dismiss) {
        ActionButton(
            action,
            {
                dismiss()
                confirm()
            },
            variant = variant,
        )
        ActionButton(Strings.cancel, dismiss, variant = ActionVariant.Secondary)
    }
}

@Composable
private fun EnteDialog(
    title: String?,
    message: String,
    dismiss: () -> Unit,
    actions: @Composable () -> Unit,
) {
    val palette = LocalEntePalette.current
    AlertDialog(
        onDismissRequest = dismiss,
        title = title?.let { { Text(it, style = EnteTypography.heading2) } },
        text = { Text(message, style = EnteTypography.body) },
        confirmButton = {
            Column(verticalArrangement = Arrangement.spacedBy(EnteSpacing.sm)) { actions() }
        },
        containerColor = palette.background,
        titleContentColor = palette.text,
        textContentColor = palette.mutedText,
    )
}
