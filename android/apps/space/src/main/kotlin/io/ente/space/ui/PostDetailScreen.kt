package io.ente.space.ui

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.rounded.Lock
import androidx.compose.material.icons.rounded.MoreVert
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.ente.components.ActionVariant
import io.ente.components.ConfirmDialog
import io.ente.components.IconAction
import io.ente.components.IconActionKind
import io.ente.space.Load
import io.ente.space.PostDraft
import io.ente.space.SpaceModel
import io.ente.space.Strings
import io.ente.space.aspect
import io.ente.space.bindings.Comment
import io.ente.space.bindings.Quote
import io.ente.space.displayName
import io.ente.space.isShowable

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
    val pager = rememberPagerState(initialPage = route.image) { post.photos.size }
    val list = rememberLazyListState()
    val doubleTap by rememberUpdatedState {
        if (!mine && !post.liked) model.toggleLike(post.id)
        if (!mine) view.heart()
    }

    LaunchedEffect(post.id) { model.loadComments(post.id) }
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

    Column(Modifier.fillMaxSize().screenSurface().statusBarsPadding()) {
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

        LazyColumn(
            modifier = Modifier.weight(1f).fillMaxWidth(),
            state = list,
            contentPadding = PaddingValues(bottom = Gap.xl),
        ) {
            item(key = "photo") {
                Box(
                    Modifier.padding(horizontal = Gap.md)
                        .fillMaxWidth()
                        .aspectRatio(
                            printAspect(photoAspect(post.photos.first().picture, post.aspect))
                        )
                        .clip(SpaceShape.xl)
                        .pointerInput(post.id) { detectTapGestures(onDoubleTap = { doubleTap() }) }
                ) {
                    HorizontalPager(state = pager, modifier = Modifier.fillMaxSize()) { page ->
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
                                    .clickable(role = Role.Button) { nav.openChat(post.author.id) }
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
                        Text(caption, Modifier.padding(top = Gap.md), style = SpaceType.proseLarge)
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
                        Modifier.padding(horizontal = SpaceMetrics.margin, vertical = Gap.md),
                        color = Ink.line,
                    )
                }
            }

            if (commentsLoad == Load.Failed || (comments.isEmpty() && commentsLoad != Load.Ready)) {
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
                        Modifier.padding(horizontal = SpaceMetrics.margin, vertical = Gap.sm),
                        style = SpaceType.prose,
                        color = Ink.dust,
                    )
                }
            }

            items(comments, key = { it.id }) { comment ->
                CommentItem(comment, model) { model.deleteComment(post.id, comment) }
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
                    val text = (if (audience == Audience.Friends) commentText else replyText).trim()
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
}

@Composable
private fun CommentItem(comment: Comment, model: SpaceModel, onDelete: () -> Unit) {
    val view = LocalView.current
    var menuOpen by remember { mutableStateOf(false) }
    val openMenu by rememberUpdatedState {
        view.hold()
        menuOpen = true
    }
    Box {
        Row(
            Modifier.fillMaxWidth()
                .then(
                    if (!comment.canDelete) Modifier
                    else
                        Modifier.pointerInput(comment.id) {
                            detectTapGestures(onLongPress = { openMenu() })
                        }
                )
                .padding(horizontal = SpaceMetrics.margin, vertical = Gap.sm),
            horizontalArrangement = Arrangement.spacedBy(Gap.md),
        ) {
            PersonFace(comment.author, 34.dp)
            Column(Modifier.weight(1f)) {
                PersonName(comment.author, model, style = SpaceType.label)
                Text(comment.text, style = SpaceType.prose)
            }
        }
        if (comment.canDelete) {
            RemoveMenu(
                menuOpen,
                Strings.postCommentDelete,
                onDismiss = { menuOpen = false },
                onRemove = onDelete,
            )
        }
    }
}
