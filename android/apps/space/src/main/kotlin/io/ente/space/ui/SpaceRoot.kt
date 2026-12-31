package io.ente.space.ui

import android.text.format.DateUtils
import androidx.activity.compose.BackHandler
import androidx.compose.animation.Crossfade
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.staggeredgrid.LazyStaggeredGridState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Home
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import io.ente.accounts.ui.AuthenticationPage
import io.ente.accounts.ui.RecoveryKeyPage
import io.ente.accounts.ui.UnfinishedSignupPage
import io.ente.space.DraftPost
import io.ente.space.Load
import io.ente.space.MediaClips
import io.ente.space.PostCheckResult
import io.ente.space.Posting
import io.ente.space.PushTap
import io.ente.space.SpaceAccount
import io.ente.space.SpaceModel
import io.ente.space.Stage
import io.ente.space.Strings
import io.ente.space.bindings.Post
import io.ente.space.clipFolder
import io.ente.space.isShowable
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

enum class SpaceTab {
    Wall,
    Friends,
}

data class SpaceToast(
    val id: Long,
    val text: String,
    val tint: Color,
    val chatFriendId: String?,
    val openComposer: Boolean = false,
)

class PostRoute(val id: Long, val image: Int)

@Stable
class ChatPlace {
    var words by mutableStateOf("")
    var list = LazyListState()
        internal set
}

@Stable
class SpaceNav internal constructor(private val newDraft: () -> DraftPost) {
    var tab by mutableStateOf(SpaceTab.Wall)
    var route by mutableStateOf<PostRoute?>(null)
        private set

    var chatFriendId by mutableStateOf<String?>(null)
        private set

    internal var composer by mutableStateOf<DraftPost?>(null)
        private set

    val composing
        get() = composer != null

    internal var draft by mutableStateOf<DraftPost?>(null)
        private set

    private val chats = mutableMapOf<String, ChatPlace>()
    private var quotedIn: String? = null
    private var toasts = 0L

    var widgetStudio by mutableStateOf(false)
    var profile by mutableStateOf(false)
    var addingFriend by mutableStateOf(false)
    var toast by mutableStateOf<SpaceToast?>(null)
    var droppedPostId by mutableStateOf<Long?>(null)
    var wallPerson by mutableStateOf<String?>(null)
    val wallGrid = LazyStaggeredGridState()
    val friendsList = LazyListState()

    suspend fun scrollToTop() {
        when (tab) {
            SpaceTab.Wall -> if (wallGrid.canScrollBackward) wallGrid.animateScrollToItem(0)
            SpaceTab.Friends ->
                if (friendsList.canScrollBackward) friendsList.animateScrollToItem(0)
        }
    }

    val canGoBack: Boolean
        get() =
            addingFriend ||
                composing ||
                widgetStudio ||
                profile ||
                chatFriendId != null ||
                route != null ||
                tab != SpaceTab.Wall

    val postVisible: Boolean
        get() =
            route != null &&
                chatFriendId == null &&
                !profile &&
                !widgetStudio &&
                !composing &&
                !addingFriend

    fun openPost(id: Long, model: SpaceModel, image: Int = 0): Boolean {
        val post = model.post(id)
        if (post == null || !post.isShowable) {
            say(Strings.commonPostGone, Ink.dust)
            return false
        }
        model.visit(post)
        route = PostRoute(id, image.coerceIn(0, post.photos.lastIndex))
        return true
    }

    fun jumpToPost(id: Long, model: SpaceModel, image: Int = 0) {
        addingFriend = false
        widgetStudio = false
        profile = false
        chatFriendId = null
        quotedIn = null
        tab = SpaceTab.Wall
        openPost(id, model, image)
    }

    fun openQuoted(post: Post, model: SpaceModel, image: Int) {
        if (!openPost(post.id, model, image)) return
        quotedIn = chatFriendId
        chatFriendId = null
    }

    fun closePost() {
        route = null
        quotedIn?.let { chatFriendId = it }
        quotedIn = null
    }

    fun chat(friendId: String): ChatPlace = chats.getOrPut(friendId) { ChatPlace() }

    fun openChat(friendId: String) {
        addingFriend = false
        widgetStudio = false
        profile = false
        if (quotedIn == friendId) return closePost()
        chat(friendId).list = LazyListState()
        chatFriendId = friendId
    }

    fun compose() {
        if (composing) return
        composer = draft ?: newDraft()
        draft = null
    }

    fun closeComposer() {
        draft = composer?.takeIf { it.posting == Posting.Underway }
        composer = null
    }

    internal fun posted(current: DraftPost, postID: Long?) {
        if (composer !== current) return
        droppedPostId = postID
        wallPerson = null
        tab = SpaceTab.Wall
        closeComposer()
    }

    internal fun leave(current: DraftPost) {
        if (draft !== current && composer !== current) current.discard()
    }

    internal fun dropDraft() {
        draft?.discard()
        draft = null
    }

    fun closeChat() {
        chatFriendId = null
    }

    fun openWidgetStudio() {
        widgetStudio = true
    }

    fun say(
        text: String,
        tint: Color = Ink.paper,
        chat: String? = null,
        openComposer: Boolean = false,
    ) {
        toasts += 1
        toast = SpaceToast(toasts, text, tint, chat, openComposer)
    }

    fun back() {
        when {
            addingFriend -> addingFriend = false
            composing -> closeComposer()
            widgetStudio -> widgetStudio = false
            profile -> profile = false
            chatFriendId != null -> chatFriendId = null
            route != null -> closePost()
            else -> tab = SpaceTab.Wall
        }
    }
}

val LocalSpaceNav = staticCompositionLocalOf<SpaceNav> { error("SpaceRoot provides navigation") }

@Composable
fun SpaceRoot(account: SpaceAccount, model: SpaceModel) {
    SpaceTheme {
        Box(Modifier.fillMaxSize().background(Ink.canvas)) {
            when (val stage = account.stage) {
                Stage.Starting -> {}
                Stage.Welcome -> WelcomeScreen(account)
                is Stage.UnfinishedSignup ->
                    UnfinishedSignupPage(
                        stage.pending,
                        onResume = { account.resumeSignup(stage.pending) },
                        onDiscard = { account.discardSignup(stage.pending) },
                        onClose = account::closeForm,
                    )
                is Stage.Authenticating ->
                    AuthenticationPage(
                        stage.form,
                        onBack = { account.changeEmail(stage.form) },
                        onClose = account::closeForm,
                    )
                Stage.RecoveryKey ->
                    RecoveryKeyPage(
                        loadWords = account::recoveryWords,
                        onConfirmed = account::recoveryKeySaved,
                        neutral = true,
                    )
                Stage.SettingUp -> SettingUpScreen()
                Stage.SignInAgain -> SignInAgainScreen(account)
                is Stage.Failed -> FailedScreen(stage, account)
                Stage.NewProfile -> ProfileScreen(model, account, isSetup = true)
                Stage.Joined -> {
                    LaunchedEffect(Unit) { account.followWidget() }
                    Crossfade(model.opening == Load.Ready, label = "opening") { ready ->
                        if (ready) SpaceShell(model, account) else OpeningScreen(model, account)
                    }
                }
            }
        }
    }
}

@Composable
private fun SpaceShell(model: SpaceModel, account: SpaceAccount) {
    val context = LocalContext.current.applicationContext
    val scope = rememberCoroutineScope()
    val nav = remember {
        SpaceNav { DraftPost(model, scope, MediaClips(context), context.clipFolder) }
    }
    val view = LocalView.current
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    var pushTapJob by remember { mutableStateOf<Job?>(null) }
    val now by
        produceState(System.currentTimeMillis()) {
            lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
                while (true) {
                    value = System.currentTimeMillis()
                    delay(DateUtils.MINUTE_IN_MILLIS)
                }
            }
        }

    CompositionLocalProvider(
        LocalSpaceNav provides nav,
        LocalNow provides now,
    ) {
        Box(
            Modifier.fillMaxSize()
                .background(Ink.canvas)
                .windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal))
        ) {
            Box(Modifier.fillMaxSize()) {
                if (nav.tab == SpaceTab.Wall) WallScreen(model) else FriendsScreen(model)
                SpaceBar(
                    model,
                    Modifier.align(Alignment.BottomCenter)
                        .navigationBarsPadding()
                        .padding(horizontal = Gap.lg, vertical = Gap.lg),
                )
            }

            nav.route?.let { key(it.id) { PostDetailScreen(model, it) } }
            nav.chatFriendId?.let { key(it) { ChatScreen(model, it) } }
            if (nav.profile) ProfileScreen(model, account, isSetup = false)
            if (nav.widgetStudio) WidgetStudioScreen(model)
            nav.composer?.let { ComposeScreen(model, it) }
            if (nav.addingFriend) AddFriendSheet(model)

            nav.toast?.let { toast ->
                ToastPill(
                    toast,
                    Modifier.align(Alignment.TopCenter)
                        .statusBarsPadding()
                        .padding(top = if (nav.composing) 56.dp else 0.dp)
                        .padding(horizontal = SpaceMetrics.margin, vertical = Gap.sm),
                )
            }
        }
    }

    BackHandler(enabled = nav.canGoBack, onBack = nav::back)
    LaunchedEffect(nav.draft?.posting) { if (nav.draft?.posting == Posting.Done) nav.dropDraft() }
    DisposableEffect(Unit) {
        onDispose {
            nav.composer?.discard()
            nav.dropDraft()
        }
    }
    LaunchedEffect(nav.toast?.id) {
        if (nav.toast != null) {
            delay(3200)
            nav.toast = null
        }
    }
    LaunchedEffect(model.notice) {
        val notice = model.notice ?: return@LaunchedEffect
        model.notice = null
        view.warning()
        nav.say(notice.text, Ink.ember)
    }
    LaunchedEffect(model.deepLinkPost, nav.composing) {
        val tap = model.deepLinkPost ?: return@LaunchedEffect
        if (!nav.composing) {
            model.deepLinkPost = null
            nav.jumpToPost(tap.postID, model, tap.image)
        }
    }
    DisposableEffect(lifecycle, nav.chatFriendId, nav.route?.id, nav.tab) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_RESUME) {
                nav.chatFriendId?.let(account.push::clearChat)
                nav.route?.id?.let(account.push::clearPost)
                if (nav.tab == SpaceTab.Friends) account.push.clearFriends()
            }
        }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer) }
    }
    LaunchedEffect(nav.chatFriendId, nav.route?.id) {
        account.push.setActiveScreen(nav.chatFriendId, nav.route?.id)
        nav.chatFriendId?.let(account.push::clearChat)
        nav.route?.id?.let(account.push::clearPost)
    }
    LaunchedEffect(nav.tab) { if (nav.tab == SpaceTab.Friends) account.push.clearFriends() }
    LaunchedEffect(model.pendingPush, nav.composing, model.opening) {
        val raw = model.pendingPush ?: return@LaunchedEffect
        if (model.opening != Load.Ready || nav.composing) return@LaunchedEffect
        pushTapJob?.cancel()
        val tap = if (raw is PushTap.Encrypted) account.push.decryptToTap(raw.ciphertext) else raw
        if (model.pendingPush !== raw || nav.composing) return@LaunchedEffect
        model.pendingPush = null
        if (tap != null) pushTapJob = scope.launch { handlePushTap(tap, model, nav) }
    }
    LaunchedEffect(model.deepLinkSettings, nav.composing) {
        if (model.deepLinkSettings && !nav.composing) {
            model.deepLinkSettings = false
            nav.addingFriend = false
            nav.closePost()
            nav.closeChat()
            nav.openWidgetStudio()
        }
    }
}

@Composable
private fun SpaceBar(model: SpaceModel, modifier: Modifier = Modifier) {
    val nav = LocalSpaceNav.current
    val scope = rememberCoroutineScope()
    val view = LocalView.current
    val waiting = model.unreadCount + model.requests.size
    Row(
        modifier,
        horizontalArrangement = Arrangement.spacedBy(Gap.sm),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        SegmentedPill(
            selected = nav.tab,
            options =
                listOf(
                    SegmentOption(
                        SpaceTab.Wall,
                        Strings.navWall,
                        Icons.Rounded.Home,
                    ),
                    SegmentOption(
                        SpaceTab.Friends,
                        Strings.navFriends,
                        SpaceIcons.People,
                        badge = waiting,
                    ),
                ),
            onSelect = { tab ->
                nav.tab = tab
                if (tab == SpaceTab.Friends) model.refreshPeople()
            },
            onReselect = { scope.launch { nav.scrollToTop() } },
            modifier = Modifier.widthIn(max = 260.dp).shadow(16.dp, CircleShape),
        )
        Box(
            Modifier.size(56.dp)
                .shadow(16.dp, CircleShape)
                .clip(CircleShape)
                .background(Ink.paper)
                .clickable(role = Role.Button) {
                    view.tap()
                    nav.compose()
                },
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                Icons.Rounded.Add,
                contentDescription = Strings.commonNewPost,
                modifier = Modifier.size(28.dp),
                tint = Ink.canvas,
            )
        }
    }
}

@Composable
private fun ToastPill(toast: SpaceToast, modifier: Modifier = Modifier) {
    val nav = LocalSpaceNav.current
    val chat = toast.chatFriendId.takeUnless { nav.composing }
    val text = toast.text
    Row(
        modifier
            .semantics { liveRegion = LiveRegionMode.Polite }
            .shadow(16.dp, CircleShape)
            .clip(CircleShape)
            .background(Ink.lifted)
            .border(1.dp, toast.tint.edge, CircleShape)
            .clickable {
                if (toast.openComposer && !nav.composing) nav.compose()
                else if (chat != null) nav.openChat(chat)
                nav.toast = null
            }
            .padding(horizontal = Gap.lg, vertical = Gap.md),
        horizontalArrangement = Arrangement.spacedBy(Gap.sm),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(Modifier.size(8.dp).clip(CircleShape).background(toast.tint))
        Text(
            text,
            modifier = Modifier.weight(1f, fill = false),
            style = SpaceType.label,
            color = Ink.paper,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
        )
        if (chat != null || toast.openComposer) {
            Icon(
                Icons.AutoMirrored.Rounded.KeyboardArrowRight,
                contentDescription = null,
                modifier = Modifier.size(18.dp),
                tint = Ink.dust,
            )
        }
    }
}

private suspend fun handlePushTap(tap: PushTap, model: SpaceModel, nav: SpaceNav) {
    when (tap) {
        is PushTap.Post ->
            when (val result = model.verifyPost(tap.authorId, tap.postId)) {
                is PostCheckResult.Found -> nav.jumpToPost(result.post.id, model)
                PostCheckResult.Unavailable -> nav.say(Strings.commonPostGone, Ink.dust)
                PostCheckResult.Offline -> nav.say(Strings.pushPostOffline, Ink.ember)
            }
        is PushTap.Chat -> {
            if (model.friend(tap.friendId) == null) model.refreshPeopleNow()
            if (model.friend(tap.friendId) != null) {
                nav.closePost()
                nav.openChat(tap.friendId)
            } else {
                nav.closePost()
                nav.closeChat()
                nav.tab = SpaceTab.Friends
                nav.say(Strings.chatGone, Ink.dust)
            }
        }
        is PushTap.Poke -> {
            nav.closePost()
            nav.closeChat()
            nav.addingFriend = false
            nav.widgetStudio = false
            nav.profile = false
            nav.tab = SpaceTab.Wall
            nav.say(Strings.pushPokePrompt(tap.actorName), Ink.violet, openComposer = true)
        }
        PushTap.Friends -> {
            nav.closePost()
            nav.closeChat()
            nav.addingFriend = false
            nav.widgetStudio = false
            nav.profile = false
            nav.tab = SpaceTab.Friends
            model.refreshPeopleNow()
        }
        PushTap.Home,
        is PushTap.Encrypted -> {
            nav.closePost()
            nav.closeChat()
            nav.addingFriend = false
            nav.widgetStudio = false
            nav.profile = false
            nav.tab = SpaceTab.Wall
            model.refresh()
        }
    }
}
