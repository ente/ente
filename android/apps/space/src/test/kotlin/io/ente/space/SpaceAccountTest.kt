package io.ente.space

import io.ente.accounts.bindings.AccountSnapshot
import io.ente.accounts.bindings.SavedLogin
import io.ente.space.account.Authentication
import io.ente.space.bindings.AvatarChange
import io.ente.space.bindings.Feed
import io.ente.space.bindings.NoHandle
import io.ente.space.bindings.People
import io.ente.space.bindings.Person
import io.ente.space.bindings.SpaceException
import io.ente.space.bindings.SpaceLogin
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class SpaceAccountTest {
    private val savedLogin =
        SavedLogin("login-1", "https://staging.example", 1, false, "noor@ente.io")
    private val cachedSpace = Person("me", "noor", "Noor", null)
    private val freshSpace = Person("me", "noor", "Noor K", "avatar/me")

    private var savedWidget = setOf("mira")
    private val model = SpaceModel(savedWidget) { savedWidget = it }
    private val host = FakeHost()

    private fun account(server: String? = null) =
        SpaceAccount(
            server,
            model,
            host,
            CoroutineScope(SupervisorJob() + Dispatchers.Unconfined),
            Dispatchers.Unconfined,
            Dispatchers.Unconfined,
        )

    @Test
    fun startsAtWelcomePausedOrRecoveryKey() {
        val welcome = account("https://staging.example")
        assertEquals(Stage.Welcome, welcome.stage)
        assertNull(welcome.email)
        assertEquals("https://staging.example", welcome.server)
        assertEquals(1, host.widgetRevokes)

        host.login = savedLogin.copy(paused = true)
        val paused = account()
        assertEquals(Stage.SignInAgain, paused.stage)
        assertEquals(savedLogin.email, paused.email)
        assertNull(paused.server)
        assertEquals(2, host.widgetRevokes)

        val session = FakeSession(host.events, liveSpace = freshSpace)
        host.login = savedLogin
        host.unsavedRecoveryKey = savedLogin.id
        host.signedIn = session
        val recovery = account()
        assertEquals(Stage.RecoveryKey, recovery.stage)
        recovery.recoveryKeySaved()
        assertNull(host.unsavedRecoveryKey)
        assertEquals(Stage.Joined, recovery.stage)
        assertEquals("Noor K", model.me.name)
    }

    @Test
    fun restoreWithCredentialEntersHomeFromCacheAndLoadsFreshSpace() {
        val gate = CompletableDeferred<Unit>()
        val session =
            FakeSession(host.events, cached = cachedSpace, liveSpace = freshSpace, spaceGate = gate)
        host.login = savedLogin
        host.restored = session

        val account = account()
        assertEquals(Stage.Joined, account.stage)
        assertFalse(account.loaded)
        assertEquals("Noor", model.me.name)
        assertEquals(listOf("restore:login-1"), host.events)

        gate.complete(Unit)
        assertTrue(account.loaded)
        assertEquals("Noor K", model.me.name)
    }

    @Test
    fun restoreWithCredentialStaysJoinedOnNetworkFailureAndConnectsWithoutCache() {
        val offline =
            FakeSession(
                host.events,
                cached = cachedSpace,
                spaceFailure = SpaceException.Network(),
            )
        host.login = savedLogin
        host.restored = offline
        val joined = account()
        assertEquals(Stage.Joined, joined.stage)
        assertFalse(joined.loaded)
        assertEquals("Noor", model.me.name)

        host.events.clear()
        host.restored = FakeSession(host.events, cached = null, liveSpace = null)
        val noProfile = account()
        assertEquals(Stage.NewProfile, noProfile.stage)
        assertEquals(listOf("restore:login-1"), host.events)
    }

    @Test
    fun restoreWithoutCredentialConnectsWhenSetupWasInterrupted() {
        val session = FakeSession(host.events, liveSpace = freshSpace)
        host.login = savedLogin
        host.restored = null
        host.signedIn = session

        val account = account()
        assertEquals(Stage.Joined, account.stage)
        assertTrue(account.loaded)
        assertEquals(listOf("restore:login-1", "signIn:login-1"), host.events)
    }

    @Test
    fun anInterruptedSetupIsTriedAgainAndEndsWithTheLoginItWasFor() {
        host.login = savedLogin
        host.restored = null
        host.signInFailure = SpaceException.Network()
        val offline = account()
        val failed = offline.stage as Stage.Failed
        assertEquals(R.string.account_error_offline, failed.message)

        host.signInFailure = SpaceException.SignedOut()
        failed.retry()
        assertEquals(Stage.SignInAgain, offline.stage)
        assertEquals(0, host.homeEnters)
    }

    @Test
    fun aSessionThatIsOverAsksForANewSignInWithoutTryingTheOldLogin() {
        host.login = savedLogin
        host.restoreFailure = SpaceException.SignedOut()
        val account = account()
        assertEquals(Stage.SignInAgain, account.stage)
        assertEquals(savedLogin.email, account.email)
        assertEquals(listOf("restore:login-1", "revokeWidget"), host.events)
        assertEquals(0, host.homeEnters)

        host.signedIn = FakeSession(host.events, liveSpace = freshSpace)
        account.finish(Authentication.Mode.Login)
        assertEquals(Stage.Joined, account.stage)
    }

    @Test
    fun logOutClosesTheLoginAndClearsLocalData() {
        host.other = savedLogin.copy(id = "login-2", email = "asha@ente.io")
        val session = FakeSession(host.events, cached = cachedSpace, liveSpace = freshSpace)
        host.login = savedLogin
        host.restored = session
        val account = account()
        assertEquals(Stage.Joined, account.stage)
        host.events.clear()

        account.logOut()
        assertEquals(Stage.Welcome, account.stage)
        assertNull(account.email)
        assertTrue(savedWidget.isEmpty())
        assertEquals(Load.Loading, model.opening)
        assertTrue(session.closed)
        assertEquals(
            listOf(
                "close",
                "revokeWidget",
                "removeSpace:login-1",
                "logout:login-1",
                "removeSpace:login-2",
                "logout:login-2",
            ),
            host.events,
        )
    }

    @Test
    fun signingInAfterLogoutOnlyOpensTheNewAccount() {
        val session = FakeSession(host.events, cached = cachedSpace, liveSpace = freshSpace)
        host.login = savedLogin
        host.restored = session
        val account = account()
        account.logOut()
        host.events.clear()

        val nextLogin = savedLogin.copy(id = "login-2", email = "asha@ente.io")
        val nextSession = FakeSession(host.events, liveSpace = freshSpace)
        host.login = nextLogin
        host.signedIn = nextSession
        account.finish(Authentication.Mode.Login)
        assertEquals(listOf("signIn:login-2"), host.events)
        assertEquals(Stage.Joined, account.stage)
        assertEquals(nextLogin.email, account.email)

        assertTrue(session.closed)
        assertFalse(nextSession.closed)
    }

    @Test
    fun signedOutMovesToSignInAgainAndReconnectingJoinsAgain() {
        val session =
            FakeSession(
                host.events,
                cached = cachedSpace,
                spaceFailure = SpaceException.SignedOut(),
            )
        host.login = savedLogin
        host.restored = session

        val account = account()
        assertEquals(Stage.SignInAgain, account.stage)
        assertEquals(savedLogin.email, account.email)
        assertTrue(session.closed)
        assertEquals(1, host.widgetRevokes)
        assertEquals(Load.Loading, model.opening)

        val renewed = FakeSession(host.events, liveSpace = freshSpace)
        host.signedIn = renewed
        account.finish(Authentication.Mode.Login)
        assertEquals(Stage.Joined, account.stage)
        assertTrue(account.loaded)
        assertEquals("Noor K", model.me.name)

        account.logOut()
        assertEquals(Stage.Welcome, account.stage)
        assertTrue(renewed.closed)
    }

    @Test
    fun unreadableRestoreMovesToSignInAgainAndCanLogOut() {
        host.login = savedLogin
        host.restoreFailure = SpaceException.Unreadable()

        val account = account()
        assertEquals(Stage.SignInAgain, account.stage)
        assertEquals(1, host.widgetRevokes)

        account.logOut()
        assertEquals(Stage.Welcome, account.stage)
        assertNull(account.email)
        assertTrue("removeSpace:login-1" in host.events)
        assertTrue("logout:login-1" in host.events)
    }

    @Test
    fun leavingHomeCancelsABackgroundWidgetRefreshBeforeItCanPublish() = runBlocking {
        val updateGate = CompletableDeferred<Unit>()
        val session = FakeSession(host.events, cached = cachedSpace, liveSpace = freshSpace)
        host.login = savedLogin
        host.restored = session
        host.updateWidgetGate = updateGate
        val account = account()
        assertEquals(Stage.Joined, account.stage)

        val refresh = CoroutineScope(Dispatchers.Unconfined).launch { account.refreshWidget() }
        assertTrue(refresh.isActive)

        account.logOut()
        updateGate.complete(Unit)
        refresh.join()
        assertEquals(0, host.widgetUpdates)
        assertEquals(Stage.Welcome, account.stage)
    }

    private class FakeHost : AccountHost {
        var login: SavedLogin? = null
        var other: SavedLogin? = null
        override var unsavedRecoveryKey: String? = null
        var restored: FakeSession? = null
        var restoreFailure: SpaceException? = null
        var signedIn: FakeSession? = null
        var signInFailure: SpaceException? = null
        var updateWidgetGate: CompletableDeferred<Unit>? = null

        val events = mutableListOf<String>()
        var homeEnters = 0
        var homeLeaves = 0
        var widgetUpdates = 0
        var widgetRedraws = 0
        var widgetRevokes = 0

        override suspend fun snapshot() =
            AccountSnapshot(listOfNotNull(login, other), null, login?.id)

        override suspend fun logout(id: String) {
            events += "logout:$id"
            if (login?.id == id) login = null
            if (other?.id == id) other = null
        }

        override suspend fun recoveryWords(id: String) = "words"

        override fun authForm(
            scope: CoroutineScope,
            server: String?,
            allowsSignup: Boolean,
            mode: Authentication.Mode,
            email: String,
            finish: (Authentication) -> Unit,
        ): Authentication = error("unused in unit tests")

        override fun restore(id: String): SpaceLogin? {
            events += "restore:$id"
            restoreFailure?.let { throw it }
            return restored
        }

        override suspend fun signIn(id: String): SpaceLogin {
            events += "signIn:$id"
            signInFailure?.let { throw it }
            return checkNotNull(signedIn)
        }

        override fun removeSpace(id: String) {
            events += "removeSpace:$id"
        }

        override fun enterHome() {
            homeEnters += 1
        }

        override fun leaveHome() {
            homeLeaves += 1
        }

        override suspend fun followWidget(model: SpaceModel) = Unit

        override suspend fun updateWidget(model: SpaceModel) {
            updateWidgetGate?.await()
            widgetUpdates += 1
        }

        override suspend fun redrawWidget() {
            widgetRedraws += 1
        }

        override suspend fun revokeWidget() {
            widgetRevokes += 1
            events += "revokeWidget"
        }
    }

    private class FakeSession(
        private val events: MutableList<String>,
        var cached: Person? = null,
        var liveSpace: Person? = null,
        var spaceFailure: SpaceException? = null,
        var spaceGate: CompletableDeferred<Unit>? = null,
    ) : SpaceLogin(NoHandle) {
        var closed = false

        override fun cachedSpace() = cached

        override suspend fun space(): Person? {
            spaceGate?.await()
            spaceFailure?.let { throw it }
            return liveSpace
        }

        override suspend fun createSpace(username: String, name: String) =
            Person("me", username, name, null)

        override suspend fun updateProfile(name: String, username: String, avatar: AvatarChange) =
            checkNotNull(liveSpace).copy(name = name, username = username)

        override suspend fun usernameAvailable(username: String) = true

        override fun close() {
            closed = true
            events += "close"
        }

        override fun cachedFeed() = null

        override fun cachedOwnPosts() = null

        override fun cachedPeople() = null

        override suspend fun feed(cursor: String?) = Feed(emptyList(), null)

        override suspend fun ownPosts(cursor: String?) = Feed(emptyList(), null)

        override suspend fun people() = People(emptyList(), emptyList(), emptyList())

        override fun markFeedSeen() = Unit
    }
}
