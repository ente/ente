package io.ente.photos.lab

import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import io.ente.accounts.bindings.AuthenticationException
import io.ente.accounts.bindings.SavedLogin
import io.ente.components.ActionButton
import io.ente.components.LocalEntePalette
import io.ente.photos.lab.authentication.AccountError
import io.ente.photos.lab.authentication.AccountPage
import io.ente.photos.lab.authentication.ProtectedRecoveryKey
import io.ente.photos.lab.authentication.accountError

@Composable
internal fun NewRecoveryKey(model: AccountModel, login: SavedLogin) {
    var words by remember { mutableStateOf<String?>(null) }
    var failure by remember { mutableStateOf<AccountError?>(null) }
    var confirming by remember { mutableStateOf(false) }
    LaunchedEffect(failure == null) {
        if (failure != null) return@LaunchedEffect
        try {
            words = model.recoveryWords(login)
        } catch (error: AuthenticationException) {
            failure = error.accountError
        }
    }
    AccountPage(
        Strings.recoveryKey,
        onBack = null,
        onClose = null,
        Modifier.safeDrawingPadding(),
        actions = {
            if (failure == null) {
                ActionButton(Strings.continueLabel, { confirming = true }, enabled = words != null)
            } else {
                ActionButton(Strings.retry, { failure = null })
            }
        },
    ) {
        words?.let { ProtectedRecoveryKey(it) }
        failure?.let { Text(it.message, color = LocalEntePalette.current.danger) }
    }
    if (confirming) {
        AlertDialog(
            onDismissRequest = { confirming = false },
            title = { Text(Strings.savedRecoveryKeyQuestion) },
            text = { Text(Strings.recoveryKeyOnForgotPassword) },
            confirmButton = {
                TextButton(onClick = model::dismissNewRecoveryKey) {
                    Text(Strings.confirmSavedRecoveryKey)
                }
            },
            dismissButton = {
                TextButton(onClick = { confirming = false }) { Text(Strings.cancel) }
            },
        )
    }
}
