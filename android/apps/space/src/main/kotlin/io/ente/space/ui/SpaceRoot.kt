package io.ente.space.ui

import android.text.format.DateUtils
import androidx.activity.compose.PredictiveBackHandler
import androidx.annotation.StringRes
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibilityScope
import androidx.compose.animation.Crossfade
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.ExperimentalSharedTransitionApi
import androidx.compose.animation.SharedTransitionLayout
import androidx.compose.animation.SharedTransitionScope
import androidx.compose.animation.SizeTransform
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.slideOutVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.LocalIndication
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.staggeredgrid.LazyStaggeredGridState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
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
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableFloatStateOf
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
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import io.ente.components.EnteApp
import io.ente.components.EnteTheme
import io.ente.components.ThemeMode
import io.ente.space.DraftPost
import io.ente.space.Load
import io.ente.space.MediaClips
import io.ente.space.Posting
import io.ente.space.R
import io.ente.space.SpaceAccount
import io.ente.space.SpaceModel
import io.ente.space.SpacePost
import io.ente.space.Stage
import io.ente.space.account.AuthenticationPage
import io.ente.space.account.RecoveryKeyPage
import io.ente.space.account.UnfinishedSignupPage
import io.ente.space.clipFolder
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.onCompletion

enum class SpaceTab {
    Wall,
    Friends,
}

enum class SpaceLayer {
    Tabs,
    Post,
    Chat,
    Profile,
    Widget,
    Compose,
    AddFriend,
}

data class SpaceToast(
    val id: Long,
    @StringRes val text: Int,
    val name: String?,
    val tint: Color,
    val chatFriendId: String?,
)

class PostRoute(val id: String, val image: Int)

internal class Composer(val draft: DraftPost)

// A chat as it was left: what was being typed, and how far back it was read.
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

    val postId
        get() = route?.id

    var chatFriendId by mutableStateOf<String?>(null)
        private set

    internal var composer by mutableStateOf<Composer?>(null)
        private set

    val composing
        get() = composer != null

    // A post that was still on its way when its composer closed. It comes back if it fails.
    internal var draft by mutableStateOf<DraftPost?>(null)
        private set

    private val chats = mutableMapOf<String, ChatPlace>()

    // The chat that the open post was quoted in.
    private var quotedIn: String? = null

    var widgetStudio by mutableStateOf(false)
    var profile by mutableStateOf(false)
    var addingFriend by mutableStateOf(false)
    var toast by mutableStateOf<SpaceToast?>(null)

    var droppedPostId by mutableStateOf<String?>(null)

    var wallPerson by mutableStateOf<String?>(null)
    val wallGrid = LazyStaggeredGridState()
    val friendsList = LazyListState()

    internal var backProgress by mutableFloatStateOf(0f)
    internal var peeking by mutableStateOf<SpaceLayer?>(null)
    private var toasts = 0L

    val top: SpaceLayer
        get() =
            when {
                addingFriend -> SpaceLayer.AddFriend
                composing -> SpaceLayer.Compose
                widgetStudio -> SpaceLayer.Widget
                profile -> SpaceLayer.Profile
                chatFriendId != null -> SpaceLayer.Chat
                postId != null -> SpaceLayer.Post
                else -> SpaceLayer.Tabs
            }

    val canGoBack: Boolean
        get() = top != SpaceLayer.Tabs || tab != SpaceTab.Wall

    // Whether there was anything to open.
    fun openPost(id: String, model: SpaceModel, image: Int = 0): Boolean {
        val post = model.post(id)
        if (post == null || post.unavailable || post.images.isEmpty()) {
            say(R.string.common_post_gone, Ink.dust)
            return false
        }
        model.visit(post)
        route = PostRoute(id, image.coerceIn(0, post.images.lastIndex))
        return true
    }

    fun jumpToPost(id: String, model: SpaceModel, image: Int = 0) {
        addingFriend = false
        widgetStudio = false
        profile = false
        chatFriendId = null
        quotedIn = null
        tab = SpaceTab.Wall
        openPost(id, model, image)
    }

    // Going back from it leads to the chat again.
    fun openQuoted(post: SpacePost, model: SpaceModel, image: Int) {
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
        // A second tap can come before the first one's composer covers the button.
        if (composing) return
        composer = Composer(draft ?: newDraft())
        draft = null
    }

    fun closeComposer() {
        draft = composer?.draft?.takeIf { it.posting == Posting.Underway }
        composer = null
    }

    // Its post is on the wall. A composer that was closed in the meantime moves nobody there.
    internal fun posted(draft: DraftPost, postID: String?) {
        if (composer?.draft !== draft) return
        droppedPostId = postID
        wallPerson = null
        tab = SpaceTab.Wall
        closeComposer()
    }

    // The screen of a composer has gone. The draft goes with it unless it can still come back.
    internal fun leave(draft: DraftPost) {
        if (this.draft !== draft && composer?.draft !== draft) draft.discard()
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
        @StringRes text: Int,
        tint: Color = Ink.paper,
        chat: String? = null,
        name: String? = null,
    ) {
        toasts += 1
        toast = SpaceToast(toasts, text, name, tint, chat)
    }

    fun back() {
        when (top) {
            SpaceLayer.AddFriend -> addingFriend = false
            SpaceLayer.Compose -> closeComposer()
            SpaceLayer.Widget -> widgetStudio = false
            SpaceLayer.Profile -> profile = false
            SpaceLayer.Chat -> chatFriendId = null
            SpaceLayer.Post -> closePost()
            SpaceLayer.Tabs -> tab = SpaceTab.Wall
        }
    }
}

val LocalSpaceNav = staticCompositionLocalOf<SpaceNav> { error("SpaceRoot provides navigation") }

@OptIn(ExperimentalSharedTransitionApi::class)
internal val LocalSharedScope = compositionLocalOf<SharedTransitionScope?> { null }

internal val LocalPostScope = compositionLocalOf<AnimatedVisibilityScope?> { null }

// A stage leaves at once and only the next one fades. A Crossfade would keep the old screen's
// buttons and requests working for a moment after its login or form is gone.
@Composable
fun SpaceRoot(account: SpaceAccount, model: SpaceModel) {
    val stage = account.stage
    key(stage) {
        val shown = remember { Animatable(0f) }
        LaunchedEffect(Unit) { shown.animateTo(1f, SpaceMotion.fade()) }
        Box(Modifier.fillMaxSize().background(Ink.canvas)) {
            Box(Modifier.graphicsLayer { alpha = shown.value }) {
                StageScreen(stage, account, model)
            }
        }
    }
}

@Composable
private fun StageScreen(stage: Stage, account: SpaceAccount, model: SpaceModel) {
    when (stage) {
        Stage.Starting -> {}
        Stage.Welcome -> SpaceTheme { WelcomeScreen(account) }
        is Stage.UnfinishedSignup -> AccountTheme { UnfinishedSignupPage(account, stage.pending) }
        is Stage.Authenticating ->
            AccountTheme {
                AuthenticationPage(
                    stage.form,
                    onBack = { account.changeEmail(stage.form) },
                    onClose = account::closeForm,
                )
            }
        Stage.RecoveryKey -> AccountTheme { RecoveryKeyPage(account) }
        Stage.SettingUp -> SpaceTheme { SettingUpScreen() }
        Stage.SignInAgain -> SpaceTheme { SignInAgainScreen(account) }
        is Stage.Failed -> SpaceTheme { FailedScreen(stage, account) }
        Stage.NewProfile -> SpaceTheme { OnboardingScreen(model, account) }
        Stage.Joined -> {
            LaunchedEffect(Unit) { account.followWidget() }
            Crossfade(
                model.opening == Load.Ready,
                animationSpec = SpaceMotion.fade(),
                label = "opening",
            ) { ready ->
                if (ready) SpaceShell(model, account)
                else SpaceTheme { OpeningScreen(model, account) }
            }
        }
    }
}

@Composable
private fun AccountTheme(content: @Composable () -> Unit) {
    EnteTheme(EnteApp.Space, ThemeMode.Dark, content)
}

// The back gesture drives this directly, so it has to keep up with the finger.
private val PeekFollow = spring<Float>(dampingRatio = 1f, stiffness = 1800f)

@OptIn(ExperimentalSharedTransitionApi::class)
@Composable
private fun SpaceShell(model: SpaceModel, profile: SpaceAccount) {
    val context = LocalContext.current.applicationContext
    val scope = rememberCoroutineScope()
    val nav = remember {
        SpaceNav { DraftPost(model, scope, MediaClips(context), context.clipFolder) }
    }
    val focus = LocalFocusManager.current
    val view = LocalView.current
    val haptics = remember(view) { SpaceHaptics(view) }
    val peek by animateFloatAsState(nav.backProgress, PeekFollow, label = "backPeek")

    SpaceTheme {
        CompositionLocalProvider(
            LocalSpaceNav provides nav,
            LocalHaptics provides haptics,
            LocalNow provides thisMinute(),
        ) {
            Box(
                Modifier.fillMaxSize()
                    .background(Ink.canvas)
                    .windowInsetsPadding(
                        WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal)
                    )
            ) {
                SharedTransitionLayout(Modifier.fillMaxSize()) {
                    CompositionLocalProvider(LocalSharedScope provides this) {
                        Tabs(model)
                        AnimatedContent(
                            targetState = nav.route,
                            contentKey = { it?.id },
                            modifier = Modifier.fillMaxSize().page(SpaceLayer.Post),
                            transitionSpec = {
                                (fadeIn(SpaceMotion.fade()) togetherWith
                                        fadeOut(SpaceMotion.fade()))
                                    .using(null)
                            },
                            label = "post",
                        ) { route ->
                            if (route != null) {
                                CompositionLocalProvider(LocalPostScope provides this) {
                                    Box(
                                        Modifier.fillMaxSize().backPeek {
                                            if (nav.peeking == SpaceLayer.Post) peek else 0f
                                        }
                                    ) {
                                        key(route) { PostDetailScreen(model, route) }
                                    }
                                }
                            }
                        }
                    }
                }

                Layer(
                    nav.chatFriendId,
                    layer = SpaceLayer.Chat,
                    peek = { layerPeek(nav, SpaceLayer.Chat, peek) },
                ) {
                    ChatScreen(model, it)
                }
                Layer(
                    if (nav.profile) Unit else null,
                    layer = SpaceLayer.Profile,
                    peek = { layerPeek(nav, SpaceLayer.Profile, peek) },
                ) {
                    ProfileScreen(model, profile)
                }
                Layer(
                    if (nav.widgetStudio) Unit else null,
                    layer = SpaceLayer.Widget,
                    peek = { layerPeek(nav, SpaceLayer.Widget, peek) },
                ) {
                    WidgetStudioScreen(model)
                }
                Layer(
                    nav.composer,
                    layer = SpaceLayer.Compose,
                    peek = { layerPeek(nav, SpaceLayer.Compose, peek) },
                ) {
                    ComposeScreen(model, it.draft)
                }
                Box(Modifier.fillMaxSize().page(SpaceLayer.AddFriend)) { AddFriendLayer(model) }

                AnimatedContent(
                    targetState = nav.toast,
                    modifier =
                        Modifier.align(Alignment.TopCenter)
                            .statusBarsPadding()
                            // Below the bar that holds Post, which is what someone needs next.
                            .padding(top = if (nav.composing) 56.dp else 0.dp)
                            .padding(horizontal = SpaceMetrics.margin, vertical = Gap.sm),
                    transitionSpec = {
                        (slideInVertically(SpaceMotion.lively()) { -it } + fadeIn() togetherWith
                                slideOutVertically { -it } + fadeOut())
                            .using(SizeTransform(clip = false))
                    },
                    contentAlignment = Alignment.TopCenter,
                    label = "toast",
                ) { toast ->
                    if (toast != null) ToastPill(toast)
                }
            }
        }
    }

    PredictiveBackHandler(enabled = nav.canGoBack) { events ->
        nav.peeking = nav.top
        events
            .onCompletion { if (it != null) nav.backProgress = 0f }
            .collect { nav.backProgress = it.progress }
        nav.back()
    }
    // Otherwise the keyboard goes on typing into the screen that has just been covered. The sheet
    // for adding a friend asks for it itself.
    LaunchedEffect(nav.top) { if (nav.top != SpaceLayer.AddFriend) focus.clearFocus() }
    LaunchedEffect(nav.draft?.posting) { if (nav.draft?.posting == Posting.Done) nav.dropDraft() }
    DisposableEffect(Unit) {
        onDispose {
            nav.composer?.draft?.discard()
            nav.dropDraft()
        }
    }
    LaunchedEffect(nav.top) {
        delay(420)
        nav.backProgress = 0f
        nav.peeking = null
    }
    LaunchedEffect(nav.toast?.id) {
        if (nav.toast != null) {
            delay(3200)
            nav.toast = null
        }
    }
    LaunchedEffect(model.notice) {
        val notice = model.notice
        if (notice != null) {
            model.notice = null
            haptics.warning()
            nav.say(notice.text, Ink.ember, name = notice.name)
        }
    }
    // A tap on the widget waits for whoever is writing a post.
    LaunchedEffect(model.deepLinkPost, nav.composing) {
        val tap = model.deepLinkPost
        if (tap != null && !nav.composing) {
            model.deepLinkPost = null
            nav.jumpToPost(tap.postID, model, tap.image)
        }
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
private fun thisMinute(): Long {
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val now by
        produceState(System.currentTimeMillis()) {
            lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
                while (true) {
                    value = System.currentTimeMillis()
                    delay(DateUtils.MINUTE_IN_MILLIS)
                }
            }
        }
    return now
}

@Composable
private fun Modifier.page(layer: SpaceLayer): Modifier =
    if (LocalSpaceNav.current.top == layer) this else clearAndSetSemantics {}

private fun layerPeek(nav: SpaceNav, layer: SpaceLayer, peek: Float): Float =
    if (nav.peeking == layer) peek else 0f

private fun Modifier.backPeek(progress: () -> Float): Modifier = graphicsLayer {
    val p = progress()
    if (p > 0f) {
        val scale = 1f - 0.08f * p
        scaleX = scale
        scaleY = scale
        translationX = 24.dp.toPx() * p
        shape = RoundedCornerShape(Corner.xl * p)
        clip = true
    }
}

@Composable
private fun <T : Any> Layer(
    state: T?,
    layer: SpaceLayer,
    peek: () -> Float,
    content: @Composable (T) -> Unit,
) {
    AnimatedContent(
        targetState = state,
        modifier = Modifier.fillMaxSize().page(layer),
        transitionSpec = {
            val arrive =
                if (layer == SpaceLayer.Compose) slideInVertically(SpaceMotion.settle()) { it }
                else
                    slideInHorizontally(SpaceMotion.settle()) { it / 3 } +
                        fadeIn(SpaceMotion.quick())
            val leave =
                if (layer == SpaceLayer.Compose) slideOutVertically(SpaceMotion.settle()) { it }
                else
                    slideOutHorizontally(SpaceMotion.settle()) { it / 3 } +
                        fadeOut(SpaceMotion.quick())
            val change =
                when {
                    initialState == null -> arrive togetherWith ExitTransition.None
                    targetState == null -> EnterTransition.None togetherWith leave
                    else -> fadeIn() togetherWith fadeOut()
                }
            change.using(null)
        },
        label = "layer",
    ) { value ->
        if (value != null) Box(Modifier.fillMaxSize().backPeek(peek)) { content(value) }
    }
}

@Composable
private fun Tabs(model: SpaceModel) {
    val nav = LocalSpaceNav.current
    Box(Modifier.fillMaxSize().page(SpaceLayer.Tabs)) {
        AnimatedContent(
            targetState = nav.tab,
            modifier = Modifier.fillMaxSize(),
            transitionSpec = {
                fadeIn(SpaceMotion.fade()) +
                    scaleIn(SpaceMotion.fade(), initialScale = 0.98f) togetherWith
                    fadeOut(SpaceMotion.quick())
            },
            label = "tab",
        ) { tab ->
            RefreshBox(model) {
                when (tab) {
                    SpaceTab.Wall -> WallScreen(model)
                    SpaceTab.Friends -> FriendsScreen(model)
                }
            }
        }
        Box(
            Modifier.align(Alignment.BottomCenter)
                .fillMaxWidth()
                .height(168.dp)
                .background(Brush.verticalGradient(listOf(Color.Transparent, Ink.canvas)))
        )
        SpaceBar(
            model,
            Modifier.align(Alignment.BottomCenter)
                .navigationBarsPadding()
                .padding(start = Gap.lg, end = Gap.lg, bottom = Gap.lg),
        )
    }
}

@Composable
private fun SpaceBar(model: SpaceModel, modifier: Modifier = Modifier) {
    val nav = LocalSpaceNav.current
    val haptics = LocalHaptics.current
    val waiting = model.unreadIDs.size + model.requests.size
    Row(
        modifier,
        horizontalArrangement = Arrangement.spacedBy(Gap.sm),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Row(
            Modifier.weight(1f, fill = false)
                .shadow(18.dp, CircleShape)
                .clip(CircleShape)
                .background(Ink.lifted)
                .padding(Gap.xs)
                .width(IntrinsicSize.Max),
            horizontalArrangement = Arrangement.spacedBy(Gap.xs),
        ) {
            BarTab(
                stringResource(R.string.nav_wall),
                Icons.Rounded.Home,
                nav.tab == SpaceTab.Wall,
                0,
                Modifier.weight(1f),
            ) {
                haptics.tick()
                nav.tab = SpaceTab.Wall
            }
            BarTab(
                stringResource(R.string.nav_friends),
                SpaceIcons.People,
                nav.tab == SpaceTab.Friends,
                waiting,
                Modifier.weight(1f),
            ) {
                haptics.tick()
                nav.tab = SpaceTab.Friends
            }
        }

        val source = remember { MutableInteractionSource() }
        Box(
            Modifier.size(64.dp)
                .pressScale(source, 0.9f)
                .shadow(18.dp, CircleShape)
                .clip(CircleShape)
                .background(Ink.accent)
                .clickable(
                    interactionSource = source,
                    indication = LocalIndication.current,
                    role = Role.Button,
                ) {
                    haptics.tap()
                    nav.compose()
                },
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                Icons.Rounded.Add,
                contentDescription = stringResource(R.string.common_new_post),
                modifier = Modifier.size(30.dp),
                tint = Ink.onAccent,
            )
        }
    }
}

@Composable
private fun BarTab(
    title: String,
    icon: ImageVector,
    selected: Boolean,
    badge: Int,
    modifier: Modifier = Modifier,
    onClick: () -> Unit,
) {
    val fill by
        animateColorAsState(if (selected) Ink.paper else Color.Transparent, label = "tabFill")
    val ink by animateColorAsState(if (selected) Ink.canvas else Ink.dust, label = "tabInk")
    val description =
        if (badge > 0) pluralStringResource(R.plurals.nav_waiting, badge, badge, title) else title
    Row(
        modifier
            .height(56.dp)
            .clip(CircleShape)
            .background(fill)
            .selectable(selected = selected, role = Role.Tab, onClick = onClick)
            .semantics { contentDescription = description }
            .padding(horizontal = Gap.lg),
        horizontalArrangement = Arrangement.spacedBy(Gap.sm, Alignment.CenterHorizontally),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box {
            Icon(icon, contentDescription = null, modifier = Modifier.size(22.dp), tint = ink)
            if (badge > 0) {
                Box(
                    Modifier.align(Alignment.TopEnd)
                        .offset(x = 4.dp, y = (-3).dp)
                        .size(10.dp)
                        .clip(CircleShape)
                        .background(Ink.violet)
                )
            }
        }
        Text(
            title,
            style = SpaceType.label,
            color = ink,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

@Composable
private fun ToastPill(toast: SpaceToast) {
    val nav = LocalSpaceNav.current
    val chat = toast.chatFriendId.takeUnless { nav.composing }
    val text =
        if (toast.name == null) stringResource(toast.text)
        else stringResource(toast.text, toast.name)
    Row(
        Modifier.semantics { liveRegion = LiveRegionMode.Polite }
            .shadow(16.dp, CircleShape)
            .clip(CircleShape)
            .background(Ink.lifted)
            .border(1.dp, toast.tint.edge, CircleShape)
            .clickable {
                if (chat != null) nav.openChat(chat)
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
        if (chat != null) {
            Icon(
                Icons.AutoMirrored.Rounded.KeyboardArrowRight,
                contentDescription = null,
                modifier = Modifier.size(18.dp),
                tint = Ink.dust,
            )
        }
    }
}
