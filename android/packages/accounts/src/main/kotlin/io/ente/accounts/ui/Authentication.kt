package io.ente.accounts.ui

import androidx.annotation.MainThread
import io.ente.accounts.LoginStore
import io.ente.accounts.bindings.AuthenticationException
import io.ente.accounts.bindings.AuthenticationStep
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

@MainThread
public class Authentication(
    private val store: LoginStore,
    private val scope: CoroutineScope,
    private val server: String?,
    public val allowsSignup: Boolean,
    mode: Mode = Mode.Login,
    email: String = "",
    private val finish: (Authentication) -> Unit,
) {
    public companion object {
        public const val MinimumPasswordLength: Int = 12
    }

    public enum class Mode {
        Login,
        Signup,
    }

    public sealed interface Step {
        public class Resume(public val id: String) : Step

        public data object Email : Step

        public data object Password : Step

        public data object EmailCode : Step

        public class SecondFactor(
            public val authenticator: Boolean,
            public val passkeyURL: String? = null,
        ) : Step

        public data object NewPassword : Step

        public data object RetrySave : Step
    }

    public data class State(
        public val mode: Mode = Mode.Login,
        public val step: Step = Step.Email,
        public val email: String = "",
        public val password: String = "",
        public val confirmation: String = "",
        public val agreedToTerms: Boolean = false,
        public val code: String = "",
        public val busy: Boolean = false,
        public val error: AccountError? = null,
        public val codesResent: Int = 0,
    ) {
        public val passwordTooShort: Boolean
            get() = password.codePointCount(0, password.length) < MinimumPasswordLength

        public val editable: Boolean
            get() = !busy && error != AccountError.RestartRequired

        public val emailError: String?
            get() =
                error
                    ?.takeIf {
                        step == Step.Email &&
                            (it == AccountError.NotRegistered ||
                                it == AccountError.AccountExists ||
                                it == AccountError.SignupIncomplete)
                    }
                    ?.message

        public val passwordError: String?
            get() =
                error
                    ?.takeIf {
                        it == AccountError.IncorrectPassword &&
                            (step == Step.Password || (step == Step.Email && mode == Mode.Login))
                    }
                    ?.message

        public val fieldError: String?
            get() =
                when (step) {
                    Step.Email -> emailError ?: passwordError
                    Step.Password -> passwordError
                    Step.EmailCode ->
                        error
                            ?.takeIf {
                                it == AccountError.IncorrectCode || it == AccountError.CodeExpired
                            }
                            ?.message
                    is Step.SecondFactor ->
                        error
                            ?.takeIf { step.authenticator && it == AccountError.IncorrectCode }
                            ?.message
                    is Step.Resume,
                    Step.NewPassword,
                    Step.RetrySave -> null
                }

        override fun toString(): String = "Authentication.State(step=$step, busy=$busy)"
    }

    private var flow = store.authFlow()
    private var startedEmail: String? = null
    private var pendingPassword: String? = null
    private val mutableState = MutableStateFlow(State(mode = mode, email = email))
    public val state: StateFlow<State> = mutableState.asStateFlow()
    public val mode: Mode
        get() = state.value.mode

    public var resumedId: String? = null
        private set

    public val returnsToEmail: Boolean
        get() =
            resumedId == null &&
                when (state.value.step) {
                    Step.Password,
                    Step.EmailCode,
                    is Step.SecondFactor -> true
                    is Step.Resume,
                    Step.Email,
                    Step.NewPassword,
                    Step.RetrySave -> false
                }

    public val needsOtherMode: Boolean
        get() =
            allowsSignup &&
                state.value.step == Step.Email &&
                (state.value.error == AccountError.NotRegistered ||
                    state.value.error == AccountError.AccountExists)

    private var job: Job? = null
    private var retired = false

    public val canSubmit: Boolean
        get() {
            val current = state.value
            if (current.error == AccountError.RestartRequired) return false
            return when (current.step) {
                is Step.Resume,
                Step.RetrySave -> true
                Step.Email -> {
                    val email = current.email.trim()
                    val parts = email.split('@')
                    parts.size == 2 &&
                        parts.all { it.isNotEmpty() } &&
                        email.none { it.isWhitespace() } &&
                        if (mode == Mode.Login) current.password.isNotEmpty()
                        else current.agreedToTerms
                }
                Step.Password -> current.password.isNotEmpty()
                Step.EmailCode -> current.code.length == 6
                is Step.SecondFactor -> !current.step.authenticator || current.code.length == 6
                Step.NewPassword ->
                    !current.passwordTooShort && current.password == current.confirmation
            }
        }

    public fun updateEmail(value: String) {
        if (!state.value.editable || state.value.step != Step.Email) return
        if (startedEmail != null && value.trim() != startedEmail) resetFlow()
        edit { it.copy(email = value) }
    }

    public fun updatePassword(value: String) {
        edit { it.copy(password = value) }
    }

    public fun agreeToTerms(value: Boolean) {
        edit { it.copy(agreedToTerms = value) }
    }

    public fun switchMode() {
        val current = state.value
        if (!allowsSignup || !current.editable || current.step != Step.Email) return
        resetFlow()
        mutableState.value =
            State(mode = if (mode == Mode.Login) Mode.Signup else Mode.Login, email = current.email)
    }

    public fun updateConfirmation(value: String) {
        edit { it.copy(confirmation = value) }
    }

    public fun updateCode(value: String) {
        if (value == state.value.code) return
        edit { it.copy(code = value) }
        if (value.length == 6) submit()
    }

    public fun resume(mode: Mode, id: String, email: String) {
        if (!state.value.editable || state.value.step != Step.Email) return
        if (startedEmail != null || pendingPassword != null) resetFlow()
        resumedId = id
        mutableState.value = State(mode = mode, step = Step.Resume(id), email = email)
        submit()
    }

    public fun submit() {
        if (state.value.busy || !canSubmit) return
        val current = state.value
        if (current.step == Step.Email) {
            val email = current.email.trim()
            mutableState.value = current.copy(email = email)
            if (current.mode == Mode.Login) {
                submitLogin(email, current.password)
                return
            }
        }
        val activeFlow = flow
        send {
            when (val step = current.step) {
                Step.Email -> activeFlow.signup(current.email.trim(), server)
                is Step.Resume ->
                    if (current.mode == Mode.Login) activeFlow.reauthenticate(step.id)
                    else activeFlow.resumeSignup(step.id)
                Step.Password,
                Step.NewPassword -> activeFlow.submitPassword(current.password)
                Step.EmailCode -> activeFlow.submitCode(current.code)
                is Step.SecondFactor ->
                    if (step.authenticator) activeFlow.submitCode(current.code)
                    else activeFlow.pollPasskey()
                Step.RetrySave -> activeFlow.retrySave()
            }
        }
    }

    public fun checkPasskey() {
        if (state.value.editable && state.value.step is Step.SecondFactor) {
            val activeFlow = flow
            send { activeFlow.pollPasskey() }
        }
    }

    public fun resendCode() {
        val current = state.value
        if (!current.editable || current.step != Step.EmailCode) return
        mutableState.value = current.copy(busy = true, error = null, code = "")
        val activeFlow = flow
        job = scope.launch {
            try {
                withContext(Dispatchers.IO) { activeFlow.resendCode() }
                ensureActive()
                mutableState.value =
                    state.value.copy(busy = false, codesResent = current.codesResent + 1)
            } catch (failure: AuthenticationException) {
                fail(failure.accountError)
            }
        }
    }

    public fun retire() {
        if (retired) return
        retired = true
        job?.cancel()
        flow.cancel()
        flow.close()
        startedEmail = null
        pendingPassword = null
    }

    private fun resetFlow() {
        flow.cancel()
        flow.close()
        flow = store.authFlow()
        startedEmail = null
        pendingPassword = null
    }

    private fun edit(change: (State) -> State) {
        if (state.value.editable) mutableState.value = change(state.value).copy(error = null)
    }

    private suspend fun startLogin(email: String, password: String): AuthenticationStep? {
        if (startedEmail != null) resetFlow()
        val activeFlow = flow
        val first = withContext(Dispatchers.IO) { activeFlow.login(email, server) }
        currentCoroutineContext().ensureActive()
        if (first != AuthenticationStep.Password) {
            if (first == AuthenticationStep.EmailCode) pendingPassword = password
            apply(first)
            return null
        }
        startedEmail = email
        return withContext(Dispatchers.IO) { activeFlow.submitPassword(password) }
            .also { currentCoroutineContext().ensureActive() }
    }

    private fun submitLogin(email: String, password: String) {
        mutableState.value = state.value.copy(busy = true, error = null)
        job = scope.launch {
            try {
                val reused = startedEmail == email
                val result =
                    if (!reused) {
                        startLogin(email, password) ?: return@launch
                    } else {
                        val activeFlow = flow
                        try {
                            withContext(Dispatchers.IO) { activeFlow.submitPassword(password) }
                                .also { ensureActive() }
                        } catch (_: AuthenticationException.RestartRequired) {
                            ensureActive()
                            startLogin(email, password) ?: return@launch
                        }
                    }
                startedEmail = null
                apply(result)
            } catch (failure: AuthenticationException.IdentityMismatch) {
                startedEmail = null
                fail(failure.accountError)
            } catch (failure: AuthenticationException.RestartRequired) {
                startedEmail = null
                fail(failure.accountError)
            } catch (failure: AuthenticationException) {
                fail(failure.accountError)
            }
        }
    }

    private fun send(operation: suspend () -> AuthenticationStep) {
        mutableState.value = state.value.copy(busy = true, error = null)
        job = scope.launch {
            try {
                val result = withContext(Dispatchers.IO) { operation() }
                ensureActive()
                apply(result)
            } catch (failure: AuthenticationException) {
                fail(failure.accountError)
            }
        }
    }

    private suspend fun apply(result: AuthenticationStep) {
        val savedPassword = pendingPassword
        if (result == AuthenticationStep.Password && mode == Mode.Login && savedPassword != null) {
            pendingPassword = null
            try {
                val activeFlow = flow
                val unlocked =
                    withContext(Dispatchers.IO) { activeFlow.submitPassword(savedPassword) }
                currentCoroutineContext().ensureActive()
                apply(unlocked)
            } catch (failure: AuthenticationException) {
                mutableState.value =
                    State(
                        mode,
                        Step.Password,
                        email = state.value.email,
                        error = failure.accountError,
                    )
            }
            return
        }
        val step =
            when (result) {
                AuthenticationStep.EmailCode -> Step.EmailCode
                AuthenticationStep.Password ->
                    if (mode == Mode.Signup) Step.NewPassword else Step.Password
                is AuthenticationStep.SecondFactor ->
                    Step.SecondFactor(result.totp, result.passkeyUrl)
                AuthenticationStep.Waiting -> {
                    fail(AccountError.VerificationPending)
                    return
                }
                AuthenticationStep.RetrySave -> Step.RetrySave
                AuthenticationStep.Complete -> {
                    startedEmail = null
                    pendingPassword = null
                    finish(this@Authentication)
                    return
                }
            }
        mutableState.value = State(mode, step, email = state.value.email)
    }

    private fun fail(error: AccountError) {
        val current = state.value
        val code = if (error == AccountError.IncorrectCode) "" else current.code
        mutableState.value = current.copy(busy = false, error = error, code = code)
    }
}
