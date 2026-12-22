package io.ente.photos.lab

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import io.ente.components.ActionButton
import io.ente.components.ThemeMode
import io.ente.photos.lab.authentication.Authentication
import io.ente.photos.lab.authentication.AuthenticationPage

@Composable
internal fun AccountRoot(model: AccountModel, theme: ThemeMode, selectTheme: (ThemeMode) -> Unit) {
    val snapshot = model.snapshot
    val login = model.activeLogin
    val authentication = model.authentication
    val pending = snapshot?.signup
    if (model.loading) {
        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
            CircularProgressIndicator()
        }
        return
    }
    Column {
        if (model.revocationFailed) {
            Text(
                Strings.revocationFailed,
                Modifier.safeDrawingPadding(),
            )
            TextButton(onClick = { model.revocationFailed = false }) { Text(Strings.dismiss) }
        }
        when {
            authentication != null ->
                key(authentication) {
                    val form by authentication.state.collectAsState()
                    LaunchedEffect(form.step) {
                        if (form.step == Authentication.Step.Complete) {
                            model.finishAuthentication(authentication)
                        }
                    }
                    AuthenticationPage(
                        authentication,
                        model::restore,
                        modifier = Modifier.safeDrawingPadding().imePadding(),
                    )
                }
            login != null -> key(login.id) { AccountHome(model, login, theme, selectTheme) }
            snapshot != null ->
                Column(
                    Modifier.safeDrawingPadding()
                        .verticalScroll(rememberScrollState())
                        .padding(16.dp)
                ) {
                    if (snapshot.logins.isNotEmpty()) {
                        AccountList(model) {}
                        ActionButton(Strings.addAccount, model::addAccount)
                    }
                    if (pending != null) PendingAccount(model, pending)
                }
            else -> ActionButton(Strings.tryAgain, model::restore, Modifier.safeDrawingPadding())
        }
    }
    model.error?.let { failure ->
        val damaged = failure.damagedLogin
        if (damaged != null) {
            ConfirmRemoval(Strings.accounts, failure.message, Strings.remove, model::dismissError) {
                model.logout(damaged.id)
            }
        } else {
            AlertDialog(
                onDismissRequest = model::dismissError,
                text = { Text(failure.message) },
                confirmButton = { TextButton(onClick = model::dismissError) { Text(Strings.ok) } },
            )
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
    AlertDialog(
        onDismissRequest = dismiss,
        title = { Text(title) },
        text = { Text(message) },
        confirmButton = { TextButton(onClick = confirm) { Text(action) } },
        dismissButton = { TextButton(onClick = dismiss) { Text(Strings.cancel) } },
    )
}
