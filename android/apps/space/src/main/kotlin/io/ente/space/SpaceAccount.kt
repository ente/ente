package io.ente.space

import android.content.Context.MODE_PRIVATE
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.unit.IntSize
import io.ente.accounts.LoginStore
import io.ente.accounts.bindings.AccountSnapshot
import io.ente.accounts.bindings.AuthenticationException
import io.ente.accounts.bindings.PendingSignup
import io.ente.accounts.bindings.SavedLogin
import io.ente.accounts.ui.Authentication
import io.ente.accounts.ui.storageMessage
import io.ente.space.bindings.AvatarChange
import io.ente.space.bindings.Person
import io.ente.space.bindings.SpaceException
import io.ente.space.bindings.SpaceLogin
import io.ente.space.bindings.spaceRemove
import io.ente.space.bindings.spaceRestore
import io.ente.space.bindings.spaceSignIn
import io.ente.space.ui.clearEmojiPickerState
import io.ente.space.ui.videoFolder
import java.io.File
import kotlinx.coroutines.CancellationException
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

private const val ClientPackage = "com.ente.space"
private const val PasskeyRedirect = "entespace://passkey"
private const val UnsavedRecoveryKey = "unsavedRecoveryKey"

private val AccountSnapshot.login: SavedLogin?
    get() = logins.firstOrNull { it.id == selected } ?: logins.lastOrNull()

sealed interface Stage {
    data object Starting : Stage

    data object Welcome : Stage

    class UnfinishedSignup(val pending: PendingSignup) : Stage

    class Authenticating(val form: Authentication) : Stage

    data object RecoveryKey : Stage

    data object SettingUp : Stage

    data object SignInAgain : Stage

    class Failed(val message: String, val retry: () -> Unit) : Stage

    data object NewProfile : Stage

    data object Joined : Stage
}

class SpaceAccount
internal constructor(
    private val app: SpaceApp,
    val server: String?,
    private val model: SpaceModel,
    private val pictures: Pictures,
    private val widget: WidgetSync,
) {
    internal val push: SpacePushController
        get() = app.push

    private val accounts = LoginStore(app, ClientPackage, BuildConfig.VERSION_NAME, PasskeyRedirect)
    private val root = File(app.noBackupFilesDir, "space").path
    private val preferences = app.getSharedPreferences("account", MODE_PRIVATE)
    private val scope = MainScope()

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

    private var unsavedRecoveryKey: String?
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

    init {
        step {
            val current = accounts.snapshot().login
            saved = current
            when {
                current == null -> {
                    app.push.retryPendingLogoutCleanup()
                    stage = Stage.Welcome
                    leaveHome()
                }
                current.paused -> askToSignInAgain()
                current.id == unsavedRecoveryKey -> stage = Stage.RecoveryKey
                else -> restore(current)
            }
        }
    }

    fun handlePasskeyReturn() {
        val form = (stage as? Stage.Authenticating)?.form ?: return
        val step = form.state.value.step as? Authentication.Step.SecondFactor ?: return
        if (step.passkeyURL != null) form.checkPasskey()
    }

    fun signUp() = authenticate(Authentication.Mode.Signup)

    fun signIn() = authenticate(Authentication.Mode.Login)

    fun signInAgain() {
        val current = checkNotNull(saved)
        val form = form(Authentication.Mode.Login, allowsSignup = false)
        form.resume(Authentication.Mode.Login, current.id, current.email)
        stage = Stage.Authenticating(form)
    }

    fun resumeSignup(pending: PendingSignup) {
        val form = form(Authentication.Mode.Signup, allowsSignup = false)
        form.resume(Authentication.Mode.Signup, pending.id, pending.email)
        stage = Stage.Authenticating(form)
    }

    fun discardSignup(pending: PendingSignup) = step {
        accounts.logout(pending.id)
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

    suspend fun recoveryWords(): String = accounts.recoveryWords(checkNotNull(saved).id)

    fun recoveryKeySaved() = step {
        unsavedRecoveryKey = null
        connect()
    }

    suspend fun load() {
        val current = loading?.takeIf { it.isActive } ?: scope.async { fetch() }
        loading = current
        current.await()
    }

    suspend fun isFree(username: String): Boolean = ask { login().usernameAvailable(username) }

    suspend fun save(name: String, username: String, picture: AvatarChange) =
        scope.async { write(name, username, picture) }.await()

    internal fun openWidget(tapID: String, position: String) {
        model.openWidget(scope.async(Dispatchers.IO) { widgetTap(app, tapID, position) })
    }

    fun followWidget() {
        if (following?.isActive != true) following = home?.launch { widget.follow(model) }
    }

    suspend fun refreshWidget() {
        running?.join()
        val home = home ?: return
        if (stage != Stage.Joined) return
        val job = home.launch {
            val refreshed = model.refresh()
            if (model.opening == Load.Ready) widget.update(model)
            if (!refreshed) widget.redraw()
        }
        try {
            job.join()
        } finally {
            job.cancel()
        }
    }

    fun logOut() {
        if (saved == null) return
        val previous = login
        stage = Stage.Starting
        scope.coroutineContext.cancelChildren()
        forgetSpace(close = false)
        app.push.onSignOut(previous)
        leaveHome()
        model.saveWidget(emptySet())
        clearEmojiPickerState(app)
        step {
            for (item in accounts.snapshot().logins) {
                withContext(Dispatchers.IO) { spaceRemove(item.id, root) }
                accounts.logout(item.id)
            }
            saved = null
            stage = Stage.Welcome
        }
    }

    private fun authenticate(mode: Authentication.Mode) = step {
        val pending = accounts.snapshot().signup
        stage =
            if (mode == Authentication.Mode.Signup && pending != null) {
                Stage.UnfinishedSignup(pending)
            } else {
                Stage.Authenticating(form(mode, allowsSignup = pending == null))
            }
    }

    private fun form(mode: Authentication.Mode, allowsSignup: Boolean, email: String = "") =
        Authentication(accounts, scope, server, allowsSignup, mode, email, ::finish)

    private fun finish(form: Authentication) {
        stage = Stage.SettingUp
        form.retire()
        forgetSpace()
        step {
            val current = checkNotNull(accounts.snapshot().login)
            saved = current
            if (form.mode == Authentication.Mode.Signup) {
                unsavedRecoveryKey = current.id
                stage = Stage.RecoveryKey
            } else {
                connect()
            }
        }
    }

    private suspend fun restore(current: SavedLogin) {
        val restored =
            ask { spaceRestore(accounts.rustStore, current.id, root) } ?: return connect()
        login = restored
        val cached = ask { restored.cachedSpace() } ?: return connect()
        accept(cached)
        enterHome()
        scope.launch {
            try {
                load()
            } catch (_: SpaceException) {}
        }
    }

    private suspend fun connect() {
        stage = Stage.SettingUp
        if (login == null) {
            val id = checkNotNull(saved).id
            login = ask { spaceSignIn(accounts.rustStore, id, root) }
        }
        load()
    }

    private suspend fun fetch() {
        val session = login()
        val known = space
        val current = ask { session.space() }
        if (login !== session || space != known) return
        if (current == null) {
            stage = Stage.NewProfile
            return
        }
        accept(current)
        enterHome()
    }

    private suspend fun write(name: String, username: String, change: AvatarChange) {
        accept(ask { login().saveProfile(name, username, change) })
        enterHome()
    }

    private fun enterHome() {
        if (stage == Stage.Joined) return
        stage = Stage.Joined
        val home = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
        this.home = home
        model.attach(this, login(), home)
        val currentLogin = login
        val currentSaved = saved
        val currentSpace = space
        if (currentLogin != null && currentSaved != null && currentSpace != null) {
            app.push.attach(currentLogin, currentSaved.id, currentSpace.id)
            app.push.setForegroundHandler { model.refreshForPush(it) }
        }
        app.videoFolder.deleteRecursively()
        app.clipFolder.deleteRecursively()
        WidgetRefresh.keep(app)
    }

    internal fun syncPushContacts(friends: List<io.ente.space.bindings.Friend>) {
        val loginId = saved?.id ?: return
        val contacts = friends.map { friend ->
            PushContact(
                id = friend.person.id,
                name = friend.person.name,
                picture = friend.person.picture,
            )
        }
        app.push.syncContacts(loginId, contacts) { pictureId ->
            withContext(Dispatchers.Main) {
                pictures.load(pictureId, IntSize(128, 128))?.asAndroidBitmap()
            }
        }
    }

    private fun askToSignInAgain() {
        if (saved == null) return
        val previous = login
        forgetSpace(close = false)
        app.push.onSignOut(previous)
        stage = Stage.SignInAgain
        leaveHome()
    }

    private fun leaveHome() {
        app.push.setForegroundHandler(null)
        home?.cancel()
        home = null
        following = null
        model.detach()
        pictures.clear()
        app.videoFolder.deleteRecursively()
        app.clipFolder.deleteRecursively()
        scope.launch { widget.revoke() }
    }

    private fun accept(person: Person) {
        space = person
        model.show(person)
    }

    internal fun evictPicture(id: String) = pictures.evict(id)

    internal fun evictPictures() = pictures.evictDecoded()

    private fun login() = login ?: throw CancellationException()

    private fun forgetSpace(close: Boolean = true) {
        if (close) login?.let { scope.launch(Dispatchers.IO) { it.close() } }
        login = null
        space = null
    }

    internal suspend fun <T> ask(call: suspend () -> T): T =
        try {
            withContext(Dispatchers.IO) { call() }
        } catch (failure: SpaceException.SignedOut) {
            askToSignInAgain()
            throw failure
        } catch (_: SpaceException.Unreadable) {
            askToSignInAgain()
            throw SpaceException.SignedOut()
        }

    private fun step(work: suspend () -> Unit) {
        if (running?.isActive == true) return
        running = scope.launch {
            try {
                work()
            } catch (_: SpaceException.SignedOut) {} catch (failure: SpaceException) {
                stage = Stage.Failed(failure.explanationText()) { step(work) }
            } catch (failure: AuthenticationException) {
                stage = Stage.Failed(failure.storageMessage) { step(work) }
            }
        }
    }
}
