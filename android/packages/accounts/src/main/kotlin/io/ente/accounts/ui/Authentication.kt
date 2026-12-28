package io.ente.accounts.ui

import androidx.annotation.MainThread
import io.ente.accounts.LoginStore
import io.ente.accounts.bindings.AuthenticationException
import io.ente.accounts.bindings.AuthenticationStep
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

@MainThread
public class Authentication(
    store: LoginStore,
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

        public val fieldError: String?
            get() =
                error
                    ?.takeIf {
                        when (step) {
                            Step.Email ->
                                it == AccountError.NotRegistered ||
                                    it == AccountError.AccountExists ||
                                    it == AccountError.SignupIncomplete
                            Step.Password -> it == AccountError.IncorrectPassword
                            Step.EmailCode ->
                                it == AccountError.IncorrectCode || it == AccountError.CodeExpired
                            is Step.SecondFactor ->
                                step.authenticator && it == AccountError.IncorrectCode
                            is Step.Resume,
                            Step.NewPassword,
                            Step.RetrySave -> false
                        }
                    }
                    ?.message

        override fun toString(): String = "Authentication.State(step=$step, busy=$busy)"
    }

    private val flow = store.authFlow()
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
                        (mode == Mode.Login || current.agreedToTerms)
                }
                Step.Password -> current.password.isNotEmpty()
                Step.EmailCode -> current.code.length == 6
                is Step.SecondFactor -> !current.step.authenticator || current.code.length == 6
                Step.NewPassword ->
                    !current.passwordTooShort && current.password == current.confirmation
            }
        }

    public fun updateEmail(value: String) {
        if (state.value.step == Step.Email) edit { it.copy(email = value) }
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
        resumedId = id
        mutableState.value = State(mode = mode, step = Step.Resume(id), email = email)
        submit()
    }

    public fun submit() {
        if (state.value.busy || !canSubmit) return
        val current = state.value
        if (current.step == Step.Email) {
            mutableState.value = current.copy(email = current.email.trim())
        }
        send {
            when (val step = current.step) {
                Step.Email ->
                    if (current.mode == Mode.Login) flow.login(current.email.trim(), server)
                    else flow.signup(current.email.trim(), server)
                is Step.Resume ->
                    if (current.mode == Mode.Login) flow.reauthenticate(step.id)
                    else flow.resumeSignup(step.id)
                Step.Password,
                Step.NewPassword -> flow.submitPassword(current.password)
                Step.EmailCode -> flow.submitCode(current.code)
                is Step.SecondFactor ->
                    if (step.authenticator) flow.submitCode(current.code) else flow.pollPasskey()
                Step.RetrySave -> flow.retrySave()
            }
        }
    }

    public fun checkPasskey() {
        if (state.value.editable && state.value.step is Step.SecondFactor) {
            send { flow.pollPasskey() }
        }
    }

    public fun resendCode() {
        val current = state.value
        if (!current.editable || current.step != Step.EmailCode) return
        mutableState.value = current.copy(busy = true, error = null, code = "")
        job = scope.launch {
            try {
                withContext(Dispatchers.IO) { flow.resendCode() }
                ensureActive()
                mutableState.value =
                    state.value.copy(busy = false, codesResent = current.codesResent + 1)
            } catch (failure: AuthenticationException) {
                fail(failure.accountError)
            }
        }
    }

    public fun retire() {
        job?.cancel()
        flow.cancel()
        flow.close()
    }

    private fun edit(change: (State) -> State) {
        if (state.value.editable) mutableState.value = change(state.value).copy(error = null)
    }

    private fun send(operation: suspend () -> AuthenticationStep) {
        mutableState.value = state.value.copy(busy = true, error = null)
        job = scope.launch {
            try {
                val result = withContext(Dispatchers.IO) { operation() }
                ensureActive()
                val step =
                    when (result) {
                        AuthenticationStep.EmailCode -> Step.EmailCode
                        AuthenticationStep.Password ->
                            if (mode == Mode.Signup) Step.NewPassword else Step.Password
                        is AuthenticationStep.SecondFactor ->
                            Step.SecondFactor(result.totp, result.passkeyUrl)
                        AuthenticationStep.Waiting -> {
                            fail(AccountError.VerificationPending)
                            return@launch
                        }
                        AuthenticationStep.RetrySave -> Step.RetrySave
                        AuthenticationStep.Complete -> {
                            finish(this@Authentication)
                            return@launch
                        }
                    }
                mutableState.value = State(mode, step, email = state.value.email)
            } catch (failure: AuthenticationException) {
                fail(failure.accountError)
            }
        }
    }

    private fun fail(error: AccountError) {
        val current = state.value
        val code = if (error == AccountError.IncorrectCode) "" else current.code
        mutableState.value = current.copy(busy = false, error = error, code = code)
    }
}
