package io.ente.accounts.ui

import android.app.Activity
import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.content.ContextWrapper
import android.content.Intent
import android.os.Build
import android.os.PersistableBundle
import android.os.SystemClock
import android.view.WindowManager
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsFocusedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Email
import androidx.compose.material.icons.rounded.Lock
import androidx.compose.material.icons.rounded.Person
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.autofill.AutofillNode
import androidx.compose.ui.autofill.AutofillType
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.boundsInWindow
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalAutofill
import androidx.compose.ui.platform.LocalAutofillTree
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import io.ente.accounts.bindings.AuthenticationException
import io.ente.accounts.bindings.PendingSignup
import io.ente.components.ActionButton
import io.ente.components.ActionSize
import io.ente.components.ActionVariant
import io.ente.components.ConfirmDialog
import io.ente.components.EnteSpacing
import io.ente.components.FormPage
import io.ente.components.IconAction
import io.ente.components.IconActionKind
import io.ente.components.InputField
import io.ente.components.InputState
import io.ente.components.LocalEntePalette
import io.ente.components.PasswordField
import io.ente.components.VerificationCodeField
import kotlinx.coroutines.delay

@Composable
public fun AccountPage(
    title: String,
    icon: ImageVector,
    onBack: (() -> Unit)? = null,
    onClose: (() -> Unit)? = null,
    actions: @Composable ColumnScope.() -> Unit,
    content: @Composable ColumnScope.() -> Unit,
) {
    val palette = LocalEntePalette.current
    val leave = onBack ?: onClose
    BackHandler(leave != null) { leave?.invoke() }
    FormPage(
        title,
        backdrop = { Box(Modifier.fillMaxSize().background(palette.surface)) },
        header = { modifier ->
            Box(
                modifier
                    .fillMaxWidth()
                    .windowInsetsPadding(
                        WindowInsets.safeDrawing.only(
                            WindowInsetsSides.Top + WindowInsetsSides.Start
                        )
                    )
                    .padding(horizontal = EnteSpacing.xl, vertical = EnteSpacing.sm)
            ) {
                if (leave != null) {
                    val isBack = onBack != null
                    IconAction(leave, kind = IconActionKind.Circular) {
                        Icon(
                            if (isBack) Icons.AutoMirrored.Rounded.ArrowBack
                            else Icons.Rounded.Close,
                            contentDescription = if (isBack) Strings.back else Strings.close,
                        )
                    }
                }
                Box(
                    Modifier.align(Alignment.Center)
                        .heightIn(max = 128.dp)
                        .aspectRatio(1f, matchHeightConstraintsFirst = true)
                        .clip(CircleShape)
                        .background(palette.primary),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(
                        icon,
                        contentDescription = null,
                        Modifier.fillMaxSize(0.4f),
                        palette.onPrimary,
                    )
                }
            }
        },
        actions = actions,
        content = content,
    )
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
public fun AuthenticationPage(
    authentication: Authentication,
    onBack: () -> Unit,
    onClose: () -> Unit,
) {
    val state by authentication.state.collectAsState()
    val palette = LocalEntePalette.current
    val uriHandler = LocalUriHandler.current
    var resendInSeconds by remember { mutableIntStateOf(0) }
    val login = authentication.mode == Authentication.Mode.Login
    val title =
        when (state.step) {
            is Authentication.Step.Resume ->
                if (state.mode == Authentication.Mode.Login) Strings.signInAgain
                else Strings.resumeSignup
            Authentication.Step.Email ->
                if (login) Strings.loginToEnte else Strings.createAccountTitle
            Authentication.Step.Password -> Strings.logIn
            Authentication.Step.EmailCode -> Strings.verifyEmail
            is Authentication.Step.SecondFactor -> Strings.twoFactorTitle
            Authentication.Step.NewPassword -> Strings.createPassword
            Authentication.Step.RetrySave -> Strings.saveAccount
        }
    val action =
        when (val step = state.step) {
            is Authentication.Step.Resume -> Strings.retry
            Authentication.Step.Password -> Strings.logIn
            Authentication.Step.EmailCode -> Strings.verify
            is Authentication.Step.SecondFactor ->
                if (step.authenticator) Strings.verify else Strings.checkStatus
            Authentication.Step.RetrySave -> Strings.retrySaving
            Authentication.Step.NewPassword -> Strings.createAccount
            Authentication.Step.Email -> if (login) Strings.logIn else Strings.continueLabel
        }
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
    val showsModePrompt =
        authentication.allowsSignup &&
            state.step == Authentication.Step.Email &&
            !authentication.needsOtherMode
    val otherMode = if (login) Strings.signUp else Strings.logIn
    AccountPage(
        title,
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
                FlowRow(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.Center) {
                    Text(
                        if (login) Strings.noAccount else Strings.haveAccount,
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
        key(state.step, state.mode) {
            when (val step = state.step) {
                is Authentication.Step.Resume -> Text(state.email)
                Authentication.Step.Email -> {
                    EmailField(
                        state.email,
                        authentication::updateEmail,
                        message = state.emailError,
                        state =
                            if (state.emailError == null) InputState.Normal else InputState.Error,
                        enabled = state.editable,
                        imeAction = if (login) ImeAction.Next else ImeAction.Go,
                        keyboardActions =
                            if (login) KeyboardActions.Default
                            else KeyboardActions(onGo = { authentication.submit() }),
                    )
                    if (login) {
                        PasswordField(
                            state.password,
                            authentication::updatePassword,
                            message = state.passwordError,
                            state =
                                if (state.passwordError == null) InputState.Normal
                                else InputState.Error,
                            enabled = state.editable,
                            placeholder = Strings.passwordHint,
                            keyboardActions = KeyboardActions(onDone = { authentication.submit() }),
                            autofocus = false,
                        )
                    } else {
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
                        message = state.passwordError,
                        state =
                            if (state.passwordError == null) InputState.Normal
                            else InputState.Error,
                        enabled = state.editable,
                        placeholder = Strings.passwordHint,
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
                        error = state.fieldError,
                        resendInSeconds = resendInSeconds,
                        enabled = state.editable,
                    )
                }
                is Authentication.Step.SecondFactor -> {
                    if (step.authenticator) {
                        Text(Strings.twoFactorHint)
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
                            Strings.passkeyVerify,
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
        if (state.codesResent > 0 && resendInSeconds > 0) {
            Text(Strings.codeResent, color = palette.mutedText)
        }
    }
}

@Composable
public fun SecureRecoveryKeyWindow() {
    val context = LocalContext.current
    val window =
        remember(context) {
            generateSequence(context) { (it as? ContextWrapper)?.baseContext }
                .filterIsInstance<Activity>()
                .firstOrNull()
                ?.window
        } ?: return
    DisposableEffect(window) {
        val flag = WindowManager.LayoutParams.FLAG_SECURE
        val added = window.attributes.flags and flag == 0
        if (added) window.addFlags(flag)
        onDispose { if (added) window.clearFlags(flag) }
    }
}

@Composable
public fun RecoveryKeyPage(
    loadWords: suspend () -> String,
    onConfirmed: () -> Unit,
    neutral: Boolean = false,
) {
    val context = LocalContext.current
    var words by remember { mutableStateOf<String?>(null) }
    var failure by remember { mutableStateOf<String?>(null) }
    var confirming by remember { mutableStateOf(false) }

    SecureRecoveryKeyWindow()

    LaunchedEffect(failure == null) {
        if (failure != null) return@LaunchedEffect
        try {
            words = loadWords()
        } catch (error: AuthenticationException) {
            failure = error.storageMessage
        }
    }

    AccountPage(
        Strings.recoveryKey,
        Icons.Rounded.Lock,
        actions = {
            if (failure == null) {
                ActionButton(Strings.continueLabel, { confirming = true }, enabled = words != null)
            } else {
                ActionButton(Strings.retry, { failure = null })
            }
        },
    ) {
        words?.let { value ->
            RecoveryKeyView(
                value,
                onCopy = { copySensitive(context, Strings.recoveryKey, value) },
                onSave = {
                    val send =
                        Intent(Intent.ACTION_SEND)
                            .setType("text/plain")
                            .putExtra(Intent.EXTRA_TEXT, value)
                    context.startActivity(Intent.createChooser(send, Strings.shareRecoveryKey))
                },
                neutral = neutral,
            )
        }
        failure?.let { Text(it, color = LocalEntePalette.current.danger) }
    }
    if (confirming) {
        ConfirmDialog(
            Strings.recoveryKeyQuestion,
            Strings.recoveryKeyOnForgotPassword,
            Strings.confirmSavedRecoveryKey,
            { confirming = false },
            variant = ActionVariant.Primary,
            confirm = onConfirmed,
        )
    }
}

@Composable
public fun UnfinishedSignupPage(
    pending: PendingSignup,
    onResume: () -> Unit,
    onDiscard: () -> Unit,
    onClose: () -> Unit,
) {
    var discarding by remember { mutableStateOf(false) }
    AccountPage(
        Strings.finishSignup,
        Icons.Rounded.Person,
        onClose = onClose,
        actions = {
            ActionButton(Strings.resumeSignup, onResume)
            ActionButton(
                Strings.discardSignup,
                { discarding = true },
                variant = ActionVariant.CriticalText,
            )
        },
    ) {
        Text(pending.email, color = LocalEntePalette.current.mutedText)
    }
    if (discarding) {
        ConfirmDialog(
            Strings.discardSignupFor(pending.email),
            Strings.discardSignupDescription,
            Strings.discardSignup,
            { discarding = false },
            confirm = onDiscard,
        )
    }
}

@OptIn(ExperimentalComposeUiApi::class)
@Composable
private fun EmailField(
    value: String,
    onValueChange: (String) -> Unit,
    message: String?,
    state: InputState,
    enabled: Boolean,
    imeAction: ImeAction,
    keyboardActions: KeyboardActions,
) {
    val interactionSource = remember { MutableInteractionSource() }
    val focused by interactionSource.collectIsFocusedAsState()
    val canAutofill by rememberUpdatedState(enabled)
    val update by rememberUpdatedState(onValueChange)
    val autofill = LocalAutofill.current
    val tree = LocalAutofillTree.current
    val node = remember {
        AutofillNode(
            autofillTypes = listOf(AutofillType.EmailAddress, AutofillType.Username),
            onFill = { if (canAutofill) update(it) },
        )
    }
    var bounds by remember { mutableStateOf<Rect?>(null) }
    node.boundingBox = bounds
    DisposableEffect(tree, node) {
        tree += node
        onDispose { tree.children.remove(node.id) }
    }
    DisposableEffect(autofill, node, focused, enabled, bounds) {
        val requested = focused && enabled && bounds != null
        if (requested) autofill?.requestAutofillForNode(node)
        onDispose { if (requested) autofill?.cancelAutofillForNode(node) }
    }
    InputField(
        value,
        onValueChange,
        Modifier.onGloballyPositioned { bounds = it.boundsInWindow() },
        placeholder = Strings.emailHint,
        message = message,
        state = state,
        enabled = enabled,
        keyboardOptions =
            KeyboardOptions(
                autoCorrectEnabled = false,
                keyboardType = KeyboardType.Email,
                imeAction = imeAction,
            ),
        keyboardActions = keyboardActions,
        interactionSource = interactionSource,
    )
}

private fun copySensitive(context: Context, label: String, words: String) {
    val clip = ClipData.newPlainText(label, words)
    if (Build.VERSION.SDK_INT >= 33) {
        clip.description.extras =
            PersistableBundle().apply { putBoolean(ClipDescription.EXTRA_IS_SENSITIVE, true) }
    }
    context.getSystemService(ClipboardManager::class.java).setPrimaryClip(clip)
}
