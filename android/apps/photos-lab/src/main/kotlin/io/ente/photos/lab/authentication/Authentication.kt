package io.ente.photos.lab.authentication

import androidx.annotation.MainThread
import io.ente.accounts.LoginStore
import io.ente.accounts.bindings.AuthenticationException
import io.ente.accounts.bindings.AuthenticationStep
import kotlinx.coroutines.CancellationException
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
    private val server: String? = null,
    val allowsSignup: Boolean = true,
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

        class SaveRecoveryKey(val words: String) : Step

        data object RetrySave : Step

        data object Complete : Step

        data object Retired : Step
    }

    data class State(
        val mode: Mode = Mode.Login,
        val step: Step = Step.Email,
        val email: String = "",
        val password: String = "",
        val confirmation: String = "",
        val agreedToTerms: Boolean = false,
        val code: String = "",
        val savedRecoveryKey: Boolean = false,
        val busy: Boolean = false,
        val error: AccountError? = null,
        val codeSent: Boolean = false,
    ) {
        val passwordsMatch: Boolean
            get() = password.isNotEmpty() && password == confirmation

        val editable: Boolean
            get() =
                !busy &&
                    error != AccountError.RestartRequired &&
                    step != Step.Complete &&
                    step != Step.Retired

        override fun toString(): String = "Authentication.State(step=$step, busy=$busy)"
    }

    private val flow = store.authFlow()
    private val mutableState = MutableStateFlow(State())
    val state = mutableState.asStateFlow()
    val mode: Mode
        get() = state.value.mode

    var resumedLoginId: String? = null
        private set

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
                is Step.SaveRecoveryKey -> current.savedRecoveryKey
                Step.Complete,
                Step.Retired -> false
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
        edit { it.copy(code = value.filter { c -> c in '0'..'9' }.take(6)) }
    }

    fun acknowledgeRecoveryKey(value: Boolean) {
        edit { it.copy(savedRecoveryKey = value) }
    }

    fun resume(mode: Mode, id: String, email: String) {
        if (!state.value.editable || state.value.step != Step.Email) return
        if (mode == Mode.Login) resumedLoginId = id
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
                is Step.SaveRecoveryKey -> flow.finishSignup()
                Step.Complete,
                Step.Retired -> error("Form is closed")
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
        mutableState.value = current.copy(busy = true, error = null, code = "", codeSent = false)
        job = scope.launch {
            try {
                translateErrors { flow.resendCode() }
                ensureActive()
                mutableState.value = state.value.copy(busy = false, codeSent = true)
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                ensureActive()
                mutableState.value =
                    state.value.copy(
                        busy = false,
                        error = (error as? AccountException)?.error ?: AccountError.Unavailable,
                    )
            }
        }
    }

    fun retire() {
        if (state.value.step == Step.Retired) return
        job?.cancel()
        flow.cancel()
        flow.close()
        mutableState.value = State(mode = mode, step = Step.Retired)
    }

    private fun edit(change: (State) -> State) {
        if (state.value.editable)
            mutableState.value = change(state.value).copy(error = null, codeSent = false)
    }

    private fun send(operation: suspend () -> AuthenticationStep) {
        mutableState.value = state.value.copy(busy = true, error = null, codeSent = false)
        job = scope.launch {
            try {
                val result = translateErrors(operation)
                ensureActive()
                val step =
                    when (result) {
                        AuthenticationStep.EmailCode -> Step.EmailCode
                        AuthenticationStep.Password ->
                            if (mode == Mode.Signup) Step.NewPassword else Step.Password
                        is AuthenticationStep.SecondFactor ->
                            Step.SecondFactor(result.totp, result.passkeyUrl)
                        AuthenticationStep.Waiting ->
                            throw AccountException(AccountError.VerificationPending)
                        is AuthenticationStep.RecoveryKey -> Step.SaveRecoveryKey(result.v1)
                        AuthenticationStep.RetrySave -> Step.RetrySave
                        AuthenticationStep.Complete -> Step.Complete
                    }
                mutableState.value =
                    State(mode, step, email = if (step == Step.Complete) "" else state.value.email)
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                ensureActive()
                mutableState.value =
                    state.value.copy(
                        busy = false,
                        error = (error as? AccountException)?.error ?: AccountError.Unavailable,
                    )
            }
        }
    }

    private suspend fun <T> translateErrors(operation: suspend () -> T): T =
        try {
            withContext(Dispatchers.IO) { operation() }
        } catch (error: AuthenticationException) {
            throw AccountException(
                when (error) {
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
                    is AuthenticationException.Corrupt,
                    is AuthenticationException.InvalidState,
                    is AuthenticationException.Unavailable -> AccountError.Unavailable
                }
            )
        }
}
