package io.ente.space.ui

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.rounded.MoreVert
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import io.ente.components.ActionVariant
import io.ente.components.ConfirmDialog
import io.ente.components.IconAction
import io.ente.components.IconActionKind
import io.ente.space.Load
import io.ente.space.SpaceModel
import io.ente.space.Strings
import io.ente.space.bindings.Message
import io.ente.space.bindings.Person
import io.ente.space.bindings.Quote
import io.ente.space.bindings.SpaceException
import io.ente.space.displayName
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

private const val RefreshEvery = 10_000L

@Composable
fun ChatScreen(model: SpaceModel, friendId: String) {
    val nav = LocalSpaceNav.current
    var friend by remember { mutableStateOf(model.friend(friendId)) }
    if (nav.chatFriendId == friendId) friend = model.friend(friendId)
    val shown = friend
    Column(
        Modifier.fillMaxSize()
            .screenSurface()
            .statusBarsPadding()
            .navigationBarsPadding()
            .imePadding()
    ) {
        if (shown == null) {
            TopBar(
                Icons.AutoMirrored.Rounded.ArrowBack,
                Strings.commonBack,
                onLeave = nav::closeChat,
            )
            Text(
                Strings.chatGone,
                modifier = Modifier.padding(SpaceMetrics.margin),
                style = SpaceType.prose,
                color = Ink.dust,
            )
        } else {
            Conversation(model, shown)
        }
    }
}

@Composable
private fun ColumnScope.Conversation(model: SpaceModel, friend: Person) {
    val nav = LocalSpaceNav.current
    val view = LocalView.current
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val scope = rememberCoroutineScope()
    val load = model.messagesLoad(friend.id)
    val messages = model.messages(friend.id)
    val (theirs, mine) = messages.partition { !it.mine }
    val news =
        theirs.lastOrNull()?.let(model::messageKey) to
            mine.mapNotNull { message -> message.reaction?.let { "${message.id}:$it" } }
    val place = nav.chat(friend.id)
    var synced by remember(friend.id) { mutableStateOf(false) }

    LaunchedEffect(friend.id) {
        lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            synced = false
            try {
                while (true) {
                    if (model.loadMessages(friend.id)) synced = true
                    delay(RefreshEvery)
                }
            } finally {
                synced = false
                model.cancelReceiptCheck(friend.id)
            }
        }
    }
    LaunchedEffect(friend.id, synced, news) { if (synced) model.markRead(friend.id) }

    ChatBar(
        model,
        friend,
        onPoke = {
            model.poke(friend.id)
            nav.say(Strings.commonYouPoked(model.plainName(friend)), Ink.violet)
            view.success()
        },
        onRemove = {
            model.unfriend(friend.id)
            place.words = ""
            nav.closeChat()
            nav.closePost()
            nav.tab = SpaceTab.Friends
        },
    )

    if (load == Load.Ready) {
        Thread(model, friend, Modifier.weight(1f))
    } else {
        Box(Modifier.weight(1f).fillMaxWidth(), contentAlignment = Alignment.Center) {
            LoadNote(
                load,
                Strings.chatLoadFailed,
                onRetry = { scope.launch { model.loadMessages(friend.id) } },
            )
        }
    }

    AudienceField(
        value = place.words,
        onValueChange = { place.words = it },
        audience = Audience.OnlyYou,
        placeholder = Strings.commonMessage(friend.displayName),
        onSend = {
            val text = place.words
            model.send(friend.id, text, quote = null) { place.words = givenBack(text, place.words) }
            place.words = ""
            view.tap()
        },
        modifier = Modifier.padding(start = Gap.md, top = Gap.xs, end = Gap.md, bottom = Gap.sm),
        enabled = load == Load.Ready,
    )
}

@Composable
private fun Thread(model: SpaceModel, friend: Person, modifier: Modifier = Modifier) {
    val nav = LocalSpaceNav.current
    val view = LocalView.current
    val messages = model.messages(friend.id)
    val list = nav.chat(friend.id).list
    val scope = rememberCoroutineScope()
    val shown = remember(messages) { messages.asReversed() }
    val newest = shown.firstOrNull()
    val newestKey = newest?.let(model::messageKey)
    val earlier = model.earlierLoad(friend.id)
    var arrived by remember(friend.id) { mutableStateOf(newestKey) }
    var pickingEmojiMessageID by remember(friend.id) { mutableStateOf<String?>(null) }
    val pickingMessage = pickingEmojiMessageID?.let { id ->
        messages.firstOrNull { it.id == id && !it.mine }
    }

    LaunchedEffect(pickingMessage) { if (pickingMessage == null) pickingEmojiMessageID = null }

    LaunchedEffect(friend.id, newestKey) {
        if (newestKey == arrived) return@LaunchedEffect
        arrived = newestKey
        if (newest?.mine == true || list.firstVisibleItemIndex <= 1) list.animateScrollToItem(0)
    }

    fun open(quote: Quote, authorID: String, picture: String) {
        scope.launch {
            try {
                val post = model.findPost(authorID, quote.post)
                if (post == null) nav.say(Strings.commonPostGone, Ink.dust)
                else
                    nav.openQuoted(
                        post,
                        model,
                        post.photos.indexOfFirst { it.picture == picture }.coerceAtLeast(0),
                    )
            } catch (_: SpaceException.Network) {
                nav.say(Strings.wallOffline, Ink.ember)
            } catch (_: SpaceException) {
                nav.say(Strings.commonError, Ink.ember)
            }
        }
    }

    LazyColumn(
        modifier = modifier.fillMaxWidth(),
        state = list,
        contentPadding = PaddingValues(Gap.md),
        reverseLayout = true,
    ) {
        itemsIndexed(shown, key = { _, message -> model.messageKey(message) }) { index, message ->
            val older = shown.getOrNull(index + 1)
            val follows = older != null && older.mine == message.mine
            val quote = message.quote
            val picture = quote?.picture
            ChatMessage(
                message,
                sender = friend.displayName,
                onDoubleTap =
                    if (message.mine) null
                    else {
                        {
                            model.toggleHeart(friend.id, message.id)
                            if (message.reaction == null) view.heart() else view.tap()
                        }
                    },
                onReact =
                    if (message.mine) null
                    else {
                        { emoji -> model.reactToMessage(friend.id, message.id, emoji) }
                    },
                onMore = if (message.mine) null else ({ pickingEmojiMessageID = message.id }),
                modifier = Modifier.padding(top = if (follows) Gap.xs else Gap.lg),
            ) {
                when {
                    quote == null -> {}
                    picture == null -> QuoteGone()
                    else ->
                        QuotePrint(picture) {
                            open(quote, if (message.mine) friend.id else model.me.id, picture)
                        }
                }
            }
        }
        if (earlier == null) {
            item(key = "intro") {
                Column(
                    Modifier.fillMaxWidth().padding(Gap.xl),
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    PersonFace(friend, 88.dp)
                    Text(
                        friend.displayName,
                        Modifier.padding(top = Gap.md),
                        style = SpaceType.title,
                    )
                    Text("@${friend.username}", style = SpaceType.label, color = Ink.dust)
                }
            }
        } else {
            item(key = "earlier") {
                val page = model.earlierPage(friend.id)
                LaunchedEffect(page) { if (page != null) model.loadEarlier(friend.id) }
                LoadNote(
                    earlier,
                    Strings.chatLoadFailed,
                    onRetry = { scope.launch { model.loadEarlier(friend.id) } },
                )
            }
        }
    }

    if (pickingMessage != null) {
        EmojiPickerSheet(
            onPick = { emoji -> model.reactToMessage(friend.id, pickingMessage.id, emoji) },
            onDismiss = { pickingEmojiMessageID = null },
        )
    }
}

@Composable
private fun ChatBar(model: SpaceModel, friend: Person, onPoke: () -> Unit, onRemove: () -> Unit) {
    val nav = LocalSpaceNav.current
    val pokeLabel = Strings.chatPoke(friend.displayName)
    var menuOpen by remember { mutableStateOf(false) }
    var removing by remember { mutableStateOf(false) }
    TopBar(
        Icons.AutoMirrored.Rounded.ArrowBack,
        Strings.commonBack,
        onLeave = nav::closeChat,
        middle = {
            PersonFace(friend, 40.dp, Modifier.padding(horizontal = Gap.xs))
            PersonName(friend, model, Modifier.weight(1f))
        },
    ) {
        IconAction(
            onPoke,
            kind = IconActionKind.Circular,
            modifier = Modifier.semantics { contentDescription = pokeLabel },
        ) {
            Text("👋", modifier = Modifier.clearAndSetSemantics {}, fontSize = 20.sp)
        }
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
                Strings.chatRemove,
                onDismiss = { menuOpen = false },
                onRemove = { removing = true },
            )
        }
    }
    if (removing) {
        ConfirmDialog(
            Strings.chatRemoveTitle(model.plainName(friend)),
            Strings.chatRemoveBody,
            Strings.commonRemove,
            { removing = false },
            variant = ActionVariant.Critical,
            confirm = onRemove,
        )
    }
}

@Composable
private fun ChatMessage(
    message: Message,
    sender: String,
    onDoubleTap: (() -> Unit)?,
    onReact: ((String) -> Unit)?,
    onMore: (() -> Unit)?,
    modifier: Modifier = Modifier,
    quote: @Composable () -> Unit,
) {
    val view = LocalView.current
    val reaction = message.reaction
    val reacted = reaction != null
    val doubleTap by rememberUpdatedState(onDoubleTap)
    var menuOpen by remember { mutableStateOf(false) }
    val openMenu by rememberUpdatedState {
        view.hold()
        menuOpen = true
    }
    val bubbleScale by
        animateFloatAsState(if (menuOpen) 1.03f else 1f, tween(160), label = "bubble")
    val quickLabel =
        if (reaction == null) Strings.chatHeart else Strings.postCommentRemoveOwnReaction(reaction)
    val said =
        if (message.mine) Strings.friendsYouSaid(message.text)
        else Strings.chatSaid(sender, message.text)

    Column(
        modifier.fillMaxWidth().padding(bottom = if (reacted) Gap.md else 0.dp),
        horizontalAlignment = if (message.mine) Alignment.End else Alignment.Start,
    ) {
        quote()
        Box(
            Modifier.graphicsLayer {
                scaleX = bubbleScale
                scaleY = bubbleScale
            },
            contentAlignment = if (message.mine) Alignment.BottomStart else Alignment.BottomEnd,
        ) {
            Text(
                message.text,
                modifier =
                    Modifier.semantics { contentDescription = said }
                        .widthIn(max = 296.dp)
                        .clip(SpaceShape.lg)
                        .background(if (message.mine) Ink.violet.edge else Ink.lifted)
                        .then(
                            if (onReact == null) Modifier
                            else
                                Modifier.pointerInput(message.id) {
                                        detectTapGestures(
                                            onDoubleTap = { doubleTap?.invoke() },
                                            onLongPress = { openMenu() },
                                        )
                                    }
                                    .semantics {
                                        customActions =
                                            listOf(
                                                CustomAccessibilityAction(quickLabel) {
                                                    doubleTap?.invoke()
                                                    true
                                                },
                                                CustomAccessibilityAction(Strings.chatReact) {
                                                    menuOpen = true
                                                    true
                                                },
                                            )
                                    }
                        )
                        .padding(horizontal = Gap.lg, vertical = Gap.sm),
                style = SpaceType.prose,
            )
            if (onReact != null) {
                ReactionMenu(
                    open = menuOpen,
                    ownEmoji = reaction,
                    placement = ReactionMenuPlacement.Above,
                    onDismiss = { menuOpen = false },
                    onReact = onReact,
                    onMore = { onMore?.invoke() },
                )
            }
            if (reaction != null) {
                val badgeOffsetX = if (message.mine) (-8).dp else 16.dp
                val badgeOffsetY = if (onReact != null) 18.dp else 10.dp
                ChatReactionBadge(
                    reaction = reaction,
                    onTap = if (onReact != null) ({ menuOpen = true }) else null,
                    modifier = Modifier.offset(x = badgeOffsetX, y = badgeOffsetY),
                )
            }
        }
    }
}

@Composable
private fun QuotePrint(image: String, onOpen: () -> Unit) {
    var gone by remember(image) { mutableStateOf(false) }
    if (gone) return QuoteGone()
    val aspect = printAspect(photoAspect(image))
    SpacePhoto(
        image,
        Modifier.padding(bottom = Gap.xs)
            .width(if (aspect < 1f) 168.dp else 216.dp)
            .aspectRatio(aspect)
            .clip(SpaceShape.lg)
            .clickable(onClickLabel = Strings.commonOpenPost, onClick = onOpen),
        description = Strings.commonQuotedPhoto,
        onGone = { gone = true },
    )
}

@Composable
private fun QuoteGone() {
    Text(
        Strings.wallGone,
        modifier =
            Modifier.padding(bottom = Gap.xs)
                .clip(SpaceShape.lg)
                .background(Ink.raised)
                .border(1.dp, Ink.line, SpaceShape.lg)
                .padding(Gap.lg),
        style = SpaceType.label,
        color = Ink.dust,
    )
}
