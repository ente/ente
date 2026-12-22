package io.ente.photos.lab.authentication

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import io.ente.accounts.ui.EmailVerificationFields
import io.ente.accounts.ui.NewPasswordFields
import io.ente.accounts.ui.PasswordExplanation
import io.ente.accounts.ui.SignupConsent
import io.ente.components.ActionButton
import io.ente.components.ActionSize
import io.ente.components.ActionVariant
import io.ente.components.EnteSpacing
import io.ente.components.EnteTypography
import io.ente.components.InputField
import io.ente.components.LocalEntePalette
import io.ente.components.PasswordField
import io.ente.components.VerificationCodeField
import io.ente.photos.lab.Strings

@Composable
internal fun AuthenticationPage(
    authentication: Authentication,
    onClose: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val state by authentication.state.collectAsState()
    val palette = LocalEntePalette.current
    val uriHandler = LocalUriHandler.current
    var confirmingSavedKey by remember { mutableStateOf(false) }
    val keyboardVisible = WindowInsets.ime.getBottom(LocalDensity.current) > 0
    val savingKey = state.step is Authentication.Step.SaveRecoveryKey
    val submit = { if (savingKey) confirmingSavedKey = true else authentication.submit() }
    val title =
        when (state.step) {
            is Authentication.Step.Resume ->
                if (state.mode == Authentication.Mode.Login) Strings.logInAgain
                else Strings.resumeSignup
            Authentication.Step.Email ->
                if (authentication.mode == Authentication.Mode.Login) Strings.loginToEnte
                else Strings.createAccountTitle
            Authentication.Step.Password -> Strings.logInLabel
            Authentication.Step.EmailCode -> Strings.verifyEmail
            is Authentication.Step.SecondFactor -> Strings.twoFactorAuthTitle
            Authentication.Step.NewPassword -> Strings.createPassword
            is Authentication.Step.SaveRecoveryKey -> Strings.recoveryKey
            Authentication.Step.RetrySave -> Strings.saveAccount
            Authentication.Step.Complete -> Strings.accountReady
            Authentication.Step.Retired -> Strings.account
        }
    val action =
        when (val step = state.step) {
            is Authentication.Step.Resume -> Strings.retry
            Authentication.Step.Password -> Strings.logInLabel
            Authentication.Step.EmailCode -> Strings.verify
            is Authentication.Step.SecondFactor ->
                if (step.authenticator) Strings.verify else Strings.checkStatus
            Authentication.Step.RetrySave -> Strings.retrySaving
            is Authentication.Step.SaveRecoveryKey -> Strings.createAccount
            else -> Strings.continueLabel
        }
    val showsModePrompt =
        authentication.allowsSignup && state.step == Authentication.Step.Email && !keyboardVisible
    AccountPage(
        title,
        onClose,
        modifier,
        actionsBottomPadding = if (showsModePrompt) EnteSpacing.sm else EnteSpacing.lg,
        actions = {
            if (state.error == AccountError.RestartRequired) {
                ActionButton(
                    if (state.mode == Authentication.Mode.Signup) Strings.goBack
                    else Strings.startAgain,
                    onClose,
                )
            } else if (state.step == Authentication.Step.Complete) {
                ActionButton(Strings.done, onClose)
            } else {
                ActionButton(
                    action,
                    submit,
                    enabled = (authentication.canSubmit || savingKey) && state.editable,
                    loading = state.busy,
                )
            }
            if (showsModePrompt) {
                Row(
                    Modifier.fillMaxWidth().padding(top = EnteSpacing.sm).heightIn(min = 28.dp),
                    horizontalArrangement = Arrangement.Center,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        if (authentication.mode == Authentication.Mode.Signup)
                            Strings.alreadyHaveAnAccount
                        else Strings.dontHaveAnAccount,
                        Modifier.weight(1f, fill = false).padding(end = EnteSpacing.xs),
                        color = palette.mutedText,
                    )
                    ActionButton(
                        if (authentication.mode == Authentication.Mode.Signup) Strings.logInLabel
                        else Strings.signUp,
                        authentication::switchMode,
                        variant = ActionVariant.Link,
                        size = ActionSize.Small,
                        enabled = state.editable,
                    )
                }
            }
        },
    ) {
        key(state.step, state.mode) {
            when (val step = state.step) {
                is Authentication.Step.Resume -> Text(state.email)
                Authentication.Step.Email -> {
                    InputField(
                        state.email,
                        authentication::updateEmail,
                        label = Strings.email,
                        required = true,
                        placeholder =
                            if (authentication.mode == Authentication.Mode.Signup) Strings.email
                            else Strings.emailHint,
                        enabled = state.editable,
                        keyboardOptions =
                            KeyboardOptions(
                                autoCorrectEnabled = false,
                                keyboardType = KeyboardType.Email,
                                imeAction = ImeAction.Go,
                            ),
                        keyboardActions = KeyboardActions(onGo = { submit() }),
                    )
                    if (authentication.mode == Authentication.Mode.Signup) {
                        SignupConsent(
                            state.agreedToTerms,
                            authentication::agreeToTerms,
                            enabled = state.editable,
                        )
                    }
                }
                Authentication.Step.Password ->
                    Column(
                        Modifier.fillMaxWidth(),
                        horizontalAlignment = Alignment.End,
                        verticalArrangement = Arrangement.spacedBy(EnteSpacing.md),
                    ) {
                        PasswordField(
                            state.password,
                            authentication::updatePassword,
                            label = Strings.password,
                            required = true,
                            enabled = state.editable,
                            placeholder = Strings.enterYourPasswordHint,
                            keyboardActions = KeyboardActions(onDone = { submit() }),
                        )
                    }
                Authentication.Step.EmailCode ->
                    EmailVerificationFields(
                        state.email,
                        state.code,
                        authentication::updateCode,
                        submit,
                        authentication::resendCode,
                        enabled = state.editable,
                    )
                is Authentication.Step.SecondFactor -> {
                    if (step.authenticator) {
                        Text(Strings.enterCodeHint)
                        VerificationCodeField(
                            Strings.verificationCode,
                            state.code,
                            authentication::updateCode,
                            enabled = state.editable,
                            keyboardActions = KeyboardActions(onDone = { submit() }),
                        )
                    }
                    step.passkeyURL?.let { url ->
                        ActionButton(
                            Strings.verifyWithPasskey,
                            { uriHandler.openUri(url) },
                            variant = ActionVariant.Link,
                            enabled = state.editable,
                        )
                        Text(Strings.passkeyInstructions, color = palette.mutedText)
                        if (step.authenticator) {
                            ActionButton(
                                Strings.checkStatus,
                                authentication::checkPasskey,
                                variant = ActionVariant.Link,
                                enabled = state.editable,
                            )
                        }
                    }
                }
                Authentication.Step.NewPassword -> {
                    PasswordExplanation(isNewAccount = true)
                    Text(Strings.minimumPasswordLength(Authentication.MinimumPasswordLength))
                    NewPasswordFields(
                        state.password,
                        authentication::updatePassword,
                        state.confirmation,
                        authentication::updateConfirmation,
                        null,
                        submit,
                        enabled = state.editable,
                    )
                }
                is Authentication.Step.SaveRecoveryKey -> ProtectedRecoveryKey(step.words)
                Authentication.Step.RetrySave -> Text(Strings.retrySavingDescription)
                Authentication.Step.Complete ->
                    Text(Strings.allSet, style = EnteTypography.heading2)
                Authentication.Step.Retired -> Unit
            }
        }
        state.error?.let { Text(it.message, color = palette.danger) }
        if (state.codeSent) Text(Strings.codeResent, color = palette.mutedText)
    }
    if (confirmingSavedKey) {
        AlertDialog(
            onDismissRequest = { confirmingSavedKey = false },
            title = { Text(Strings.savedRecoveryKeyQuestion) },
            text = { Text(Strings.recoveryKeyOnForgotPassword) },
            confirmButton = {
                TextButton(
                    onClick = {
                        confirmingSavedKey = false
                        authentication.acknowledgeRecoveryKey(true)
                        authentication.submit()
                    }
                ) {
                    Text(Strings.confirmSavedRecoveryKey)
                }
            },
            dismissButton = {
                TextButton(onClick = { confirmingSavedKey = false }) { Text(Strings.cancel) }
            },
        )
    }
}
