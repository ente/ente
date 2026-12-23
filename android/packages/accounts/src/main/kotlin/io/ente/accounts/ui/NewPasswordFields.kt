package io.ente.accounts.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.input.ImeAction
import io.ente.components.EnteSpacing
import io.ente.components.EnteTypography
import io.ente.components.InputState
import io.ente.components.LocalEntePalette
import io.ente.components.PasswordField
import kotlinx.coroutines.delay

@Composable
public fun NewPasswordFields(
    password: String,
    onPasswordChange: (String) -> Unit,
    confirmation: String,
    onConfirmationChange: (String) -> Unit,
    requirement: String?,
    strength: PasswordStrength?,
    onSubmit: () -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
) {
    val palette = LocalEntePalette.current
    val showFeedback = password.isNotEmpty() && feedbackReady(password)
    val feedback = if (showFeedback && requirement == null) strength else null
    val showMatch = requirement == null && confirmation.isNotEmpty() && feedbackReady(confirmation)
    val matches = password == confirmation
    Column(modifier, verticalArrangement = Arrangement.spacedBy(EnteSpacing.md)) {
        Column(verticalArrangement = Arrangement.spacedBy(EnteSpacing.sm)) {
            PasswordField(
                password,
                onPasswordChange,
                placeholder = Strings.password,
                newPassword = true,
                enabled = enabled,
                message = requirement,
                state =
                    if (showFeedback && requirement != null) InputState.Error
                    else if (feedback == PasswordStrength.Strong) InputState.Success
                    else InputState.Normal,
                imeAction = ImeAction.Next,
            )
            if (feedback != null) {
                Text(
                    feedback.message,
                    style = EnteTypography.mini,
                    color =
                        if (feedback == PasswordStrength.Strong) palette.primary
                        else palette.caution,
                )
            }
        }
        PasswordField(
            confirmation,
            onConfirmationChange,
            placeholder = Strings.confirmPassword,
            newPassword = true,
            enabled = enabled,
            message =
                if (!showMatch) null
                else if (matches) Strings.passwordsMatch else Strings.passwordsDontMatch,
            state =
                if (!showMatch) InputState.Normal
                else if (matches) InputState.Success else InputState.Error,
            keyboardActions = KeyboardActions(onDone = { onSubmit() }),
        )
    }
}

@Composable
private fun feedbackReady(value: String): Boolean {
    var ready by remember(value) { mutableStateOf(false) }
    LaunchedEffect(value) {
        delay(1000)
        ready = true
    }
    return ready
}
