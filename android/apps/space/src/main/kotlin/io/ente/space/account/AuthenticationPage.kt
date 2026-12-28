package io.ente.space.account

import android.os.SystemClock
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Email
import androidx.compose.material.icons.rounded.Lock
import androidx.compose.material.icons.rounded.Person
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import io.ente.accounts.ui.EmailVerificationFields
import io.ente.accounts.ui.NewPasswordFields
import io.ente.accounts.ui.PasswordExplanation
import io.ente.accounts.ui.SignupConsent
import io.ente.components.ActionButton
import io.ente.components.ActionSize
import io.ente.components.ActionVariant
import io.ente.components.EnteSpacing
import io.ente.components.InputField
import io.ente.components.InputState
import io.ente.components.LocalEntePalette
import io.ente.components.PasswordField
import io.ente.components.VerificationCodeField
import io.ente.space.R
import kotlinx.coroutines.delay

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun AuthenticationPage(
    authentication: Authentication,
    onBack: () -> Unit,
    onClose: () -> Unit,
) {
    val state by authentication.state.collectAsState()
    val palette = LocalEntePalette.current
    val uriHandler = LocalUriHandler.current
    var resendInSeconds by remember { mutableIntStateOf(0) }
    val title =
        when (state.step) {
            is Authentication.Step.Resume ->
                if (state.mode == Authentication.Mode.Login) R.string.account_again_title
                else R.string.account_unfinished_resume
            Authentication.Step.Email ->
                if (authentication.mode == Authentication.Mode.Login) R.string.account_log_in_title
                else R.string.account_create_title
            Authentication.Step.Password -> R.string.account_log_in
            Authentication.Step.EmailCode -> R.string.account_verify_email
            is Authentication.Step.SecondFactor -> R.string.account_two_factor_title
            Authentication.Step.NewPassword -> R.string.account_create_password
            Authentication.Step.RetrySave -> R.string.account_save_title
        }
    val action =
        when (val step = state.step) {
            is Authentication.Step.Resume -> R.string.account_retry
            Authentication.Step.Password -> R.string.account_log_in
            Authentication.Step.EmailCode -> R.string.account_verify
            is Authentication.Step.SecondFactor ->
                if (step.authenticator) R.string.account_verify else R.string.account_passkey_check
            Authentication.Step.RetrySave -> R.string.account_save_retry
            Authentication.Step.NewPassword -> R.string.account_create
            Authentication.Step.Email -> R.string.account_continue
        }
    val showsModePrompt =
        authentication.allowsSignup &&
            state.step == Authentication.Step.Email &&
            !authentication.needsOtherMode
    val icon =
        when (state.step) {
            Authentication.Step.Email -> Icons.Rounded.Person
            Authentication.Step.EmailCode -> Icons.Rounded.Email
            Authentication.Step.Password,
            Authentication.Step.NewPassword,
            is Authentication.Step.SecondFactor -> Icons.Rounded.Lock
            is Authentication.Step.Resume,
            Authentication.Step.RetrySave -> Icons.Rounded.Refresh
        }
    val login = authentication.mode == Authentication.Mode.Login
    val otherMode = stringResource(if (login) R.string.account_sign_up else R.string.account_log_in)
    AccountPage(
        stringResource(title),
        icon,
        onBack = onBack.takeIf { authentication.returnsToEmail },
        onClose = onClose,
        actions = {
            if (authentication.needsOtherMode) {
                ActionButton(
                    otherMode,
                    {
                        authentication.switchMode()
                        authentication.submit()
                    },
                )
            } else if (state.error == AccountError.RestartRequired) {
                ActionButton(
                    stringResource(
                        if (authentication.returnsToEmail) R.string.account_start_again
                        else R.string.account_go_back
                    ),
                    if (authentication.returnsToEmail) onBack else onClose,
                )
            } else {
                ActionButton(
                    stringResource(action),
                    authentication::submit,
                    enabled = authentication.canSubmit,
                    loading = state.busy && authentication.canSubmit,
                )
            }
            if (showsModePrompt) {
                FlowRow(
                    Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.Center,
                ) {
                    Text(
                        stringResource(
                            if (login) R.string.account_no_account
                            else R.string.account_have_account
                        ),
                        Modifier.align(Alignment.CenterVertically).padding(end = EnteSpacing.xs),
                        color = palette.mutedText,
                    )
                    ActionButton(
                        otherMode,
                        authentication::switchMode,
                        variant = ActionVariant.Link,
                        size = ActionSize.Small,
                        enabled = state.editable,
                    )
                }
            }
        },
    ) {
        val fieldError = state.fieldError?.let { stringResource(it) }
        val fieldState = if (state.fieldError == null) InputState.Normal else InputState.Error
        key(state.step, state.mode) {
            when (val step = state.step) {
                is Authentication.Step.Resume -> Text(state.email)
                Authentication.Step.Email -> {
                    InputField(
                        state.email,
                        authentication::updateEmail,
                        placeholder = stringResource(R.string.account_email_hint),
                        message = fieldError,
                        state = fieldState,
                        enabled = state.editable,
                        keyboardOptions =
                            KeyboardOptions(
                                autoCorrectEnabled = false,
                                keyboardType = KeyboardType.Email,
                                imeAction = ImeAction.Go,
                            ),
                        keyboardActions = KeyboardActions(onGo = { authentication.submit() }),
                    )
                    if (authentication.mode == Authentication.Mode.Signup) {
                        SignupConsent(
                            state.agreedToTerms,
                            authentication::agreeToTerms,
                            enabled = state.editable,
                        )
                    }
                }
                Authentication.Step.Password -> {
                    Text(state.email, color = palette.mutedText)
                    PasswordField(
                        state.password,
                        authentication::updatePassword,
                        message = fieldError,
                        state = fieldState,
                        enabled = state.editable,
                        placeholder = stringResource(R.string.account_password_hint),
                        keyboardActions = KeyboardActions(onDone = { authentication.submit() }),
                        autofocus = true,
                    )
                }
                Authentication.Step.EmailCode -> {
                    val resendAt =
                        rememberSaveable(state.codesResent) {
                            SystemClock.elapsedRealtime() + 30_000
                        }
                    LaunchedEffect(resendAt) {
                        do {
                            val left = resendAt - SystemClock.elapsedRealtime()
                            resendInSeconds = ((left + 999) / 1_000).toInt().coerceAtLeast(0)
                            delay(1_000)
                        } while (resendInSeconds > 0)
                    }
                    EmailVerificationFields(
                        state.email,
                        state.code,
                        authentication::updateCode,
                        authentication::submit,
                        authentication::resendCode,
                        error = fieldError,
                        resendInSeconds = resendInSeconds,
                        enabled = state.editable,
                    )
                }
                is Authentication.Step.SecondFactor -> {
                    if (step.authenticator) {
                        Text(stringResource(R.string.account_two_factor_hint))
                        VerificationCodeField(
                            stringResource(R.string.account_verification_code),
                            state.code,
                            authentication::updateCode,
                            error = fieldError,
                            enabled = state.editable,
                            keyboardActions = KeyboardActions(onDone = { authentication.submit() }),
                        )
                    }
                    step.passkeyURL?.let { url ->
                        ActionButton(
                            stringResource(R.string.account_passkey_verify),
                            { uriHandler.openUri(url) },
                            variant = ActionVariant.Link,
                            enabled = state.editable,
                        )
                        Text(
                            stringResource(R.string.account_passkey_note),
                            color = palette.mutedText,
                        )
                        if (step.authenticator) {
                            ActionButton(
                                stringResource(R.string.account_passkey_check),
                                authentication::checkPasskey,
                                variant = ActionVariant.Link,
                                enabled = state.editable,
                            )
                        }
                    }
                }
                Authentication.Step.NewPassword -> {
                    PasswordExplanation(isNewAccount = true)
                    NewPasswordFields(
                        state.password,
                        authentication::updatePassword,
                        state.confirmation,
                        authentication::updateConfirmation,
                        requirement =
                            pluralStringResource(
                                    R.plurals.account_password_length,
                                    Authentication.MinimumPasswordLength,
                                    Authentication.MinimumPasswordLength,
                                )
                                .takeIf { state.passwordTooShort },
                        strength = null,
                        onSubmit = authentication::submit,
                        enabled = state.editable,
                    )
                }
                Authentication.Step.RetrySave -> Text(stringResource(R.string.account_save_note))
            }
        }
        if (state.fieldError == null) {
            state.error?.let { Text(stringResource(it.message), color = palette.danger) }
        }
        if (state.codesResent > 0 && resendInSeconds > 0)
            Text(stringResource(R.string.account_code_resent), color = palette.mutedText)
    }
}
