package io.ente.photos.lab

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import io.ente.accounts.LoginStore
import io.ente.accounts.bindings.AccountSnapshot
import io.ente.accounts.bindings.AuthenticationException
import io.ente.accounts.bindings.DeviceSession
import io.ente.accounts.bindings.SavedLogin
import io.ente.photos.lab.authentication.Authentication
import kotlinx.coroutines.launch

class AccountModel(private val store: LoginStore, private val server: String?) : ViewModel() {
    var authentication by mutableStateOf<Authentication?>(null)
        private set

    var snapshot by mutableStateOf<AccountSnapshot?>(null)
        private set

    var loading by mutableStateOf(false)
        private set

    data class Failure(val message: String, val damagedLogin: SavedLogin? = null)

    var error by mutableStateOf<Failure?>(null)
        private set

    // TODO: Persist this in the app preference store once it is settled, not in the login store.
    var showsNewRecoveryKey by mutableStateOf(false)
        private set

    val hasAccounts: Boolean
        get() = snapshot?.let { it.logins.isNotEmpty() || it.signup != null } == true

    val activeLogin: SavedLogin?
        get() = snapshot?.let { state ->
            state.logins.firstOrNull { it.id == state.selected && !it.paused }
        }

    init {
        restore()
    }

    fun restore() = update()

    private fun finishAuthentication(form: Authentication) = update {
        val id = form.resumedId
        when {
            form.mode == Authentication.Mode.Signup -> showsNewRecoveryKey = true
            id != null && id != snapshot?.selected -> store.select(id)
        }
    }

    suspend fun devices(login: SavedLogin): List<DeviceSession> =
        try {
            store.devices(login.id)
        } catch (failure: AuthenticationException.RestartRequired) {
            if (activeLogin?.id == login.id) snapshot = store.snapshot()
            throw failure
        }

    suspend fun recoveryWords(login: SavedLogin): String = store.recoveryWords(login.id)

    fun dismissNewRecoveryKey() {
        showsNewRecoveryKey = false
    }

    fun closeForm() {
        authentication?.retire()
        authentication = null
        restore()
    }

    fun changeEmail() {
        val form = authentication ?: return
        startForm(form.mode, form.state.value.email)
    }

    fun addAccount() = startForm()

    private fun startForm(
        mode: Authentication.Mode = Authentication.Mode.Login,
        email: String = "",
    ) {
        if (loading) return
        authentication?.retire()
        authentication =
            Authentication(
                store,
                viewModelScope,
                server,
                allowsSignup = snapshot?.signup == null,
                mode,
                email,
                ::finishAuthentication,
            )
    }

    fun reauthenticate(login: SavedLogin) {
        addAccount()
        authentication?.resume(Authentication.Mode.Login, login.id, login.email)
    }

    fun resumeSignup() {
        val pending = snapshot?.signup ?: return
        addAccount()
        authentication?.resume(Authentication.Mode.Signup, pending.id, pending.email)
    }

    fun select(login: SavedLogin) {
        if (login.paused) return reauthenticate(login)
        update {
            try {
                store.select(login.id)
            } catch (_: AuthenticationException.DamagedLogin) {
                error = Failure(Strings.removeDamagedLogin(login.email), login)
            }
        }
    }

    fun logout(id: String) = update {
        val revocation = store.logout(id) ?: return@update
        viewModelScope.launch {
            try {
                revocation.await()
            } catch (_: AuthenticationException) {
                error = Failure(Strings.revocationFailed)
            }
        }
    }

    fun dismissError() {
        error = null
    }

    override fun onCleared() {
        authentication?.retire()
    }

    private fun update(operation: suspend () -> Unit = {}) {
        if (loading) return
        loading = true
        error = null
        viewModelScope.launch {
            try {
                operation()
                snapshot =
                    try {
                        store.snapshot()
                    } catch (failure: AuthenticationException) {
                        snapshot = null
                        throw failure
                    }
            } catch (failure: AuthenticationException) {
                error = Failure(failure.storageMessage)
            }
            authentication?.retire()
            authentication = null
            loading = false
            if (snapshot != null && !hasAccounts) addAccount()
        }
    }
}

internal val AuthenticationException.storageMessage: String
    get() =
        when (this) {
            is AuthenticationException.Locked -> Strings.unlockDevice
            is AuthenticationException.DamagedLogin -> Strings.damagedLogin
            is AuthenticationException.Corrupt -> Strings.savedAccountsDamaged
            is AuthenticationException.RestartRequired -> Strings.sessionExpired
            is AuthenticationException.IncorrectPassword,
            is AuthenticationException.IncorrectCode,
            is AuthenticationException.CodeExpired,
            is AuthenticationException.RateLimited,
            is AuthenticationException.AccountExists,
            is AuthenticationException.NotRegistered,
            is AuthenticationException.SignupIncomplete,
            is AuthenticationException.InvalidState,
            is AuthenticationException.IdentityMismatch,
            is AuthenticationException.Storage,
            is AuthenticationException.Cancelled,
            is AuthenticationException.Offline,
            is AuthenticationException.Unavailable -> Strings.savedAccountsUnavailable
        }
