package io.ente.space.ui

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.gestures.DraggableState
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.draggable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.rounded.Delete
import androidx.compose.material.icons.rounded.Lock
import androidx.compose.material.icons.rounded.MoreVert
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Velocity
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.ente.components.ActionButton
import io.ente.components.ActionDensity
import io.ente.components.ActionSize
import io.ente.components.ActionVariant
import io.ente.components.ConfirmDialog
import io.ente.components.IconAction
import io.ente.components.IconActionKind
import io.ente.components.ModalSheet
import io.ente.space.Load
import io.ente.space.PostDraft
import io.ente.space.SpaceModel
import io.ente.space.Strings
import io.ente.space.aspect
import io.ente.space.bindings.Comment
import io.ente.space.bindings.CommentReaction
import io.ente.space.bindings.Quote
import io.ente.space.displayName
import io.ente.space.isShowable
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

private data class CommentMenuState(val commentID: String, val includeActions: Boolean)

private class PostDismissState(
    private val scope: CoroutineScope,
    private val list: LazyListState,
    private val enabled: () -> Boolean,
    private val onDismissStart: () -> Unit,
    private val onDismiss: () -> Unit,
    private val dismissDistancePx: () -> Float,
    private val flingDistancePx: () -> Float,
    private val dismissVelocityPx: () -> Float,
    private val screenHeightPx: () -> Float,
) {
    var dragPx by mutableFloatStateOf(0f)
        private set

    var dismissing by mutableStateOf(false)
        private set

    val progress: Float
        get() = (dragPx / (screenHeightPx() * 0.45f)).coerceIn(0f, 1f)

    private var settleJob: Job? = null
    private var touchActive = false
    private var draggingList = false
    private var draggingTopBar = false

    fun setTouchActive(active: Boolean) {
        touchActive = active
    }

    fun stopTopBarDrag(velocityY: Float) {
        if (!draggingTopBar) return
        draggingTopBar = false
        settle(velocityY)
    }

    val connection =
        object : NestedScrollConnection {
            override fun onPreScroll(available: Offset, source: NestedScrollSource): Offset {
                if (dismissing) return Offset(0f, available.y)
                if (
                    draggingTopBar ||
                        !enabled() ||
                        !touchActive ||
                        source != NestedScrollSource.UserInput ||
                        available.y == 0f
                ) {
                    return Offset.Zero
                }
                if (dragPx > 0f) {
                    settleJob?.cancel()
                    val next = (dragPx + available.y).coerceAtLeast(0f)
                    val consumedY = next - dragPx
                    dragPx = next
                    draggingList = next > 0f
                    return Offset(0f, consumedY)
                }
                return Offset.Zero
            }

            override fun onPostScroll(
                consumed: Offset,
                available: Offset,
                source: NestedScrollSource,
            ): Offset {
                if (dismissing) return Offset(0f, available.y)
                if (
                    draggingTopBar ||
                        !enabled() ||
                        !touchActive ||
                        source != NestedScrollSource.UserInput
                ) {
                    return Offset.Zero
                }
                val atTop =
                    list.firstVisibleItemIndex == 0 && list.firstVisibleItemScrollOffset == 0
                if (consumed.y == 0f && available.y > 0f && atTop) {
                    settleJob?.cancel()
                    draggingList = true
                    dragPx = (dragPx + available.y).coerceAtLeast(0f)
                    return Offset(0f, available.y)
                }
                return Offset.Zero
            }

            override suspend fun onPreFling(available: Velocity): Velocity {
                if (dismissing) return Velocity(0f, available.y)
                if (draggingTopBar) return Velocity.Zero
                val wasDraggingList = draggingList
                draggingList = false
                if (wasDraggingList && dragPx > 0f) {
                    settle(available.y)
                    return Velocity(0f, available.y)
                }
                return Velocity.Zero
            }
        }

    val topBarDrag = DraggableState { delta ->
        if (!enabled() || dismissing || draggingList) return@DraggableState
        draggingTopBar = true
        settleJob?.cancel()
        dragPx = (dragPx + delta).coerceAtLeast(0f)
    }

    fun settle(velocityY: Float) {
        if (dismissing || dragPx <= 0f) return
        settleJob?.cancel()
        if (!enabled()) {
            dragPx = 0f
            return
        }
        val shouldDismiss =
            dragPx >= dismissDistancePx() ||
                (dragPx >= flingDistancePx() && velocityY >= dismissVelocityPx())
        if (shouldDismiss) {
            dismissing = true
            onDismissStart()
            settleJob = scope.launch {
                val anim = Animatable(dragPx)
                anim.animateTo(screenHeightPx(), tween(160)) { dragPx = value }
                onDismiss()
            }
        } else {
            settleJob = scope.launch {
                val anim = Animatable(dragPx)
                anim.animateTo(0f, spring(stiffness = Spring.StiffnessMediumLow)) { dragPx = value }
            }
        }
    }

    fun resetIfIdle() {
        if (!dismissing) {
            settleJob?.cancel()
            settleJob = null
            draggingList = false
            draggingTopBar = false
            dragPx = 0f
        }
    }
}

@Composable
private fun rememberPostDismissState(
    postID: Long,
    enabled: Boolean,
    list: LazyListState,
    onDismissStart: () -> Unit,
    onDismiss: () -> Unit,
): PostDismissState {
    val scope = rememberCoroutineScope()
    val density = LocalDensity.current
    val screenHeightDp = LocalConfiguration.current.screenHeightDp
    val currentEnabled by rememberUpdatedState(enabled)
    val currentOnDismissStart by rememberUpdatedState(onDismissStart)
    val currentOnDismiss by rememberUpdatedState(onDismiss)
    val dismissDistancePx by rememberUpdatedState(with(density) { 120.dp.toPx() })
    val flingDistancePx by rememberUpdatedState(with(density) { 32.dp.toPx() })
    val dismissVelocityPx by rememberUpdatedState(with(density) { 900.dp.toPx() })
    val screenHeightPx by
        rememberUpdatedState(with(density) { screenHeightDp.dp.toPx().coerceAtLeast(1f) })
    val state =
        remember(postID, list, scope) {
            PostDismissState(
                scope = scope,
                list = list,
                enabled = { currentEnabled },
                onDismissStart = { currentOnDismissStart() },
                onDismiss = { currentOnDismiss() },
                dismissDistancePx = { dismissDistancePx },
                flingDistancePx = { flingDistancePx },
                dismissVelocityPx = { dismissVelocityPx },
                screenHeightPx = { screenHeightPx },
            )
        }
    LaunchedEffect(enabled) { if (!enabled) state.resetIfIdle() }
    return state
}

private data class ReactionGroup(val emoji: String, val count: Int, val mine: Boolean)

private fun reactionGroups(reactions: List<CommentReaction>): List<ReactionGroup> {
    val ownEmoji = reactions.firstOrNull { it.mine }?.emoji
    val counts = LinkedHashMap<String, Int>()
    for (reaction in reactions) {
        if (!reaction.mine) counts[reaction.emoji] = (counts[reaction.emoji] ?: 0) + 1
    }
    if (ownEmoji != null) counts[ownEmoji] = (counts[ownEmoji] ?: 0) + 1
    return counts.map { (emoji, count) -> ReactionGroup(emoji, count, mine = emoji == ownEmoji) }
}

private fun orderedReactions(reactions: List<CommentReaction>): List<CommentReaction> {
    val ownFirst = reactions.sortedByDescending { it.mine }
    val groups = LinkedHashMap<String, MutableList<CommentReaction>>()
    for (reaction in ownFirst) {
        groups.getOrPut(reaction.emoji) { mutableListOf() }.add(reaction)
    }
    return groups.values.flatten()
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
fun PostDetailScreen(model: SpaceModel, route: PostRoute) {
    val nav = LocalSpaceNav.current
    val view = LocalView.current
    val focus = LocalFocusManager.current
    val post = model.post(route.id)
    if (post == null || !post.isShowable) {
        LaunchedEffect(route) { if (nav.route == route) nav.closePost() }
        return
    }

    val mine = model.isMine(post)
    val canReply = !mine && model.friend(post.author.id) != null
    val comments = model.comments(post.id)
    val commentsLoad = model.commentsLoad(post.id)
    var chosenAudience by remember { mutableStateOf(Audience.Friends) }
    val audience = if (canReply) chosenAudience else Audience.Friends
    val commentDraft = PostDraft.Comment(post.id)
    val replyDraft = PostDraft.Reply(post.id)
    var commentText by
        remember(post.id) { mutableStateOf(model.takeUnsent(commentDraft).orEmpty()) }
    var replyText by remember(post.id) { mutableStateOf(model.takeUnsent(replyDraft).orEmpty()) }
    val latestComment by rememberUpdatedState(commentText)
    val latestReply by rememberUpdatedState(replyText)
    val receipts = remember { mutableStateListOf<String>() }
    var menuOpen by remember { mutableStateOf(false) }
    var removing by remember { mutableStateOf(false) }
    var commentMenu by remember(post.id) { mutableStateOf<CommentMenuState?>(null) }
    var reactionsCommentID by remember(post.id) { mutableStateOf<String?>(null) }
    val reactionsComment = reactionsCommentID?.let { id ->
        comments.firstOrNull { it.id == id && it.reactions.isNotEmpty() }
    }
    var pickingEmojiCommentID by remember(post.id) { mutableStateOf<String?>(null) }
    val pickingComment = pickingEmojiCommentID?.let { id ->
        comments.firstOrNull { it.id == id && !model.isSendingComment(it.id) }
    }
    val pager = rememberPagerState(initialPage = route.image) { post.photos.size }
    val list = rememberLazyListState()
    val canSwipeDismiss =
        commentMenu == null &&
            !menuOpen &&
            !removing &&
            reactionsComment == null &&
            pickingComment == null
    val dismiss =
        rememberPostDismissState(
            postID = post.id,
            enabled = canSwipeDismiss,
            list = list,
            onDismissStart = { focus.clearFocus() },
            onDismiss = { if (nav.route == route) nav.closePost() },
        )
    val doubleTap by rememberUpdatedState {
        if (!mine && !post.liked) model.toggleLike(post.id)
        if (!mine) view.heart()
    }

    LaunchedEffect(post.id) { model.loadComments(post.id) }
    LaunchedEffect(comments) {
        val current = commentMenu ?: return@LaunchedEffect
        val valid = comments.any { it.id == current.commentID && !model.isSendingComment(it.id) }
        if (!valid) commentMenu = null
    }
    LaunchedEffect(reactionsComment) { if (reactionsComment == null) reactionsCommentID = null }
    LaunchedEffect(pickingComment) { if (pickingComment == null) pickingEmojiCommentID = null }
    LaunchedEffect(model.unsent[commentDraft]) {
        model.takeUnsent(commentDraft)?.let { commentText = givenBack(it, commentText) }
    }
    LaunchedEffect(model.unsent[replyDraft]) {
        model.takeUnsent(replyDraft)?.let { replyText = givenBack(it, replyText) }
    }
    DisposableEffect(post.id) {
        onDispose {
            model.keepUnsent(commentDraft, latestComment)
            model.keepUnsent(replyDraft, latestReply)
        }
    }
    LaunchedEffect(route.image) {
        val target = route.image.coerceIn(0, post.photos.lastIndex)
        if (pager.currentPage != target) pager.scrollToPage(target)
    }
    LaunchedEffect(canReply) { if (!canReply) focus.clearFocus() }

    Box(Modifier.fillMaxSize()) {
        if (dismiss.dragPx > 0f) {
            Box(
                Modifier.fillMaxSize()
                    .background(
                        Ink.canvas.copy(alpha = (1f - dismiss.progress * 0.7f).coerceIn(0f, 1f))
                    )
            )
        }
        Column(
            Modifier.fillMaxSize()
                .graphicsLayer {
                    val progress = dismiss.progress
                    translationY = dismiss.dragPx
                    if (progress > 0f) {
                        val scale = 1f - 0.05f * progress
                        scaleX = scale
                        scaleY = scale
                        shape = RoundedCornerShape(28.dp.toPx() * progress)
                        clip = true
                    }
                }
                .screenSurface()
                .statusBarsPadding()
        ) {
            Box(
                Modifier.draggable(
                    state = dismiss.topBarDrag,
                    orientation = Orientation.Vertical,
                    enabled = canSwipeDismiss && !dismiss.dismissing,
                    onDragStopped = { dismiss.stopTopBarDrag(it) },
                )
            ) {
                TopBar(
                    Icons.AutoMirrored.Rounded.ArrowBack,
                    Strings.commonBack,
                    nav::closePost,
                ) {
                    if (mine) {
                        Box {
                            IconAction({ menuOpen = true }, kind = IconActionKind.Circular) {
                                Icon(
                                    Icons.Rounded.MoreVert,
                                    Strings.postMore,
                                    Modifier.size(22.dp),
                                )
                            }
                            RemoveMenu(
                                menuOpen,
                                Strings.postRemoveMenu,
                                onDismiss = { menuOpen = false },
                                onRemove = { removing = true },
                            )
                        }
                    }
                }
            }

            Box(
                Modifier.weight(1f)
                    .fillMaxWidth()
                    .pointerInput(post.id) {
                        awaitEachGesture {
                            awaitFirstDown(
                                requireUnconsumed = false,
                                pass = PointerEventPass.Initial,
                            )
                            dismiss.setTouchActive(true)
                            try {
                                do {
                                    val event = awaitPointerEvent(PointerEventPass.Initial)
                                } while (event.changes.any { it.pressed })
                            } finally {
                                dismiss.setTouchActive(false)
                            }
                        }
                    }
                    .nestedScroll(dismiss.connection)
            ) {
                LazyColumn(
                    modifier = Modifier.fillMaxSize(),
                    state = list,
                    contentPadding = PaddingValues(bottom = Gap.xl),
                ) {
                    item(key = "photo") {
                        Box(
                            Modifier.padding(horizontal = Gap.md)
                                .fillMaxWidth()
                                .aspectRatio(
                                    printAspect(
                                        photoAspect(post.photos.first().picture, post.aspect)
                                    )
                                )
                                .clip(SpaceShape.xl)
                                .pointerInput(post.id) {
                                    detectTapGestures(onDoubleTap = { doubleTap() })
                                }
                        ) {
                            HorizontalPager(state = pager, modifier = Modifier.fillMaxSize()) { page
                                ->
                                val photo = post.photos[page]
                                Box(Modifier.fillMaxSize()) {
                                    SpacePhoto(
                                        photo.picture,
                                        Modifier.fillMaxSize(),
                                        description =
                                            Strings.postPhotoBy(
                                                page + 1,
                                                post.photos.size,
                                                post.author.displayName,
                                            ),
                                    )
                                    if (photo.video) {
                                        PostVideo(
                                            model,
                                            photo.picture,
                                            visible = nav.postVisible && pager.currentPage == page,
                                            Modifier.fillMaxSize(),
                                        )
                                    }
                                }
                            }
                            if (post.photos.size > 1) {
                                CarouselDots(
                                    post.photos.size,
                                    pager.currentPage,
                                    Modifier.align(Alignment.BottomCenter).padding(bottom = Gap.md),
                                )
                            }
                        }
                    }

                    item(key = "author") {
                        val messageLabel = Strings.commonMessage(model.plainName(post.author))
                        Column(
                            Modifier.fillMaxWidth()
                                .padding(horizontal = SpaceMetrics.margin, vertical = Gap.lg)
                        ) {
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                PersonFace(
                                    post.author,
                                    46.dp,
                                    if (canReply) {
                                        Modifier.clip(CircleShape)
                                            .clickable(role = Role.Button) {
                                                nav.openChat(post.author.id)
                                            }
                                            .semantics { contentDescription = messageLabel }
                                    } else Modifier,
                                )
                                Column(Modifier.weight(1f).padding(horizontal = Gap.md)) {
                                    PersonName(post.author, model)
                                    Text(longAge(post), style = SpaceType.small, color = Ink.dust)
                                }
                                LikeButton(
                                    post.liked,
                                    if (mine) post.likes.toInt() else 0,
                                    { model.toggleLike(post.id) },
                                    enabled = !mine,
                                )
                            }
                            val caption = post.caption.orEmpty()
                            if (caption.isNotEmpty()) {
                                Text(
                                    caption,
                                    Modifier.padding(top = Gap.md),
                                    style = SpaceType.proseLarge,
                                )
                            }
                        }
                    }

                    items(receipts.size, key = { "receipt-$it" }) { index ->
                        Row(
                            Modifier.fillMaxWidth()
                                .padding(horizontal = SpaceMetrics.margin, vertical = Gap.xs)
                                .clip(SpaceShape.lg)
                                .background(Ink.violet.wash)
                                .clickable(role = Role.Button) { nav.openChat(post.author.id) }
                                .padding(Gap.md),
                            horizontalArrangement = Arrangement.spacedBy(Gap.md),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Icon(Icons.Rounded.Lock, null, Modifier.size(18.dp), Ink.violet)
                            Column(Modifier.weight(1f)) {
                                Text(
                                    Strings.postReplied(model.plainName(post.author)),
                                    style = SpaceType.small,
                                    color = Ink.violet,
                                )
                                Text(
                                    receipts[index],
                                    style = SpaceType.prose,
                                    maxLines = 2,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                            Icon(
                                Icons.AutoMirrored.Rounded.KeyboardArrowRight,
                                null,
                                Modifier.size(20.dp),
                                Ink.violet,
                            )
                        }
                    }

                    if (receipts.isNotEmpty()) {
                        item(key = "divider") {
                            HorizontalDivider(
                                Modifier.padding(
                                    horizontal = SpaceMetrics.margin,
                                    vertical = Gap.md,
                                ),
                                color = Ink.line,
                            )
                        }
                    }

                    if (
                        commentsLoad == Load.Failed ||
                            (comments.isEmpty() && commentsLoad != Load.Ready)
                    ) {
                        item(key = "load") {
                            LoadNote(
                                commentsLoad,
                                Strings.postCommentsFailed,
                                onRetry = { model.loadComments(post.id) },
                            )
                        }
                    } else if (comments.isEmpty()) {
                        item(key = "empty") {
                            Text(
                                Strings.postNoComments,
                                Modifier.padding(
                                    horizontal = SpaceMetrics.margin,
                                    vertical = Gap.sm,
                                ),
                                style = SpaceType.prose,
                                color = Ink.dust,
                            )
                        }
                    }

                    items(comments, key = { it.id }) { comment ->
                        val activeMenu = commentMenu?.takeIf { it.commentID == comment.id }
                        CommentItem(
                            comment = comment,
                            model = model,
                            isSending = model.isSendingComment(comment.id),
                            menuOpen = activeMenu != null,
                            includeMenuActions = activeMenu?.includeActions == true,
                            onOpenMenu = { includeActions ->
                                commentMenu = CommentMenuState(comment.id, includeActions)
                            },
                            onDismissMenu = {
                                if (commentMenu?.commentID == comment.id) commentMenu = null
                            },
                            onReact = { emoji -> model.reactToComment(post.id, comment.id, emoji) },
                            onMore = { pickingEmojiCommentID = comment.id },
                            onShowReactions = { reactionsCommentID = comment.id },
                            onDelete = { model.deleteComment(post.id, comment) },
                        )
                    }
                }
            }

            Column(
                Modifier.fillMaxWidth()
                    .background(Ink.raised)
                    .navigationBarsPadding()
                    .imePadding()
                    .padding(horizontal = Gap.md, vertical = Gap.sm),
                verticalArrangement = Arrangement.spacedBy(Gap.sm),
            ) {
                if (canReply) {
                    SegmentedPill(
                        selected = audience,
                        options =
                            listOf(
                                SegmentOption(
                                    Audience.Friends,
                                    Strings.postComment,
                                    SpaceIcons.People,
                                    Audience.Friends.tint,
                                    Audience.Friends.onTint,
                                ),
                                SegmentOption(
                                    Audience.OnlyYou,
                                    Strings.postPrivateReply,
                                    Icons.Rounded.Lock,
                                    Audience.OnlyYou.tint,
                                    Audience.OnlyYou.onTint,
                                ),
                            ),
                        onSelect = { chosenAudience = it },
                    )
                }
                AudienceField(
                    value = if (audience == Audience.Friends) commentText else replyText,
                    onValueChange = {
                        if (audience == Audience.Friends) commentText = it else replyText = it
                    },
                    audience = audience,
                    placeholder =
                        if (audience == Audience.Friends) Strings.postAddComment
                        else Strings.postReplyTo(post.author.displayName),
                    onSend = {
                        val text =
                            (if (audience == Audience.Friends) commentText else replyText).trim()
                        if (text.isEmpty()) return@AudienceField
                        if (audience == Audience.Friends) {
                            commentText = ""
                            view.tap()
                            model.addComment(post.id, text)
                        } else {
                            replyText = ""
                            val picture =
                                post.photos[pager.currentPage.coerceIn(0, post.photos.lastIndex)]
                                    .picture
                            receipts += text
                            model.send(post.author.id, text, Quote(post.id, picture)) {
                                receipts -= text
                            }
                            view.success()
                            nav.say(
                                Strings.postSent(model.plainName(post.author)),
                                Ink.violet,
                                chat = post.author.id,
                            )
                        }
                    },
                    enabled = audience == Audience.OnlyYou || commentsLoad == Load.Ready,
                )
            }
        }
    }

    if (removing) {
        ConfirmDialog(
            Strings.postRemoveTitle,
            Strings.postRemoveBody,
            Strings.commonRemove,
            { removing = false },
            variant = ActionVariant.Critical,
            confirm = {
                model.removePost(post.id)
                nav.closePost()
                nav.say(Strings.postRemoved, Ink.dust)
            },
        )
    }

    if (reactionsComment != null) {
        CommentReactionsSheet(
            comment = reactionsComment,
            model = model,
            canRemoveAny = mine,
            onRemove = { actorID ->
                model.removeCommentReaction(post.id, reactionsComment.id, actorID)
            },
            onDismiss = { reactionsCommentID = null },
        )
    }

    if (pickingComment != null) {
        EmojiPickerSheet(
            onPick = { emoji -> model.reactToComment(post.id, pickingComment.id, emoji) },
            onDismiss = { pickingEmojiCommentID = null },
        )
    }
}

@OptIn(ExperimentalFoundationApi::class, ExperimentalLayoutApi::class)
@Composable
private fun CommentItem(
    comment: Comment,
    model: SpaceModel,
    isSending: Boolean,
    menuOpen: Boolean,
    includeMenuActions: Boolean,
    onOpenMenu: (includeActions: Boolean) -> Unit,
    onDismissMenu: () -> Unit,
    onReact: (String) -> Unit,
    onMore: () -> Unit,
    onShowReactions: () -> Unit,
    onDelete: () -> Unit,
) {
    val view = LocalView.current
    val density = LocalDensity.current
    val pillEmojiSize = with(density) { 16.dp.toSp() }
    val ownEmoji = comment.reactions.firstOrNull { it.mine }?.emoji
    val groups = remember(comment.reactions) { reactionGroups(comment.reactions) }
    val openMenu by rememberUpdatedState {
        view.hold()
        onOpenMenu(true)
    }
    val actions = buildList {
        if (includeMenuActions && comment.canDelete) {
            add(
                ReactionAction(
                    Strings.postCommentDelete,
                    Icons.Rounded.Delete,
                    critical = true,
                    onClick = onDelete,
                )
            )
        }
    }
    Box(Modifier.padding(horizontal = Gap.sm)) {
        Row(
            Modifier.fillMaxWidth()
                .clip(SpaceShape.md)
                .background(if (menuOpen) Ink.raised else Ink.canvas)
                .then(
                    if (isSending) Modifier
                    else
                        Modifier.pointerInput(comment.id) {
                            detectTapGestures(onLongPress = { openMenu() })
                        }
                )
                .padding(horizontal = Gap.md, vertical = Gap.sm),
            horizontalArrangement = Arrangement.spacedBy(Gap.md),
        ) {
            PersonFace(comment.author, 34.dp)
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(Gap.xs)) {
                Column(
                    Modifier.semantics(mergeDescendants = true) {
                        if (!isSending) {
                            customActions =
                                listOf(
                                    CustomAccessibilityAction(Strings.postCommentActions) {
                                        onOpenMenu(true)
                                        true
                                    }
                                )
                        }
                    }
                ) {
                    PersonName(comment.author, model, style = SpaceType.label)
                    Text(comment.text, style = SpaceType.prose)
                }
                if (groups.isNotEmpty()) {
                    FlowRow(
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        verticalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        groups.forEach { group ->
                            val description =
                                Strings.postCommentReactionCount(group.emoji, group.count)
                            val popScale = rememberReactionPopScale(group.count to group.mine)
                            Row(
                                Modifier.graphicsLayer {
                                        scaleX = popScale
                                        scaleY = popScale
                                    }
                                    .heightIn(min = 30.dp)
                                    .clip(CircleShape)
                                    .background(if (group.mine) Ink.leaf.wash else Ink.lifted)
                                    .border(
                                        1.dp,
                                        if (group.mine) Ink.leaf.edge else Ink.line,
                                        CircleShape,
                                    )
                                    .combinedClickable(
                                        enabled = !isSending,
                                        role = Role.Button,
                                        onClick = {
                                            view.tap()
                                            onReact(group.emoji)
                                        },
                                        onLongClickLabel = Strings.postCommentReactions,
                                        onLongClick = {
                                            view.hold()
                                            onShowReactions()
                                        },
                                    )
                                    .semantics {
                                        contentDescription = description
                                        selected = group.mine
                                    }
                                    .padding(horizontal = 10.dp, vertical = 4.dp),
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Text(group.emoji, fontSize = pillEmojiSize)
                                Text(
                                    group.count.toString(),
                                    style = SpaceType.small,
                                    color = if (group.mine) Ink.leaf else Ink.dust,
                                )
                            }
                        }
                    }
                }
            }
            if (!isSending) {
                Box(
                    Modifier.size(40.dp)
                        .clip(CircleShape)
                        .clickable(role = Role.Button) {
                            view.tap()
                            onOpenMenu(false)
                        }
                        .semantics { contentDescription = Strings.chatReact },
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(
                        SpaceIcons.AddReaction,
                        contentDescription = null,
                        Modifier.size(20.dp),
                        tint = Ink.faint,
                    )
                }
            }
        }
        if (!isSending) {
            ReactionMenu(
                open = menuOpen,
                ownEmoji = ownEmoji,
                placement = ReactionMenuPlacement.Below,
                onDismiss = onDismissMenu,
                onReact = onReact,
                onMore = onMore,
                leadOffset = 58.dp,
                actions = actions,
            )
        }
    }
}

@Composable
private fun CommentReactionsSheet(
    comment: Comment,
    model: SpaceModel,
    canRemoveAny: Boolean,
    onRemove: (String) -> Unit,
    onDismiss: () -> Unit,
) {
    val view = LocalView.current
    val items = remember(comment.reactions) { orderedReactions(comment.reactions) }
    ModalSheet(title = Strings.postCommentReactions, dismissed = onDismiss) { _ ->
        Column(verticalArrangement = Arrangement.spacedBy(Gap.md)) {
            items.forEach { reaction ->
                Row(
                    Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(Gap.md),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    PersonFace(reaction.actor, 36.dp)
                    PersonName(
                        reaction.actor,
                        model,
                        Modifier.weight(1f),
                        style = SpaceType.label,
                    )
                    if (reaction.mine || canRemoveAny) {
                        val removeLabel =
                            Strings.postCommentRemoveReaction(model.plainName(reaction.actor))
                        ActionButton(
                            Strings.commonRemove,
                            onClick = {
                                view.tap()
                                onRemove(reaction.actor.id)
                            },
                            modifier = Modifier.semantics { contentDescription = removeLabel },
                            variant = ActionVariant.Secondary,
                            size = ActionSize.Small,
                            density = ActionDensity.Compact,
                        )
                    }
                    Box(Modifier.width(32.dp), contentAlignment = Alignment.Center) {
                        Text(reaction.emoji, fontSize = 22.sp)
                    }
                }
            }
        }
    }
}
