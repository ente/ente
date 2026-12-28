package io.ente.space.ui

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animate
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.PagerState
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.rounded.Lock
import androidx.compose.material.icons.rounded.MoreVert
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.onLongClick
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.Velocity
import androidx.compose.ui.unit.dp
import io.ente.space.Load
import io.ente.space.R
import io.ente.space.SpaceComment
import io.ente.space.SpaceModel
import io.ente.space.SpacePost
import io.ente.space.SpaceQuote
import kotlin.math.roundToInt
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.launch

private const val HeaderRows = 2

@Composable
fun PostDetailScreen(model: SpaceModel, route: PostRoute) {
    val nav = LocalSpaceNav.current
    val post = model.post(route.id)
    if (post == null || post.unavailable || post.images.isEmpty()) {
        LaunchedEffect(route) { if (nav.route == route) nav.closePost() }
    } else {
        OpenedPost(model, post, route.image)
    }
}

@Stable
private class ThrowBack(
    private val limit: Float,
    private val flick: Float,
    private val scope: CoroutineScope,
    private val onArm: () -> Unit,
    private val onThrow: () -> Unit,
) : NestedScrollConnection {
    var offset by mutableFloatStateOf(0f)
        private set

    val progress: Float
        get() = offset / limit

    private var armed = false
    private var settling: Job? = null

    override fun onPreScroll(available: Offset, source: NestedScrollSource): Offset {
        if (source != NestedScrollSource.UserInput || offset <= 0f || available.y >= 0f) {
            return Offset.Zero
        }
        settling?.cancel()
        val next = (offset + available.y).coerceAtLeast(0f)
        val used = next - offset
        move(next)
        return Offset(0f, used)
    }

    override fun onPostScroll(
        consumed: Offset,
        available: Offset,
        source: NestedScrollSource,
    ): Offset {
        if (source != NestedScrollSource.UserInput || available.y <= 0f) return Offset.Zero
        settling?.cancel()
        move(offset + available.y)
        return Offset(0f, available.y)
    }

    override suspend fun onPreFling(available: Velocity): Velocity {
        if (offset <= 0f) return Velocity.Zero
        if (offset > limit || available.y > flick) onThrow() else settle()
        return available
    }

    private fun move(next: Float) {
        offset = next
        val past = next > limit
        if (past != armed) {
            armed = past
            if (past) onArm()
        }
    }

    private fun settle() {
        settling = scope.launch {
            animate(offset, 0f, animationSpec = SpaceMotion.settle()) { value, _ -> move(value) }
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun OpenedPost(model: SpaceModel, post: SpacePost, image: Int) {
    val nav = LocalSpaceNav.current
    val haptics = LocalHaptics.current
    val scope = rememberCoroutineScope()
    val density = LocalDensity.current
    val focus = LocalFocusManager.current
    val author = post.author
    val mine = model.isMine(post)
    val canReply = !mine && model.friend(author.id) != null
    val comments = model.comments(post.id)
    val commentsLoad = model.commentsLoad(post.id)

    val draft = remember { PostDraft() }
    val privateRows = if (draft.receipts.isEmpty()) 0 else draft.receipts.size + 1
    val audience = draft.audience(canReply)
    var scrollTarget by remember { mutableIntStateOf(0) }
    var removing by remember { mutableStateOf(false) }
    val last = post.images.size - 1
    val pager = rememberPagerState(initialPage = image) { post.images.size }
    val showing = post.images[pager.currentPage.coerceIn(0, last)]
    val list = rememberLazyListState()
    val bursts = remember { HeartBursts() }
    val pull =
        remember(density, scope) {
            ThrowBack(
                limit = with(density) { 120.dp.toPx() },
                flick = with(density) { 900.dp.toPx() },
                scope = scope,
                onArm = haptics::threshold,
                onThrow = nav::closePost,
            )
        }

    LaunchedEffect(post.id) { model.loadComments(post.id) }
    LaunchedEffect(draft.sends) { if (draft.sends > 0) list.animateScrollToItem(scrollTarget) }
    // The box for a private reply has just become the one for everyone.
    LaunchedEffect(canReply) { if (!canReply) focus.clearFocus() }

    val like: (Offset) -> Unit = { at ->
        if (!mine) {
            if (!post.liked) model.toggleLike(post.id)
            bursts.pop(at)
            haptics.heart()
        }
    }

    val send: () -> Unit = {
        val row =
            when (audience) {
                Audience.Friends -> HeaderRows + privateRows + comments.size
                Audience.OnlyYou -> HeaderRows + draft.receipts.size
            }
        val quote = SpaceQuote(post.id, pager.currentPage, showing)
        if (draft.send(model, post, audience, quote)) {
            scrollTarget = row
            when (audience) {
                Audience.Friends -> haptics.tap()
                Audience.OnlyYou -> {
                    haptics.success()
                    nav.say(
                        R.string.post_sent,
                        Ink.violet,
                        chat = author.id,
                        model.plainName(author),
                    )
                }
            }
        }
    }

    Box(
        Modifier.screenSurface(Color.Transparent).drawBehind {
            drawRect(Ink.canvas, alpha = 1f - (pull.progress * 0.3f).coerceIn(0f, 0.7f))
        }
    ) {
        Column(
            Modifier.fillMaxSize()
                .offset { IntOffset(0, pull.offset.roundToInt()) }
                .statusBarsPadding()
        ) {
            PostBar(mine, onRemove = { removing = true }, onBack = nav::closePost)
            LazyColumn(
                modifier = Modifier.weight(1f).fillMaxWidth().nestedScroll(pull),
                state = list,
                contentPadding = PaddingValues(bottom = Gap.xl),
            ) {
                item(key = "photo") { PhotoCard(model, post, pager, bursts, like) }
                item(key = "author") {
                    val below = if (draft.receipts.isEmpty()) Gap.xl else Gap.sm
                    AuthorBlock(model, post, canReply, mine, Modifier.padding(bottom = below))
                }
                items(draft.receipts.size, key = { "receipt-$it" }) { index ->
                    Receipt(
                        words = draft.receipts[index],
                        name = model.plainName(author),
                        onOpen = { nav.openChat(author.id) },
                        modifier =
                            Modifier.animateItem()
                                .padding(horizontal = SpaceMetrics.margin, vertical = Gap.xs),
                    )
                }
                // Nothing below here is an answer to what was said in private.
                if (draft.receipts.isNotEmpty()) {
                    item(key = "fence") {
                        Box(
                            Modifier.animateItem()
                                .padding(horizontal = SpaceMetrics.margin)
                                .padding(top = Gap.lg, bottom = Gap.sm)
                                .fillMaxWidth()
                                .height(1.dp)
                                .background(Ink.line)
                        )
                    }
                }
                if (
                    commentsLoad == Load.Failed || comments.isEmpty() && commentsLoad != Load.Ready
                ) {
                    item(key = "load") {
                        LoadNote(
                            commentsLoad,
                            R.string.post_comments_failed,
                            onRetry = { model.loadComments(post.id) },
                        )
                    }
                } else if (comments.isEmpty()) {
                    item(key = "quiet") {
                        Text(
                            stringResource(
                                if (mine) R.string.post_no_comments
                                else R.string.post_no_comments_first
                            ),
                            Modifier.animateItem()
                                .padding(horizontal = SpaceMetrics.margin, vertical = Gap.sm),
                            style = SpaceType.prose,
                            color = Ink.dust,
                        )
                    }
                }
                items(comments, key = { it.key }) { comment ->
                    CommentRow(
                        comment,
                        model,
                        onDelete =
                            { model.deleteComment(post.id, comment) }.takeIf { comment.canDelete },
                        modifier = Modifier.animateItem(),
                    )
                }
            }
            Composer(
                audience = audience,
                canSwitch = canReply,
                firstName = author.name,
                words = draft.words(audience),
                ready = audience == Audience.OnlyYou || commentsLoad == Load.Ready,
                onWords = { draft.type(it, audience) },
                onAudience = draft::choose,
                onSend = send,
            )
        }
    }

    if (removing) {
        RemoveDialog(
            title = stringResource(R.string.post_remove_title),
            body = stringResource(R.string.post_remove_body),
            keep = stringResource(R.string.post_remove_keep),
            onDismiss = { removing = false },
            onRemove = {
                model.removePost(post.id)
                nav.closePost()
                nav.say(R.string.post_removed, Ink.dust)
            },
        )
    }
}

@Composable
private fun PostBar(mine: Boolean, onRemove: () -> Unit, onBack: () -> Unit) {
    var menuOpen by remember { mutableStateOf(false) }
    TopBar(
        Icons.AutoMirrored.Rounded.ArrowBack,
        stringResource(R.string.common_back),
        onBack,
    ) {
        if (mine) {
            Box {
                SpaceIconButton(
                    Icons.Rounded.MoreVert,
                    stringResource(R.string.post_more),
                    { menuOpen = true },
                )
                RemoveMenu(
                    menuOpen,
                    stringResource(R.string.post_remove_menu),
                    onDismiss = { menuOpen = false },
                    onRemove = onRemove,
                )
            }
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun PhotoCard(
    model: SpaceModel,
    post: SpacePost,
    pager: PagerState,
    bursts: HeartBursts,
    onDoubleTap: (Offset) -> Unit,
) {
    val haptics = LocalHaptics.current
    val doubleTap by rememberUpdatedState(onDoubleTap)
    LaunchedEffect(pager) { snapshotFlow { pager.settledPage }.drop(1).collect { haptics.tick() } }
    Box(
        Modifier.padding(horizontal = Gap.md)
            .fillMaxWidth()
            .aspectRatio(printAspect(photoAspect(post.images.first(), post.aspect)))
    ) {
        Box(
            Modifier.fillMaxSize().sharedPhoto(post.id).clip(SpaceShape.xl).pointerInput(Unit) {
                detectTapGestures(onDoubleTap = { at -> doubleTap(at) })
            }
        ) {
            HorizontalPager(state = pager, modifier = Modifier.fillMaxSize()) { page ->
                val image = post.images[page]
                Box(Modifier.fillMaxSize()) {
                    SpacePhoto(
                        image,
                        Modifier.fillMaxSize(),
                        description =
                            stringResource(
                                R.string.post_photo_by,
                                page + 1,
                                post.images.size,
                                post.author.name,
                            ),
                    )
                    if (image in post.videos) {
                        PostVideo(model, image, Modifier.fillMaxSize())
                    }
                }
            }
            if (post.images.size > 1) {
                CarouselDots(
                    post.images.size,
                    pager.currentPage,
                    Modifier.align(Alignment.BottomCenter).padding(bottom = Gap.md),
                )
            }
        }
        HeartBurstLayer(bursts, Modifier.matchParentSize())
    }
}

@Composable
private fun AuthorBlock(
    model: SpaceModel,
    post: SpacePost,
    canMessage: Boolean,
    mine: Boolean,
    modifier: Modifier = Modifier,
) {
    val nav = LocalSpaceNav.current
    val author = post.author
    val message = stringResource(R.string.common_message, model.plainName(author))
    Column(
        modifier.fillMaxWidth().padding(start = SpaceMetrics.margin, top = Gap.lg, end = Gap.md)
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            PersonFace(
                author,
                48.dp,
                if (canMessage) {
                    Modifier.clip(CircleShape)
                        .clickable(role = Role.Button) { nav.openChat(author.id) }
                        .semantics { contentDescription = message }
                } else {
                    Modifier
                },
            )
            Column(Modifier.weight(1f).padding(horizontal = Gap.md)) {
                PersonName(author, model)
                Text(
                    longAge(post),
                    style = SpaceType.small,
                    color = Ink.dust,
                )
            }
            LikeButton(
                post.liked,
                if (mine) post.likes else 0,
                { model.toggleLike(post.id) },
                enabled = !mine,
            )
        }
        if (post.caption.isNotEmpty()) {
            Text(
                post.caption,
                Modifier.padding(top = Gap.lg, end = Gap.sm),
                style = SpaceType.proseLarge,
            )
        }
    }
}

@Composable
private fun CommentRow(
    comment: SpaceComment,
    model: SpaceModel,
    onDelete: (() -> Unit)?,
    modifier: Modifier = Modifier,
) {
    val haptics = LocalHaptics.current
    val delete = stringResource(R.string.post_comment_delete)
    var menuOpen by remember { mutableStateOf(false) }
    val openMenu = {
        haptics.hold()
        menuOpen = true
    }
    Box(modifier) {
        CommentLine(
            comment,
            Modifier.fillMaxWidth()
                .then(
                    if (onDelete == null) Modifier
                    else
                        Modifier.pointerInput(Unit) {
                                detectTapGestures(onLongPress = { openMenu() })
                            }
                            .semantics {
                                onLongClick(delete) {
                                    openMenu()
                                    true
                                }
                            }
                )
                .padding(horizontal = SpaceMetrics.margin, vertical = Gap.sm),
        ) {
            PersonName(comment.author, model, style = SpaceType.label)
        }
        if (onDelete != null) {
            RemoveMenu(
                menuOpen,
                delete,
                onDismiss = { menuOpen = false },
                onRemove = onDelete,
            )
        }
    }
}

@Composable
internal fun CommentLine(
    comment: SpaceComment,
    modifier: Modifier = Modifier,
    name: @Composable () -> Unit,
) {
    Row(modifier, horizontalArrangement = Arrangement.spacedBy(Gap.md)) {
        PersonFace(comment.author, 36.dp)
        Column(Modifier.weight(1f)) {
            name()
            Text(comment.text, style = SpaceType.prose)
        }
    }
}

@Composable
internal fun Receipt(
    words: String,
    name: String,
    onOpen: () -> Unit,
    modifier: Modifier = Modifier,
) {
    Row(
        modifier
            .fillMaxWidth()
            .clip(SpaceShape.lg)
            .background(Ink.violet.wash)
            .clickable(
                onClickLabel = stringResource(R.string.post_open_chat),
                role = Role.Button,
                onClick = onOpen,
            )
            .padding(Gap.md),
        horizontalArrangement = Arrangement.spacedBy(Gap.md),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(
            Icons.Rounded.Lock,
            contentDescription = null,
            modifier = Modifier.size(18.dp),
            tint = Ink.violet,
        )
        Column(Modifier.weight(1f)) {
            Text(
                stringResource(R.string.post_replied, name),
                style = SpaceType.small,
                color = Ink.violet,
            )
            Text(
                words,
                style = SpaceType.prose,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
        }
        Icon(
            Icons.AutoMirrored.Rounded.KeyboardArrowRight,
            contentDescription = null,
            modifier = Modifier.size(20.dp),
            tint = Ink.violet,
        )
    }
}

private val SheetShape = RoundedCornerShape(topStart = Corner.xl, topEnd = Corner.xl)

@Composable
internal fun Composer(
    audience: Audience,
    canSwitch: Boolean,
    firstName: String,
    words: String,
    ready: Boolean,
    onWords: (String) -> Unit,
    onAudience: (Audience) -> Unit,
    onSend: () -> Unit,
    shape: Shape = SheetShape,
) {
    val wash by animateColorAsState(lerp(Ink.raised, audience.tint, 0.09f), label = "composerWash")
    val edge by animateColorAsState(audience.tint.edge, label = "composerEdge")
    Column(
        Modifier.fillMaxWidth()
            .background(wash, shape)
            .border(1.dp, edge, shape)
            .navigationBarsPadding()
            .imePadding()
            .padding(start = Gap.md, top = Gap.md, end = Gap.md, bottom = Gap.sm),
        verticalArrangement = Arrangement.spacedBy(Gap.sm),
    ) {
        if (canSwitch) AudienceSwitch(audience, onAudience)
        AudienceField(
            value = words,
            onValueChange = onWords,
            audience = audience,
            placeholder =
                when (audience) {
                    Audience.Friends -> stringResource(R.string.post_add_comment)
                    Audience.OnlyYou -> stringResource(R.string.post_reply_to, firstName)
                },
            onSend = onSend,
            enabled = ready,
        )
    }
}

@Composable
private fun AudienceSwitch(audience: Audience, onChange: (Audience) -> Unit) {
    val haptics = LocalHaptics.current
    val slide by
        animateFloatAsState(
            if (audience == Audience.OnlyYou) 1f else 0f,
            SpaceMotion.lively(),
            label = "audienceSlide",
        )
    val fill by animateColorAsState(audience.tint, label = "audienceFill")
    Row(
        Modifier.fillMaxWidth()
            .height(56.dp)
            .clip(CircleShape)
            .background(Ink.lifted)
            .padding(Gap.xs)
            .drawBehind {
                val half = size.width / 2f
                val start =
                    if (layoutDirection == LayoutDirection.Rtl) half * (1f - slide)
                    else half * slide
                drawRoundRect(
                    color = fill,
                    topLeft = Offset(start, 0f),
                    size = Size(half, size.height),
                    cornerRadius = CornerRadius(size.height / 2f),
                )
            }
            .selectableGroup()
    ) {
        Audience.entries.forEach { side ->
            AudienceSide(side, selected = side == audience, modifier = Modifier.weight(1f)) {
                if (side != audience) {
                    haptics.tick()
                    onChange(side)
                }
            }
        }
    }
}

@Composable
private fun AudienceSide(
    side: Audience,
    selected: Boolean,
    modifier: Modifier = Modifier,
    onClick: () -> Unit,
) {
    val ink by animateColorAsState(if (selected) side.onTint else Ink.dust, label = "sideInk")
    Row(
        modifier
            .fillMaxHeight()
            .clip(CircleShape)
            .selectable(selected = selected, role = Role.RadioButton, onClick = onClick),
        horizontalArrangement = Arrangement.Center,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(
            when (side) {
                Audience.Friends -> SpaceIcons.People
                Audience.OnlyYou -> Icons.Rounded.Lock
            },
            contentDescription = null,
            modifier = Modifier.size(16.dp),
            tint = ink,
        )
        Spacer(Modifier.width(Gap.sm))
        Text(
            stringResource(
                when (side) {
                    Audience.Friends -> R.string.post_comment
                    Audience.OnlyYou -> R.string.post_private_reply
                }
            ),
            style = SpaceType.label,
            color = ink,
            maxLines = 1,
        )
    }
}
