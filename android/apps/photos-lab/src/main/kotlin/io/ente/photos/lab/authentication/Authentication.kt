package io.ente.photos.lab.authentication

import androidx.annotation.MainThread
import io.ente.accounts.LoginStore
import io.ente.accounts.bindings.AuthenticationException
import io.ente.accounts.bindings.AuthenticationStep
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

@MainThread
class Authentication(
    store: LoginStore,
    private val scope: CoroutineScope,
    private val server: String?,
    val allowsSignup: Boolean,
    mode: Mode = Mode.Login,
    email: String = "",
) {
    companion object {
        internal const val MinimumPasswordLength: Int = 12
    }

    enum class Mode {
        Login,
        Signup,
    }

    sealed interface Step {
        class Resume(val id: String) : Step

        data object Email : Step

        data object Password : Step

        data object EmailCode : Step

        class SecondFactor(
            val authenticator: Boolean,
            val passkeyURL: String? = null,
        ) : Step

        data object NewPassword : Step

        data object RetrySave : Step
    }

    data class State(
        val mode: Mode = Mode.Login,
        val step: Step = Step.Email,
        val email: String = "",
        val password: String = "",
        val confirmation: String = "",
        val agreedToTerms: Boolean = false,
        val code: String = "",
        val busy: Boolean = false,
        val finished: Boolean = false,
        val error: AccountError? = null,
        val codesResent: Int = 0,
    ) {
        val passwordsMatch: Boolean
            get() = password.isNotEmpty() && password == confirmation

        val editable: Boolean
            get() = !busy && error != AccountError.RestartRequired

        val fieldError: String?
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
    val state = mutableState.asStateFlow()
    val mode: Mode
        get() = state.value.mode

    var resumed: Pair<Mode, String>? = null
        private set

    val returnsToEmail: Boolean
        get() =
            resumed == null &&
                when (state.value.step) {
                    Step.Password,
                    Step.EmailCode,
                    is Step.SecondFactor -> true
                    is Step.Resume,
                    Step.Email,
                    Step.NewPassword,
                    Step.RetrySave -> false
                }

    val needsOtherMode: Boolean
        get() =
            allowsSignup &&
                state.value.step == Step.Email &&
                (state.value.error == AccountError.NotRegistered ||
                    state.value.error == AccountError.AccountExists)

    private var job: Job? = null

    val canSubmit: Boolean
        get() {
            val current = state.value
            if (!current.editable) return false
            return when (current.step) {
                is Step.Resume -> true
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
                    current.passwordsMatch &&
                        current.password.codePointCount(0, current.password.length) >=
                            MinimumPasswordLength
                Step.RetrySave -> true
            }
        }

    fun updateEmail(value: String) {
        if (state.value.step == Step.Email) edit { it.copy(email = value) }
    }

    fun updatePassword(value: String) {
        edit { it.copy(password = value) }
    }

    fun agreeToTerms(value: Boolean) {
        edit { it.copy(agreedToTerms = value) }
    }

    fun switchMode() {
        val current = state.value
        if (!allowsSignup || !current.editable || current.step != Step.Email) return
        mutableState.value =
            State(mode = if (mode == Mode.Login) Mode.Signup else Mode.Login, email = current.email)
    }

    fun updateConfirmation(value: String) {
        edit { it.copy(confirmation = value) }
    }

    fun updateCode(value: String) {
        if (value == state.value.code) return
        edit { it.copy(code = value) }
        if (value.length == 6) submit()
    }

    fun resume(mode: Mode, id: String, email: String) {
        if (!state.value.editable || state.value.step != Step.Email) return
        resumed = mode to id
        mutableState.value = State(mode = mode, step = Step.Resume(id), email = email)
        submit()
    }

    fun submit() {
        if (!canSubmit) return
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

    fun checkPasskey() {
        if (state.value.editable && state.value.step is Step.SecondFactor) {
            send { flow.pollPasskey() }
        }
    }

    fun resendCode() {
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

    fun retire() {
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
                            mutableState.value = state.value.copy(finished = true)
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

internal val AuthenticationException.accountError: AccountError
    get() =
        when (this) {
            is AuthenticationException.IdentityMismatch -> AccountError.IdentityMismatch
            is AuthenticationException.IncorrectPassword -> AccountError.IncorrectPassword
            is AuthenticationException.IncorrectCode -> AccountError.IncorrectCode
            is AuthenticationException.CodeExpired -> AccountError.CodeExpired
            is AuthenticationException.Cancelled,
            is AuthenticationException.RestartRequired -> AccountError.RestartRequired
            is AuthenticationException.RateLimited -> AccountError.RateLimited
            is AuthenticationException.AccountExists -> AccountError.AccountExists
            is AuthenticationException.NotRegistered -> AccountError.NotRegistered
            is AuthenticationException.SignupIncomplete -> AccountError.SignupIncomplete
            is AuthenticationException.Storage -> AccountError.SaveFailed
            is AuthenticationException.Locked -> AccountError.StorageLocked
            is AuthenticationException.Offline -> AccountError.Offline
            is AuthenticationException.Corrupt,
            is AuthenticationException.InvalidState,
            is AuthenticationException.Unavailable -> AccountError.Unavailable
        }
