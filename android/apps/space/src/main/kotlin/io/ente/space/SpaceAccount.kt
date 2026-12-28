package io.ente.space

import android.content.Context.MODE_PRIVATE
import androidx.annotation.StringRes
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import io.ente.accounts.LoginStore
import io.ente.accounts.bindings.AccountSnapshot
import io.ente.accounts.bindings.AuthenticationException
import io.ente.accounts.bindings.PendingSignup
import io.ente.accounts.bindings.SavedLogin
import io.ente.space.account.Authentication
import io.ente.space.account.storageMessage
import io.ente.space.bindings.AvatarChange
import io.ente.space.bindings.Person
import io.ente.space.bindings.SpaceException
import io.ente.space.bindings.SpaceLogin
import io.ente.space.bindings.spaceRemove
import io.ente.space.bindings.spaceRestore
import io.ente.space.bindings.spaceSignIn
import io.ente.space.ui.videoFolder
import java.io.File
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.cancel
import kotlinx.coroutines.cancelChildren
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

private const val ClientPackage = "io.ente.space"

// TODO: Switch to a dedicated Space callback once Accounts web accepts it.
private const val PasskeyRedirect = "ente-cli://passkey"

private const val UnsavedRecoveryKey = "unsavedRecoveryKey"

private val AccountSnapshot.login: SavedLogin?
    get() = logins.firstOrNull { it.id == selected } ?: logins.lastOrNull()

internal interface AccountHost {
    var unsavedRecoveryKey: String?

    suspend fun snapshot(): AccountSnapshot

    suspend fun logout(id: String)

    suspend fun recoveryWords(id: String): String

    fun authForm(
        scope: CoroutineScope,
        server: String?,
        allowsSignup: Boolean,
        mode: Authentication.Mode,
        email: String,
        finish: (Authentication) -> Unit,
    ): Authentication

    fun restore(id: String): SpaceLogin?

    suspend fun signIn(id: String): SpaceLogin

    fun removeSpace(id: String)

    fun enterHome()

    fun leaveHome()

    suspend fun followWidget(model: SpaceModel)

    suspend fun updateWidget(model: SpaceModel)

    suspend fun redrawWidget()

    suspend fun revokeWidget()
}

private class LiveAccountHost(
    private val app: SpaceApp,
    private val pictures: Pictures,
    private val widget: WidgetWriter,
) : AccountHost {
    private val accounts = LoginStore(app, ClientPackage, BuildConfig.VERSION_NAME, PasskeyRedirect)
    private val root = File(app.noBackupFilesDir, "space").path
    private val preferences = app.getSharedPreferences("account", MODE_PRIVATE)

    override var unsavedRecoveryKey: String?
        get() = preferences.getString(UnsavedRecoveryKey, null)
        set(value) {
            preferences
                .edit()
                .apply {
                    if (value == null) remove(UnsavedRecoveryKey)
                    else putString(UnsavedRecoveryKey, value)
                }
                .apply()
        }

    override suspend fun snapshot() = accounts.snapshot()

    override suspend fun logout(id: String) {
        accounts.logout(id)
    }

    override suspend fun recoveryWords(id: String) = accounts.recoveryWords(id)

    override fun authForm(
        scope: CoroutineScope,
        server: String?,
        allowsSignup: Boolean,
        mode: Authentication.Mode,
        email: String,
        finish: (Authentication) -> Unit,
    ) = Authentication(accounts, scope, server, allowsSignup, mode, email, finish)

    override fun restore(id: String): SpaceLogin? = spaceRestore(accounts.rustStore, id, root)

    override suspend fun signIn(id: String): SpaceLogin = spaceSignIn(accounts.rustStore, id, root)

    override fun removeSpace(id: String) = spaceRemove(id, root)

    override fun enterHome() {
        app.videoFolder.deleteRecursively()
        app.clipFolder.deleteRecursively()
        // Stopping an app from the system settings also drops its jobs.
        WidgetRefresh.keep(app)
    }

    override fun leaveHome() {
        pictures.clear()
        app.videoFolder.deleteRecursively()
        app.clipFolder.deleteRecursively()
    }

    override suspend fun followWidget(model: SpaceModel) = widget.follow(model)

    override suspend fun updateWidget(model: SpaceModel) = widget.update(model)

    override suspend fun redrawWidget() {
        widget.redraw()
    }

    override suspend fun revokeWidget() = widget.revoke()
}

sealed interface Stage {
    data object Starting : Stage

    data object Welcome : Stage

    class UnfinishedSignup(val pending: PendingSignup) : Stage

    class Authenticating(val form: Authentication) : Stage

    data object RecoveryKey : Stage

    data object SettingUp : Stage

    data object SignInAgain : Stage

    class Failed(@get:StringRes val message: Int, val retry: () -> Unit) : Stage

    data object NewProfile : Stage

    data object Joined : Stage
}

class SpaceAccount
internal constructor(
    val server: String?,
    private val model: SpaceModel,
    private val host: AccountHost,
    private val scope: CoroutineScope,
    private val homeDispatcher: CoroutineDispatcher,
    private val io: CoroutineDispatcher,
) {
    internal constructor(
        app: SpaceApp,
        server: String?,
        model: SpaceModel,
        pictures: Pictures,
        widget: WidgetWriter,
    ) : this(
        server,
        model,
        LiveAccountHost(app, pictures, widget),
        MainScope(),
        Dispatchers.Main.immediate,
        Dispatchers.IO,
    )

    private var saved by mutableStateOf<SavedLogin?>(null)
    private var login: SpaceLogin? = null
    private var space by mutableStateOf<Person?>(null)
    private var loading: Deferred<Unit>? = null
    private var running: Job? = null
    private var home: CoroutineScope? = null
    private var following: Job? = null

    var stage by mutableStateOf<Stage>(Stage.Starting)
        private set

    val email
        get() = saved?.email

    val loaded
        get() = space != null

    init {
        step {
            val saved = host.snapshot().login
            this.saved = saved
            when {
                saved == null -> {
                    stage = Stage.Welcome
                    leaveHome()
                }
                saved.paused -> askToSignInAgain()
                saved.id == host.unsavedRecoveryKey -> stage = Stage.RecoveryKey
                else -> restore(saved)
            }
        }
    }

    fun signUp() = authenticate(Authentication.Mode.Signup)

    fun signIn() = authenticate(Authentication.Mode.Login)

    fun signInAgain() {
        val saved = checkNotNull(saved)
        val form = form(Authentication.Mode.Login, allowsSignup = false)
        form.resume(Authentication.Mode.Login, saved.id, saved.email)
        stage = Stage.Authenticating(form)
    }

    fun resumeSignup(pending: PendingSignup) {
        val form = form(Authentication.Mode.Signup, allowsSignup = false)
        form.resume(Authentication.Mode.Signup, pending.id, pending.email)
        stage = Stage.Authenticating(form)
    }

    fun discardSignup(pending: PendingSignup) = step {
        host.logout(pending.id)
        stage = Stage.Welcome
    }

    fun changeEmail(form: Authentication) {
        form.retire()
        stage = Stage.Authenticating(form(form.mode, form.allowsSignup, form.state.value.email))
    }

    fun closeForm() {
        (stage as? Stage.Authenticating)?.form?.retire()
        stage = if (saved == null) Stage.Welcome else Stage.SignInAgain
    }

    suspend fun recoveryWords(): String = host.recoveryWords(checkNotNull(saved).id)

    fun recoveryKeySaved() = step {
        host.unsavedRecoveryKey = null
        connect()
    }

    suspend fun load() {
        val current = loading?.takeIf { it.isActive } ?: scope.async { fetch() }
        loading = current
        current.await()
    }

    suspend fun isFree(username: String): Boolean = ask { login().usernameAvailable(username) }

    // Finishes in this scope, so a rotation cannot leave half of it done.
    suspend fun save(name: String, username: String, picture: AvatarChange) =
        scope.async { write(name, username, picture) }.await()

    // For as long as there is a screen. A background run writes the widget once, by itself.
    fun followWidget() {
        if (following?.isActive != true) following = home?.launch { host.followWidget(model) }
    }

    // Without the app on screen. This process may have started only for it, so the saved login can
    // still be on its way back.
    suspend fun refreshWidget() {
        running?.join()
        val home = home ?: return
        if (stage != Stage.Joined) return
        val job = home.launch {
            if (model.refresh()) host.updateWidget(model) else host.redrawWidget()
        }
        try {
            job.join()
        } finally {
            job.cancel()
        }
    }

    fun logOut() {
        if (saved == null) return
        stage = Stage.Starting
        scope.coroutineContext.cancelChildren()
        forgetSpace()
        leaveHome()
        model.saveWidget(emptySet())
        step {
            for (login in host.snapshot().logins) {
                withContext(io) { host.removeSpace(login.id) }
                host.logout(login.id)
            }
            saved = null
            stage = Stage.Welcome
        }
    }

    private fun authenticate(mode: Authentication.Mode) = step {
        val pending = host.snapshot().signup
        stage =
            if (mode == Authentication.Mode.Signup && pending != null) {
                Stage.UnfinishedSignup(pending)
            } else {
                Stage.Authenticating(form(mode, allowsSignup = pending == null))
            }
    }

    private fun form(mode: Authentication.Mode, allowsSignup: Boolean, email: String = "") =
        host.authForm(scope, server, allowsSignup, mode, email, ::finish)

    private fun finish(form: Authentication) {
        form.retire()
        finish(form.mode)
    }

    internal fun finish(mode: Authentication.Mode) {
        forgetSpace()
        step {
            val saved = checkNotNull(host.snapshot().login)
            this.saved = saved
            if (mode == Authentication.Mode.Signup) {
                host.unsavedRecoveryKey = saved.id
                stage = Stage.RecoveryKey
            } else {
                connect()
            }
        }
    }

    private suspend fun restore(saved: SavedLogin) {
        val restored = ask { host.restore(saved.id) }
        if (restored == null) return connect()
        login = restored
        val cached = ask { restored.cachedSpace() }
        if (cached == null) return connect()
        show(cached)
        enterHome()
        scope.launch {
            try {
                load()
            } catch (_: SpaceException) {
                // The profile screen loads again and says what went wrong.
            }
        }
    }

    private suspend fun connect() {
        stage = Stage.SettingUp
        if (login == null) {
            val id = checkNotNull(saved).id
            login = ask { host.signIn(id) }
        }
        load()
    }

    private suspend fun fetch() {
        val space = ask { login().space() }
        if (space == null) {
            stage = Stage.NewProfile
            return
        }
        accept(space)
        enterHome()
    }

    private suspend fun write(name: String, username: String, change: AvatarChange) {
        val space =
            space
                ?: try {
                    ask { login().createSpace(username, name) }.also(::accept)
                } catch (_: SpaceException.SpaceExists) {
                    return load()
                }
        if (space.username != username || space.name != name || change != AvatarChange.Keep) {
            accept(ask { login().updateProfile(name, username, change) })
        }
        enterHome()
    }

    private fun enterHome() {
        if (stage == Stage.Joined) return
        stage = Stage.Joined
        val home = CoroutineScope(SupervisorJob() + homeDispatcher)
        this.home = home
        model.attach(LiveSpace(this, login()) { model.me }, home)
        host.enterHome()
    }

    private fun askToSignInAgain() {
        if (saved == null) return
        forgetSpace()
        stage = Stage.SignInAgain
        leaveHome()
    }

    private fun leaveHome() {
        home?.cancel()
        home = null
        following = null
        model.detach()
        host.leaveHome()
        scope.launch { host.revokeWidget() }
    }

    private fun accept(space: Person) {
        this.space = space
        show(space)
    }

    private fun show(space: Person) =
        model.show(
            SpacePerson(
                space.id,
                space.name ?: space.username,
                space.username,
                space.picture.orEmpty(),
            )
        )

    // A screen can still be waiting to ask something when its login goes away.
    private fun login() = login ?: throw CancellationException()

    // Closed behind the calls that a screen may just have sent on their way with it.
    private fun forgetSpace() {
        login?.let { scope.launch(io) { it.close() } }
        login = null
        space = null
    }

    internal suspend fun <T> ask(call: suspend () -> T): T =
        try {
            withContext(io) { call() }
        } catch (failure: SpaceException.SignedOut) {
            askToSignInAgain()
            throw failure
        } catch (_: SpaceException.Unreadable) {
            // What was saved for this login no longer opens. Signing in again replaces it.
            askToSignInAgain()
            throw SpaceException.SignedOut()
        }

    private fun step(work: suspend () -> Unit) {
        if (running?.isActive == true) return
        running = scope.launch {
            try {
                work()
            } catch (_: SpaceException.SignedOut) {
                // `ask` has already moved on.
            } catch (failure: SpaceException) {
                stage = Stage.Failed(failure.explanation) { step(work) }
            } catch (failure: AuthenticationException) {
                stage = Stage.Failed(failure.storageMessage) { step(work) }
            }
        }
    }
}
