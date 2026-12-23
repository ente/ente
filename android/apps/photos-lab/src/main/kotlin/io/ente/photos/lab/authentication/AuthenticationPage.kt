package io.ente.photos.lab.authentication

import android.os.SystemClock
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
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
import io.ente.photos.lab.R
import io.ente.photos.lab.Strings
import kotlinx.coroutines.delay

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun AuthenticationPage(
    authentication: Authentication,
    dismissible: Boolean,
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
                if (state.mode == Authentication.Mode.Login) Strings.logInAgain
                else Strings.resumeSignup
            Authentication.Step.Email ->
                if (authentication.mode == Authentication.Mode.Login) Strings.loginToEnte
                else Strings.createAccountTitle
            Authentication.Step.Password -> Strings.logInLabel
            Authentication.Step.EmailCode -> Strings.verifyEmail
            is Authentication.Step.SecondFactor -> Strings.twoFactorAuthTitle
            Authentication.Step.NewPassword -> Strings.createPassword
            Authentication.Step.RetrySave -> Strings.saveAccount
        }
    val action =
        when (val step = state.step) {
            is Authentication.Step.Resume -> Strings.retry
            Authentication.Step.Password -> Strings.logInLabel
            Authentication.Step.EmailCode -> Strings.verify
            is Authentication.Step.SecondFactor ->
                if (step.authenticator) Strings.verify else Strings.checkStatus
            Authentication.Step.RetrySave -> Strings.retrySaving
            Authentication.Step.NewPassword -> Strings.createAccount
            Authentication.Step.Email -> Strings.continueLabel
        }
    val showsModePrompt =
        authentication.allowsSignup &&
            state.step == Authentication.Step.Email &&
            !authentication.needsOtherMode
    val illustration =
        when (state.step) {
            Authentication.Step.Email -> R.drawable.ducky_photo
            Authentication.Step.EmailCode -> R.drawable.ducky_email
            Authentication.Step.Password,
            Authentication.Step.NewPassword -> R.drawable.ducky_password
            is Authentication.Step.SecondFactor -> R.drawable.ducky_key
            is Authentication.Step.Resume,
            Authentication.Step.RetrySave -> R.drawable.ducky_wave
        }
    AccountPage(
        title,
        illustration,
        onBack.takeIf { authentication.returnsToEmail },
        onClose.takeIf { dismissible || state.step != Authentication.Step.Email },
        actions = {
            if (authentication.needsOtherMode) {
                ActionButton(
                    if (authentication.mode == Authentication.Mode.Signup) Strings.logInLabel
                    else Strings.signUp,
                    {
                        authentication.switchMode()
                        authentication.submit()
                    },
                )
            } else if (state.error == AccountError.RestartRequired) {
                ActionButton(
                    if (authentication.returnsToEmail) Strings.startAgain else Strings.goBack,
                    if (authentication.returnsToEmail) onBack else onClose,
                )
            } else {
                ActionButton(
                    action,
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
                        if (authentication.mode == Authentication.Mode.Signup)
                            Strings.alreadyHaveAnAccount
                        else Strings.dontHaveAnAccount,
                        Modifier.align(Alignment.CenterVertically).padding(end = EnteSpacing.xs),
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
        val fieldState = if (state.fieldError == null) InputState.Normal else InputState.Error
        key(state.step, state.mode) {
            when (val step = state.step) {
                is Authentication.Step.Resume -> Text(state.email)
                Authentication.Step.Email -> {
                    InputField(
                        state.email,
                        authentication::updateEmail,
                        placeholder = Strings.emailHint,
                        message = state.fieldError,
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
                        message = state.fieldError,
                        state = fieldState,
                        enabled = state.editable,
                        placeholder = Strings.enterYourPasswordHint,
                        keyboardActions = KeyboardActions(onDone = { authentication.submit() }),
                        autofocus = true,
                    )
                }
                Authentication.Step.EmailCode -> {
                    // Museum accepts a resend within 25 seconds without sending another code.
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
                        error = state.fieldError,
                        resendInSeconds = resendInSeconds,
                        enabled = state.editable,
                    )
                }
                is Authentication.Step.SecondFactor -> {
                    if (step.authenticator) {
                        Text(Strings.enterCodeHint)
                        VerificationCodeField(
                            Strings.verificationCode,
                            state.code,
                            authentication::updateCode,
                            error = state.fieldError,
                            enabled = state.editable,
                            keyboardActions = KeyboardActions(onDone = { authentication.submit() }),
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
                    NewPasswordFields(
                        state.password,
                        authentication::updatePassword,
                        state.confirmation,
                        authentication::updateConfirmation,
                        requirement =
                            Strings.minimumPasswordLength(Authentication.MinimumPasswordLength)
                                .takeIf { state.passwordTooShort },
                        strength = null,
                        onSubmit = authentication::submit,
                        enabled = state.editable,
                    )
                }
                Authentication.Step.RetrySave -> Text(Strings.retrySavingDescription)
            }
        }
        if (state.fieldError == null) {
            state.error?.let { Text(it.message, color = palette.danger) }
        }
        if (state.codesResent > 0 && resendInSeconds > 0)
            Text(Strings.codeResent, color = palette.mutedText)
    }
}
