package io.ente.photos.lab

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.key
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import io.ente.components.ActionButton
import io.ente.components.ActionVariant
import io.ente.components.EnteSpacing
import io.ente.components.EnteTypography
import io.ente.components.LocalEntePalette
import io.ente.components.ThemeMode
import io.ente.photos.lab.authentication.AuthenticationPage

@Composable
internal fun AccountRoot(model: AccountModel, theme: ThemeMode, selectTheme: (ThemeMode) -> Unit) {
    val login = model.activeLogin
    val authentication = model.authentication
    val error = model.error
    when {
        authentication != null ->
            key(authentication) {
                AuthenticationPage(
                    authentication,
                    dismissible = model.hasAccounts,
                    onBack = model::changeEmail,
                    onClose = model::closeForm,
                )
            }
        login != null && model.showsNewRecoveryKey -> key(login.id) { NewRecoveryKey(model, login) }
        login != null -> key(login.id) { AccountHome(model, login, theme, selectTheme) }
        model.hasAccounts -> AccountChooser(model)
        error != null ->
            Column(
                Modifier.fillMaxSize().safeDrawingPadding().padding(EnteSpacing.lg),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement =
                    Arrangement.spacedBy(EnteSpacing.lg, Alignment.CenterVertically),
            ) {
                Text(error.message, textAlign = TextAlign.Center)
                ActionButton(Strings.tryAgain, model::restore)
            }
        else ->
            Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                Wordmark(height = 40.dp)
            }
    }
    if (error != null && (authentication != null || model.hasAccounts)) {
        val damaged = error.damagedLogin
        if (damaged != null) {
            ConfirmRemoval(Strings.accounts, error.message, Strings.remove, model::dismissError) {
                model.logout(damaged.id)
            }
        } else {
            MessageDialog(null, error.message, model::dismissError) {
                ActionButton(Strings.ok, model::dismissError)
            }
        }
    }
}

@Composable
internal fun ConfirmRemoval(
    title: String,
    message: String,
    action: String,
    dismiss: () -> Unit,
    confirm: () -> Unit,
) {
    MessageDialog(title, message, dismiss) {
        ActionButton(action, confirm, variant = ActionVariant.Critical)
        ActionButton(Strings.cancel, dismiss, variant = ActionVariant.Secondary)
    }
}

@Composable
internal fun MessageDialog(
    title: String?,
    message: String,
    dismiss: () -> Unit,
    actions: @Composable ColumnScope.() -> Unit,
) {
    val palette = LocalEntePalette.current
    AlertDialog(
        onDismissRequest = dismiss,
        title = title?.let { { Text(it, style = EnteTypography.heading2) } },
        text = { Text(message, style = EnteTypography.body) },
        confirmButton = {
            Column(verticalArrangement = Arrangement.spacedBy(EnteSpacing.sm), content = actions)
        },
        containerColor = palette.background,
        titleContentColor = palette.text,
        textContentColor = palette.mutedText,
    )
}
