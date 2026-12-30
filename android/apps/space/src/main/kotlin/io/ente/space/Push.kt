package io.ente.space

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.BitmapShader
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Shader
import android.net.Uri
import android.os.Build
import android.util.Base64
import io.ente.keychain.DamagedItemException
import io.ente.keychain.KeychainItem
import io.ente.space.bindings.Post
import io.ente.space.bindings.PushPlatform
import io.ente.space.bindings.SpaceException
import io.ente.space.bindings.SpaceLogin
import io.ente.space.bindings.decryptSpaceNotification
import io.ente.space.bindings.generatePushKey
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.security.GeneralSecurityException
import java.security.MessageDigest
import java.security.ProviderException
import java.util.concurrent.atomic.AtomicLong
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.json.JSONException
import org.json.JSONObject

internal const val PushCiphertextField = "notificationCiphertext"
private const val PushActionTap = "io.ente.space.PUSH_TAP"
private const val PushScheme = "entespace"
private const val PushHost = "push"
private const val PushExtraCiphertext = "push_ciphertext"
private const val PushNotificationId = 1

private const val ChannelMessages = "space_messages"
private const val ChannelPosts = "space_posts"
private const val ChannelFriends = "space_friends"

private const val PrefsName = "push"
private const val PrefEnabled = "enabled"
private const val PrefLastRegisteredAt = "lastRegisteredAtMs"
private const val PrefLastRegisteredTokenDigest = "lastRegisteredTokenDigest"
private const val PrefLegacyLastRegisteredToken = "lastRegisteredToken"
private const val PrefLastRegisteredLogin = "lastRegisteredLoginId"
private const val PrefPendingTokenDelete = "pendingTokenDelete"
private const val ReregisterIntervalMs = 14L * 24L * 60L * 60L * 1000L
private const val SupportedPayloadVersion = 1
private const val AvatarsDirName = "push-avatars"
private const val MaxAvatarBytes = 65_536
private const val AvatarJpegQuality = 82
private const val PrivateKeyBytes = 32
private const val PublicKeyBytes = 1216
private const val MinCiphertextBytes = 1137
private const val MaxCiphertextBytes = 4096
private const val MaxCiphertextBase64Chars = 6000

private const val PushKindPostCreated = "post_created"
private const val PushKindPostLiked = "post_liked"
private const val PushKindComment = "comment"
private const val PushKindCommentReply = "comment_reply"
private const val PushKindCommentReaction = "comment_reaction"
private const val PushKindMessageSent = "message_sent"
private const val PushKindPostReplied = "post_replied"
private const val PushKindMessageLiked = "message_liked"
private const val PushKindPokeSent = "poke_sent"
private const val PushKindFriendRequested = "friend_requested"
private const val PushKindFriendAdded = "friend_added"

internal interface PushTransport {
    val supported: Boolean

    suspend fun token(): String?

    suspend fun deleteToken(): Boolean

    fun setAutoInitEnabled(enabled: Boolean)
}

data class PushEvent(
    val kind: String,
    val actorSpaceId: String,
    val actorSlug: String,
    val postSpaceId: String?,
    val postId: Long?,
)

sealed interface PushTap {
    data class Post(val authorId: String, val postId: Long) : PushTap

    data class Chat(val friendId: String) : PushTap

    data class Poke(val actorId: String, val actorName: String) : PushTap

    data object Friends : PushTap

    data object Home : PushTap

    data class Encrypted(val ciphertext: String) : PushTap
}

internal sealed interface PostCheckResult {
    data class Found(val post: Post) : PostCheckResult

    data object Unavailable : PostCheckResult

    data object Offline : PostCheckResult
}

private class StoredPushKey(
    val loginId: String,
    val mySpaceId: String,
    val privateKey: ByteArray,
    val publicKey: ByteArray,
)

private sealed interface KeyLookup {
    data class Found(val key: StoredPushKey) : KeyLookup

    data object Absent : KeyLookup

    data object Damaged : KeyLookup

    data object Locked : KeyLookup
}

private data class ForegroundState(
    val isForeground: Boolean = false,
    val activeChatId: String? = null,
    val activePostId: Long? = null,
)

private data class PushSession(val login: SpaceLogin, val loginId: String, val mySpaceId: String)

internal data class PushContact(val id: String, val name: String?, val picture: String?)

private data class StoredContacts(
    val names: Map<String, String>,
    val avatarIds: Map<String, String>,
)

private data class NotificationSpec(
    val channelId: String,
    val tag: String,
    val body: String,
    val ciphertext: String,
    val largeIcon: Bitmap? = null,
)

internal class SpacePushController(
    private val context: Context,
    private val transport: PushTransport,
) {
    private val prefs = context.getSharedPreferences(PrefsName, Context.MODE_PRIVATE)
    private val manager = context.getSystemService(NotificationManager::class.java)
    private val keyItem = KeychainItem(context, "space.push", "key")
    private val namesItem = KeychainItem(context, "space.push", "names")
    private val avatarsDir = File(context.noBackupFilesDir, AvatarsDirName)
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val mutex = Mutex()
    private val stateLock = Any()
    private val epoch = AtomicLong(0L)
    private val tokenGeneration = AtomicLong(0L)

    @Volatile private var session: PushSession? = null
    @Volatile private var foreground = ForegroundState()
    @Volatile private var onForegroundEvent: ((PushEvent) -> Unit)? = null
    @Volatile private var latestContacts: List<PushContact> = emptyList()
    @Volatile private var avatarFetcher: (suspend (String) -> Bitmap?)? = null
    @Volatile private var avatarSyncJob: Job? = null

    val supported: Boolean
        get() = transport.supported

    val userEnabled: Boolean
        get() = prefs.getBoolean(PrefEnabled, false)

    fun hasSystemPermission(): Boolean {
        if (!manager.areNotificationsEnabled()) return false
        return Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU ||
            context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
                PackageManager.PERMISSION_GRANTED
    }

    fun isActive(): Boolean = supported && userEnabled && hasSystemPermission()

    fun setForegroundHandler(handler: ((PushEvent) -> Unit)?) {
        onForegroundEvent = handler
    }

    fun setForeground(isForeground: Boolean) {
        foreground = foreground.copy(isForeground = isForeground)
    }

    fun setActiveScreen(chatFriendId: String?, postId: Long?) {
        foreground = foreground.copy(activeChatId = chatFriendId, activePostId = postId)
    }

    fun attach(login: SpaceLogin, loginId: String, mySpaceId: String) {
        session = PushSession(login, loginId, mySpaceId)
        if (!supported) return
        ensureChannels()
        scope.launch {
            if (!userEnabled && prefs.getBoolean(PrefPendingTokenDelete, false)) {
                mutex.withLock { retryPendingTokenDeleteLocked() }
            } else {
                sync(force = false)
            }
        }
    }

    fun onForeground() {
        if (!supported) return
        scope.launch {
            if (!userEnabled && prefs.getBoolean(PrefPendingTokenDelete, false)) {
                mutex.withLock { retryPendingTokenDeleteLocked() }
            } else if (session != null) {
                sync(force = false)
            }
        }
    }

    fun onNewToken(token: String) {
        if (!supported || token.isBlank() || !userEnabled || session == null) return
        val gen = tokenGeneration.incrementAndGet()
        scope.launch { sync(force = false, providedToken = token, tokenGen = gen) }
    }

    fun retryPendingLogoutCleanup() {
        if (!supported || session != null || !prefs.getBoolean(PrefPendingTokenDelete, false)) {
            return
        }
        scope.launch {
            mutex.withLock {
                if (session == null) {
                    retryPendingTokenDeleteLocked()
                }
            }
        }
    }

    private suspend fun retryPendingTokenDeleteLocked() {
        if (!userEnabled && prefs.getBoolean(PrefPendingTokenDelete, false)) {
            transport.setAutoInitEnabled(false)
            val active = session
            if (active != null) {
                try {
                    active.login.unregisterPushToken()
                } catch (_: SpaceException) {}
            }
            if (transport.deleteToken() && !userEnabled) {
                prefs.edit().remove(PrefPendingTokenDelete).apply()
            }
        }
    }

    fun syncContacts(
        loginId: String,
        contacts: List<PushContact>,
        fetchAvatar: suspend (String) -> Bitmap?,
    ) {
        latestContacts = contacts
        avatarFetcher = fetchAvatar
        if (!supported || !userEnabled || session?.loginId != loginId) {
            avatarSyncJob?.cancel()
            avatarSyncJob = null
            return
        }
        val names = buildMap {
            for (contact in contacts) {
                val display = contact.name?.takeIf(String::isNotBlank) ?: continue
                put(contact.id, display)
            }
        }
        val startEpoch = epoch.get()
        avatarSyncJob?.cancel()
        avatarSyncJob = scope.launch {
            val existing = synchronized(stateLock) { readContacts(loginId).avatarIds }
            val nextAvatarIds = mutableMapOf<String, String>()
            val keepFiles = mutableSetOf<String>()
            for (contact in contacts) {
                val picture = contact.picture?.takeIf(String::isNotBlank) ?: continue
                val fileName = avatarFileName(loginId, contact.id)
                val file = File(avatarsDir, fileName)
                if (existing[contact.id] == picture && file.isFile) {
                    keepFiles += fileName
                    nextAvatarIds[contact.id] = picture
                    continue
                }
                val bitmap = fetchAvatar(picture) ?: continue
                val wrote =
                    synchronized(stateLock) {
                        if (
                            epoch.get() != startEpoch || !userEnabled || session?.loginId != loginId
                        ) {
                            return@launch
                        }
                        writeAvatar(bitmap, file)
                    }
                if (wrote) {
                    keepFiles += fileName
                    nextAvatarIds[contact.id] = picture
                }
            }
            synchronized(stateLock) {
                if (epoch.get() != startEpoch || !userEnabled || session?.loginId != loginId) {
                    return@launch
                }
                pruneAvatars(keepFiles)
                writeContacts(loginId, names, nextAvatarIds)
            }
        }
    }

    suspend fun enable(): Boolean {
        if (!supported) return false
        val active = session ?: return false
        if (!hasSystemPermission()) return false
        val startEpoch = epoch.get()
        val enabled =
            synchronized(stateLock) {
                if (epoch.get() != startEpoch || session?.login !== active.login) {
                    false
                } else {
                    prefs.edit().putBoolean(PrefEnabled, true).apply()
                    true
                }
            }
        if (!enabled) return false
        val ok = sync(force = true, expected = active)
        val fetcher = avatarFetcher
        if (ok && fetcher != null && latestContacts.isNotEmpty()) {
            syncContacts(active.loginId, latestContacts, fetcher)
        }
        return ok
    }

    suspend fun disable(): Unit =
        withContext(Dispatchers.IO) {
            if (!supported) return@withContext
            val targetEpoch =
                synchronized(stateLock) {
                    val next = epoch.incrementAndGet()
                    avatarSyncJob?.cancel()
                    avatarSyncJob = null
                    prefs
                        .edit()
                        .putBoolean(PrefEnabled, false)
                        .putBoolean(PrefPendingTokenDelete, true)
                        .apply()
                    clearRegistrationPrefs()
                    clearLocalKeyAndNotifications()
                    clearAvatars()
                    runCatching { namesItem.remove() }
                    next
                }
            val active = session
            mutex.withLock {
                if (epoch.get() != targetEpoch) return@withLock
                transport.setAutoInitEnabled(false)
                if (active != null) {
                    try {
                        active.login.unregisterPushToken()
                    } catch (_: SpaceException) {}
                }
                if (transport.deleteToken() && epoch.get() == targetEpoch && !userEnabled) {
                    prefs.edit().remove(PrefPendingTokenDelete).apply()
                }
            }
        }

    fun onSignOut(previous: SpaceLogin?) {
        session = null
        onForegroundEvent = null
        avatarFetcher = null
        latestContacts = emptyList()
        if (!supported) {
            previous?.let { login -> scope.launch { runCatching { login.close() } } }
            return
        }
        synchronized(stateLock) {
            epoch.incrementAndGet()
            avatarSyncJob?.cancel()
            avatarSyncJob = null
            prefs
                .edit()
                .putBoolean(PrefEnabled, false)
                .putBoolean(PrefPendingTokenDelete, true)
                .apply()
            clearRegistrationPrefs()
            clearLocalKeyAndNotifications()
            clearAvatars()
            runCatching { namesItem.remove() }
        }
        scope.launch {
            try {
                mutex.withLock {
                    transport.setAutoInitEnabled(false)
                    if (previous != null) {
                        try {
                            previous.unregisterPushToken()
                        } catch (_: SpaceException) {}
                    }
                    if (!userEnabled && transport.deleteToken() && !userEnabled) {
                        prefs.edit().remove(PrefPendingTokenDelete).apply()
                    }
                }
            } finally {
                previous?.let { runCatching { it.close() } }
            }
        }
    }

    fun onIncomingCiphertext(ciphertext: String) {
        if (!supported || ciphertext.length > MaxCiphertextBase64Chars) return
        ensureChannels()
        val incomingEpoch: Long
        val lookup: KeyLookup
        synchronized(stateLock) {
            if (!userEnabled) return
            incomingEpoch = epoch.get()
            lookup = readKey()
        }
        when (lookup) {
            KeyLookup.Absent,
            KeyLookup.Damaged -> return
            KeyLookup.Locked -> postLockedFallback(ciphertext, incomingEpoch)
            is KeyLookup.Found -> handleDecrypted(lookup.key, ciphertext, incomingEpoch)
        }
    }

    suspend fun decryptToTap(ciphertext: String): PushTap? {
        val active = session ?: return null
        val startEpoch = epoch.get()
        val tap = withContext(Dispatchers.IO) { readTap(ciphertext, active.loginId) }
        if (session !== active || epoch.get() != startEpoch) return null
        return tap
    }

    private fun readTap(ciphertext: String, loginId: String): PushTap? {
        if (!userEnabled || ciphertext.length > MaxCiphertextBase64Chars) return PushTap.Home
        val lookup = synchronized(stateLock) { readKey() }
        val key =
            when (lookup) {
                is KeyLookup.Found -> lookup.key
                KeyLookup.Absent,
                KeyLookup.Damaged,
                KeyLookup.Locked -> return PushTap.Home
            }
        if (key.loginId != loginId) return null
        val event = decrypt(ciphertext, key) ?: return PushTap.Home
        val names = synchronized(stateLock) { readNames(key.loginId) }
        val display = displayActor(event, names)
        return eventToTap(event, display)
    }

    fun clearChat(friendId: String) {
        manager.cancel("chat:$friendId", PushNotificationId)
        manager.cancel("poke:$friendId", PushNotificationId)
    }

    fun clearPost(postId: Long) {
        manager.cancel("post:$postId", PushNotificationId)
    }

    fun clearFriends() {
        manager.cancel("friends", PushNotificationId)
    }

    private suspend fun sync(
        force: Boolean,
        providedToken: String? = null,
        expected: PushSession? = null,
        tokenGen: Long? = null,
    ): Boolean =
        withContext(Dispatchers.IO) {
            mutex.withLock {
                if (tokenGen != null && tokenGen != tokenGeneration.get()) return@withLock true
                val active = session ?: return@withLock false
                if (expected != null && active.login !== expected.login) return@withLock false
                val startEpoch = epoch.get()
                if (!userEnabled) return@withLock false
                if (!hasSystemPermission()) {
                    transport.setAutoInitEnabled(false)
                    if (hasStoredRegistration()) {
                        try {
                            active.login.unregisterPushToken()
                        } catch (_: SpaceException) {}
                        if (epoch.get() == startEpoch) {
                            clearRegistrationPrefs()
                        }
                    }
                    return@withLock false
                }
                val (key, created) = ensureKey(active, startEpoch) ?: return@withLock false
                val token =
                    providedToken?.takeIf(String::isNotBlank)
                        ?: transport.token()
                        ?: return@withLock false
                if (tokenGen != null && tokenGen != tokenGeneration.get()) return@withLock true
                if (epoch.get() != startEpoch || !userEnabled || session?.login !== active.login) {
                    return@withLock false
                }
                val digest = tokenDigest(token)
                if (!needsRegistration(active.loginId, digest, force || created)) {
                    return@withLock true
                }
                val registered =
                    try {
                        active.login.registerPushToken(token, PushPlatform.ANDROID, key.publicKey)
                        true
                    } catch (_: SpaceException) {
                        false
                    }
                if (registered && epoch.get() == startEpoch && userEnabled) {
                    prefs
                        .edit()
                        .putLong(PrefLastRegisteredAt, System.currentTimeMillis())
                        .putString(PrefLastRegisteredTokenDigest, digest)
                        .remove(PrefLegacyLastRegisteredToken)
                        .putString(PrefLastRegisteredLogin, active.loginId)
                        .remove(PrefPendingTokenDelete)
                        .apply()
                }
                registered
            }
        }

    private fun hasStoredRegistration(): Boolean =
        prefs.getLong(PrefLastRegisteredAt, 0L) > 0L ||
            prefs.getString(PrefLastRegisteredLogin, null) != null

    private fun needsRegistration(loginId: String, tokenDigest: String, force: Boolean): Boolean {
        if (force) return true
        val lastTokenDigest = prefs.getString(PrefLastRegisteredTokenDigest, null)
        val lastLogin = prefs.getString(PrefLastRegisteredLogin, null)
        val lastAt = prefs.getLong(PrefLastRegisteredAt, 0L)
        return lastTokenDigest != tokenDigest ||
            lastLogin != loginId ||
            System.currentTimeMillis() - lastAt >= ReregisterIntervalMs
    }

    private fun ensureKey(active: PushSession, startEpoch: Long): Pair<StoredPushKey, Boolean>? {
        synchronized(stateLock) {
            if (epoch.get() != startEpoch || !userEnabled || session?.login !== active.login) {
                return null
            }
            when (val lookup = readKey()) {
                KeyLookup.Locked -> return null
                is KeyLookup.Found ->
                    if (lookup.key.loginId == active.loginId) {
                        return lookup.key to false
                    }
                KeyLookup.Damaged -> {
                    try {
                        keyItem.remove()
                    } catch (_: GeneralSecurityException) {
                        return null
                    } catch (_: ProviderException) {
                        return null
                    } catch (_: IllegalStateException) {
                        return null
                    } catch (_: IOException) {
                        return null
                    }
                }
                KeyLookup.Absent -> Unit
            }
        }
        val pair = generatePushKey()
        val stored =
            StoredPushKey(active.loginId, active.mySpaceId, pair.privateKey, pair.publicKey)
        val encoded =
            JSONObject().apply {
                put("loginId", stored.loginId)
                put("mySpaceId", stored.mySpaceId)
                put("privateKey", Base64.encodeToString(stored.privateKey, Base64.NO_WRAP))
                put("publicKey", Base64.encodeToString(stored.publicKey, Base64.NO_WRAP))
            }
        return synchronized(stateLock) {
            if (epoch.get() != startEpoch || !userEnabled || session?.login !== active.login) {
                return@synchronized null
            }
            try {
                keyItem.write(encoded.toString().toByteArray(Charsets.UTF_8))
                clearRegistrationPrefs()
                stored to true
            } catch (_: GeneralSecurityException) {
                null
            } catch (_: ProviderException) {
                null
            } catch (_: IllegalStateException) {
                null
            } catch (_: IOException) {
                null
            }
        }
    }

    private fun handleDecrypted(key: StoredPushKey, ciphertext: String, incomingEpoch: Long) {
        val event = decrypt(ciphertext, key)
        if (epoch.get() != incomingEpoch || !userEnabled) return
        if (event == null) {
            postNotification(
                NotificationSpec(
                    channelId = ChannelMessages,
                    tag = "home",
                    body = Strings.pushGenericBody,
                    ciphertext = ciphertext,
                ),
                incomingEpoch,
            )
            return
        }
        val state = foreground
        if (state.isForeground) {
            onForegroundEvent?.invoke(event)
            if (shouldSuppressInForeground(event, state)) return
        }
        val names = synchronized(stateLock) { readNames(key.loginId) }
        val largeIcon =
            synchronized(stateLock) { readAvatar(key.loginId, event.actorSpaceId) }
                ?.let(::circleCrop)
        val spec =
            buildSpec(event, key.mySpaceId, displayActor(event, names), ciphertext, largeIcon)
        postNotification(spec, incomingEpoch)
    }

    private fun shouldSuppressInForeground(event: PushEvent, state: ForegroundState): Boolean {
        val chatMatch =
            state.activeChatId != null &&
                state.activeChatId == event.actorSpaceId &&
                event.kind in ChatForegroundKinds
        val postMatch =
            state.activePostId != null &&
                state.activePostId == event.postId &&
                event.kind in PostForegroundKinds
        return chatMatch || postMatch
    }

    private fun postLockedFallback(ciphertext: String, incomingEpoch: Long) {
        postNotification(
            NotificationSpec(
                channelId = ChannelMessages,
                tag = "fallback",
                body = Strings.pushGenericBody,
                ciphertext = ciphertext,
            ),
            incomingEpoch,
        )
    }

    private fun postNotification(spec: NotificationSpec, expectedEpoch: Long) {
        val intent = buildTapIntent(context, spec.tag, spec.ciphertext)
        val pending =
            PendingIntent.getActivity(
                context,
                spec.tag.hashCode(),
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
        val publicVersion =
            Notification.Builder(context, spec.channelId)
                .setSmallIcon(R.drawable.ic_notification)
                .setContentTitle(Strings.pushTitle)
                .setContentText(Strings.pushGenericBody)
                .build()
        val notification =
            Notification.Builder(context, spec.channelId)
                .setSmallIcon(R.drawable.ic_notification)
                .setContentTitle(Strings.pushTitle)
                .setContentText(spec.body)
                .setAutoCancel(true)
                .setVisibility(Notification.VISIBILITY_PRIVATE)
                .setPublicVersion(publicVersion)
                .setContentIntent(pending)
                .apply { spec.largeIcon?.let(::setLargeIcon) }
                .build()
        synchronized(stateLock) {
            if (!userEnabled || epoch.get() != expectedEpoch || !hasSystemPermission()) return
            try {
                manager.notify(spec.tag, PushNotificationId, notification)
            } catch (_: SecurityException) {}
        }
    }

    private fun ensureChannels() {
        val channels =
            listOf(
                NotificationChannel(
                    ChannelMessages,
                    Strings.pushChannelMessages,
                    NotificationManager.IMPORTANCE_HIGH,
                ),
                NotificationChannel(
                    ChannelPosts,
                    Strings.pushChannelPosts,
                    NotificationManager.IMPORTANCE_DEFAULT,
                ),
                NotificationChannel(
                    ChannelFriends,
                    Strings.pushChannelFriends,
                    NotificationManager.IMPORTANCE_DEFAULT,
                ),
            )
        manager.createNotificationChannels(channels)
    }

    private fun readKey(): KeyLookup =
        try {
            val bytes = keyItem.read() ?: return KeyLookup.Absent
            val json = JSONObject(String(bytes, Charsets.UTF_8))
            val loginId = json.optString("loginId")
            val mySpaceId = json.optString("mySpaceId")
            val privateKey = Base64.decode(json.optString("privateKey"), Base64.DEFAULT)
            val publicKey = Base64.decode(json.optString("publicKey"), Base64.DEFAULT)
            if (
                loginId.isBlank() ||
                    privateKey.size != PrivateKeyBytes ||
                    publicKey.size != PublicKeyBytes
            ) {
                KeyLookup.Damaged
            } else {
                KeyLookup.Found(StoredPushKey(loginId, mySpaceId, privateKey, publicKey))
            }
        } catch (_: IllegalStateException) {
            KeyLookup.Locked
        } catch (_: IOException) {
            KeyLookup.Locked
        } catch (_: DamagedItemException) {
            KeyLookup.Damaged
        } catch (_: GeneralSecurityException) {
            KeyLookup.Damaged
        } catch (_: ProviderException) {
            KeyLookup.Damaged
        } catch (_: JSONException) {
            KeyLookup.Damaged
        } catch (_: IllegalArgumentException) {
            KeyLookup.Damaged
        }

    private fun readNames(loginId: String): Map<String, String> = readContacts(loginId).names

    private fun readContacts(loginId: String): StoredContacts =
        try {
            val bytes = namesItem.read() ?: return StoredContacts(emptyMap(), emptyMap())
            val json = JSONObject(String(bytes, Charsets.UTF_8))
            if (json.optString("loginId") != loginId) {
                return StoredContacts(emptyMap(), emptyMap())
            }
            StoredContacts(
                names = jsonToStringMap(json.optJSONObject("names")),
                avatarIds = jsonToStringMap(json.optJSONObject("avatarIds")),
            )
        } catch (_: IllegalStateException) {
            StoredContacts(emptyMap(), emptyMap())
        } catch (_: DamagedItemException) {
            StoredContacts(emptyMap(), emptyMap())
        } catch (_: GeneralSecurityException) {
            StoredContacts(emptyMap(), emptyMap())
        } catch (_: ProviderException) {
            StoredContacts(emptyMap(), emptyMap())
        } catch (_: IOException) {
            StoredContacts(emptyMap(), emptyMap())
        } catch (_: JSONException) {
            StoredContacts(emptyMap(), emptyMap())
        }

    private fun writeContacts(
        loginId: String,
        names: Map<String, String>,
        avatarIds: Map<String, String>,
    ) {
        val bytes =
            JSONObject()
                .apply {
                    put("loginId", loginId)
                    put("names", JSONObject(names))
                    put("avatarIds", JSONObject(avatarIds))
                }
                .toString()
                .toByteArray(Charsets.UTF_8)
        try {
            namesItem.write(bytes)
        } catch (_: DamagedItemException) {
            try {
                namesItem.remove()
                namesItem.write(bytes)
            } catch (_: GeneralSecurityException) {} catch (_: ProviderException) {} catch (
                _: IllegalStateException) {} catch (_: IOException) {}
        } catch (_: GeneralSecurityException) {} catch (_: ProviderException) {} catch (
            _: IllegalStateException) {} catch (_: IOException) {}
    }

    private fun jsonToStringMap(obj: JSONObject?): Map<String, String> {
        if (obj == null) return emptyMap()
        return buildMap {
            val keys = obj.keys()
            while (keys.hasNext()) {
                val key = keys.next()
                val value = obj.optString(key)
                if (value.isNotBlank()) put(key, value)
            }
        }
    }

    private fun avatarFileName(loginId: String, actorSpaceId: String): String {
        val digest =
            MessageDigest.getInstance("SHA-256")
                .digest("$loginId:$actorSpaceId".toByteArray(Charsets.UTF_8))
        return "${digest.toHex()}.jpg"
    }

    private fun readAvatar(loginId: String, actorSpaceId: String): Bitmap? {
        if (!userEnabled) return null
        val file = File(avatarsDir, avatarFileName(loginId, actorSpaceId))
        if (!file.isFile || file.length() <= 0L || file.length() > MaxAvatarBytes) return null
        return runCatching { BitmapFactory.decodeFile(file.path) }.getOrNull()
    }

    private fun writeAvatar(bitmap: Bitmap, file: File): Boolean {
        val output = ByteArrayOutputStream()
        if (!bitmap.compress(Bitmap.CompressFormat.JPEG, AvatarJpegQuality, output)) return false
        val bytes = output.toByteArray()
        if (bytes.isEmpty() || bytes.size > MaxAvatarBytes) return false
        return runCatching {
                avatarsDir.mkdirs()
                val tmp = File(avatarsDir, "${file.name}.tmp")
                tmp.writeBytes(bytes)
                if (!tmp.renameTo(file)) {
                    file.writeBytes(bytes)
                    tmp.delete()
                }
                true
            }
            .getOrDefault(false)
    }

    private fun pruneAvatars(keepFiles: Set<String>) {
        val files = avatarsDir.listFiles() ?: return
        for (file in files) {
            if (file.name !in keepFiles) file.delete()
        }
    }

    private fun clearAvatars() {
        runCatching { avatarsDir.deleteRecursively() }
    }

    private fun decrypt(ciphertextB64: String, key: StoredPushKey): PushEvent? {
        if (ciphertextB64.length > MaxCiphertextBase64Chars) return null
        val ciphertext =
            try {
                Base64.decode(ciphertextB64, Base64.DEFAULT)
            } catch (_: IllegalArgumentException) {
                return null
            }
        if (ciphertext.size !in MinCiphertextBytes..MaxCiphertextBytes) return null
        val plaintext =
            try {
                decryptSpaceNotification(ciphertext, key.privateKey)
            } catch (_: SpaceException) {
                return null
            }
        return parsePushEvent(plaintext)
    }

    private fun clearLocalKeyAndNotifications() {
        runCatching { keyItem.remove() }
        manager.cancelAll()
    }

    private fun clearRegistrationPrefs() {
        prefs
            .edit()
            .remove(PrefLastRegisteredAt)
            .remove(PrefLastRegisteredTokenDigest)
            .remove(PrefLegacyLastRegisteredToken)
            .remove(PrefLastRegisteredLogin)
            .apply()
    }
}

private const val HexDigits = "0123456789abcdef"

private fun ByteArray.toHex(): String =
    buildString(size * 2) {
        for (byte in this@toHex) {
            val value = byte.toInt() and 0xff
            append(HexDigits[value ushr 4])
            append(HexDigits[value and 0x0f])
        }
    }

private fun tokenDigest(token: String): String {
    val digest = MessageDigest.getInstance("SHA-256").digest(token.toByteArray(Charsets.UTF_8))
    return digest.toHex()
}

private val ChatForegroundKinds =
    setOf(PushKindMessageSent, PushKindPostReplied, PushKindMessageLiked)

private val PostForegroundKinds =
    setOf(PushKindPostLiked, PushKindComment, PushKindCommentReply, PushKindCommentReaction)

private fun parsePushEvent(plaintext: ByteArray): PushEvent? =
    try {
        val json = JSONObject(String(plaintext, Charsets.UTF_8))
        if (json.optInt("v", -1) != SupportedPayloadVersion) return null
        val kind = json.optString("kind")
        val actorSpaceId = json.optString("actorSpaceId")
        if (kind.isBlank() || actorSpaceId.isBlank()) return null
        PushEvent(
            kind = kind,
            actorSpaceId = actorSpaceId,
            actorSlug = json.optString("actorSlug"),
            postSpaceId = json.optString("postSpaceId").takeIf(String::isNotBlank),
            postId = if (json.has("postId")) json.optLong("postId").takeIf { it > 0L } else null,
        )
    } catch (_: JSONException) {
        null
    }

private fun displayActor(event: PushEvent, names: Map<String, String>): String =
    names[event.actorSpaceId]?.takeIf(String::isNotBlank)
        ?: event.actorSlug.takeIf(String::isNotBlank)?.let { "@$it" }
        ?: Strings.pushSomeone

private fun buildSpec(
    event: PushEvent,
    mySpaceId: String,
    who: String,
    ciphertext: String,
    largeIcon: Bitmap? = null,
): NotificationSpec {
    val tap = eventToTap(event, who)
    val channelId =
        when (event.kind) {
            PushKindMessageSent,
            PushKindPostReplied,
            PushKindMessageLiked,
            PushKindPokeSent -> ChannelMessages
            PushKindFriendRequested,
            PushKindFriendAdded -> ChannelFriends
            else -> ChannelPosts
        }
    val tag =
        when (tap) {
            is PushTap.Post -> "post:${tap.postId}"
            is PushTap.Chat -> "chat:${tap.friendId}"
            is PushTap.Poke -> "poke:${tap.actorId}"
            PushTap.Friends -> "friends"
            PushTap.Home,
            is PushTap.Encrypted -> "home"
        }
    val body =
        when (event.kind) {
            PushKindPostCreated -> Strings.pushPostCreated(who)
            PushKindPostLiked -> Strings.pushPostLiked(who)
            PushKindComment ->
                if (event.postSpaceId == mySpaceId) Strings.pushCommentOnYourPost(who)
                else Strings.pushCommentOnPost(who)
            PushKindCommentReply -> Strings.pushCommentReply(who)
            PushKindCommentReaction -> Strings.pushCommentReaction(who)
            PushKindMessageSent -> Strings.pushMessageSent(who)
            PushKindPostReplied -> Strings.pushPostReplied(who)
            PushKindMessageLiked -> Strings.pushMessageLiked(who)
            PushKindPokeSent -> Strings.pushPokeSent(who)
            PushKindFriendRequested -> Strings.pushFriendRequested(who)
            PushKindFriendAdded -> Strings.pushFriendAdded(who)
            else -> Strings.pushGenericBody
        }
    return NotificationSpec(channelId, tag, body, ciphertext, largeIcon)
}

private fun circleCrop(source: Bitmap): Bitmap {
    val size = minOf(source.width, source.height).coerceAtLeast(1)
    val left = (source.width - size) / 2
    val top = (source.height - size) / 2
    val square = Bitmap.createBitmap(source, left, top, size, size)
    val output = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
    val canvas = Canvas(output)
    val paint =
        Paint(Paint.ANTI_ALIAS_FLAG).apply {
            shader = BitmapShader(square, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP)
        }
    val radius = size / 2f
    canvas.drawCircle(radius, radius, radius, paint)
    return output
}

private fun eventToTap(event: PushEvent, display: String): PushTap =
    when (event.kind) {
        PushKindPostCreated,
        PushKindPostLiked,
        PushKindComment,
        PushKindCommentReply,
        PushKindCommentReaction -> {
            val authorId = event.postSpaceId
            val postId = event.postId
            if (authorId != null && postId != null) PushTap.Post(authorId, postId) else PushTap.Home
        }
        PushKindMessageSent,
        PushKindPostReplied,
        PushKindMessageLiked,
        PushKindFriendAdded -> PushTap.Chat(event.actorSpaceId)
        PushKindPokeSent -> PushTap.Poke(event.actorSpaceId, display)
        PushKindFriendRequested -> PushTap.Friends
        else -> PushTap.Home
    }

private fun buildTapIntent(context: Context, tag: String, ciphertext: String): Intent =
    Intent(context, MainActivity::class.java).apply {
        action = PushActionTap
        data = Uri.Builder().scheme(PushScheme).authority(PushHost).appendPath(tag).build()
        putExtra(PushExtraCiphertext, ciphertext)
    }

internal fun parsePushTapIntent(intent: Intent): PushTap? {
    if (intent.action != PushActionTap) return null
    val ciphertext = intent.getStringExtra(PushExtraCiphertext)
    if (ciphertext.isNullOrBlank() || ciphertext.length > MaxCiphertextBase64Chars) {
        return PushTap.Home
    }
    return PushTap.Encrypted(ciphertext)
}
