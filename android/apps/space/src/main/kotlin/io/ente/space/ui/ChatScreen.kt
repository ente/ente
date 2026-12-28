package io.ente.space.ui

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.animateDpAsState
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
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.rounded.Favorite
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
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.Role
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
import io.ente.space.Load
import io.ente.space.R
import io.ente.space.SpaceModel
import io.ente.space.bindings.Message
import io.ente.space.bindings.Person
import io.ente.space.bindings.Quote
import io.ente.space.bindings.SpaceException
import io.ente.space.displayName
import kotlin.math.PI
import kotlin.math.sin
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
                stringResource(R.string.common_back),
                onLeave = nav::closeChat,
            )
            Text(
                stringResource(R.string.chat_gone),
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
    val haptics = LocalHaptics.current
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val scope = rememberCoroutineScope()
    val load = model.messagesLoad(friend.id)
    val messages = model.messages(friend.id)
    val (theirs, mine) = messages.partition { !it.mine }
    val news = theirs.lastOrNull()?.let(model::messageKey) to mine.count { it.loved }
    val place = nav.chat(friend.id)

    LaunchedEffect(friend.id) {
        lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            while (true) {
                model.loadMessages(friend.id)
                delay(RefreshEvery)
            }
        }
    }
    LaunchedEffect(friend.id, load, news) { if (load == Load.Ready) model.markRead(friend.id) }

    ChatBar(
        model,
        friend,
        onPoke = {
            model.poke(friend.id)
            nav.say(R.string.common_you_poked, Ink.violet, name = model.plainName(friend))
            haptics.success()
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
                R.string.chat_load_failed,
                { scope.launch { model.loadMessages(friend.id) } },
            )
        }
    }

    Column(
        Modifier.fillMaxWidth().padding(start = Gap.md, top = Gap.xs, end = Gap.md, bottom = Gap.sm)
    ) {
        AudienceTag(
            Audience.OnlyYou,
            stringResource(R.string.chat_private, model.plainName(friend)),
            Modifier.padding(start = Gap.xs, bottom = Gap.sm),
        )
        AudienceField(
            value = place.words,
            onValueChange = { place.words = it },
            audience = Audience.OnlyYou,
            placeholder = stringResource(R.string.common_message, friend.displayName),
            onSend = {
                val text = place.words
                model.send(friend.id, text, quote = null) {
                    place.words = givenBack(text, place.words)
                }
                place.words = ""
                haptics.tap()
            },
            enabled = load == Load.Ready,
        )
    }
}

@Composable
private fun Thread(model: SpaceModel, friend: Person, modifier: Modifier = Modifier) {
    val nav = LocalSpaceNav.current
    val haptics = LocalHaptics.current
    val messages = model.messages(friend.id)
    val list = nav.chat(friend.id).list
    val scope = rememberCoroutineScope()
    val seen = remember(friend.id) { messages.mapTo(HashSet()) { model.messageKey(it) } }
    val shown =
        remember(messages) {
            val older = messages.indexOfFirst { model.messageKey(it) in seen }
            if (older > 0) messages.take(older).mapTo(seen) { model.messageKey(it) }
            messages.asReversed()
        }
    val newest = shown.firstOrNull()
    val newestKey = newest?.let(model::messageKey)
    val earlier = model.earlierLoad(friend.id)
    var arrived by remember(friend.id) { mutableStateOf(newestKey) }

    LaunchedEffect(friend.id, newestKey) {
        if (newestKey == arrived) return@LaunchedEffect
        arrived = newestKey
        if (newest?.mine == true || list.firstVisibleItemIndex <= 1) list.animateScrollToItem(0)
    }

    fun open(quote: Quote, authorID: String, picture: String) {
        scope.launch {
            try {
                val post = model.findPost(authorID, quote.post)
                if (post == null) nav.say(R.string.common_post_gone, Ink.dust)
                else
                    nav.openQuoted(
                        post,
                        model,
                        post.photos.indexOfFirst { it.picture == picture }.coerceAtLeast(0),
                    )
            } catch (failure: SpaceException) {
                nav.say(
                    if (failure is SpaceException.Network) R.string.wall_offline
                    else R.string.common_error,
                    Ink.ember,
                )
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
            val key = model.messageKey(message)
            val older = shown.getOrNull(index + 1)
            val follows = older != null && older.mine == message.mine
            val fresh = remember(key) { seen.add(key) }
            val quote = message.quote
            val picture = quote?.picture
            ChatMessage(
                message,
                sender = friend.displayName,
                fresh = fresh,
                onHeart =
                    if (message.mine) null
                    else {
                        {
                            model.toggleHeart(friend.id, message.id)
                            haptics.tap()
                        }
                    },
                modifier = Modifier.animateItem().padding(top = if (follows) Gap.xs else Gap.lg),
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
                    if (messages.isEmpty()) {
                        Text(
                            stringResource(R.string.chat_say_hello),
                            Modifier.padding(top = Gap.lg),
                            style = SpaceType.label,
                            color = Ink.violet,
                        )
                    }
                }
            }
        } else {
            item(key = "earlier") {
                val page = model.earlierPage(friend.id)
                LaunchedEffect(page) { if (page != null) model.loadEarlier(friend.id) }
                LoadNote(
                    earlier,
                    R.string.chat_load_failed,
                    { scope.launch { model.loadEarlier(friend.id) } },
                )
            }
        }
    }
}

@Composable
private fun ChatBar(model: SpaceModel, friend: Person, onPoke: () -> Unit, onRemove: () -> Unit) {
    val nav = LocalSpaceNav.current
    val scope = rememberCoroutineScope()
    val wave = remember { Animatable(0f) }
    val pokeLabel = stringResource(R.string.chat_poke, friend.displayName)
    var menuOpen by remember { mutableStateOf(false) }
    var removing by remember { mutableStateOf(false) }
    TopBar(
        Icons.AutoMirrored.Rounded.ArrowBack,
        stringResource(R.string.common_back),
        onLeave = nav::closeChat,
        middle = {
            PersonFace(friend, 40.dp, Modifier.padding(horizontal = Gap.xs))
            PersonName(friend, model, Modifier.weight(1f))
        },
    ) {
        Box(
            Modifier.size(48.dp)
                .clip(CircleShape)
                .background(Ink.lifted)
                .clickable(
                    role = Role.Button,
                    onClickLabel = stringResource(R.string.common_poke),
                ) {
                    onPoke()
                    scope.launch {
                        wave.snapTo(0f)
                        wave.animateTo(1f, tween(520))
                    }
                }
                .semantics { contentDescription = pokeLabel },
            contentAlignment = Alignment.Center,
        ) {
            Text(
                "👋",
                modifier =
                    Modifier.clearAndSetSemantics {}
                        .graphicsLayer {
                            val swing = wave.value
                            rotationZ = sin(swing * 3f * PI.toFloat()) * 22f * (1f - swing)
                        },
                fontSize = 22.sp,
            )
        }
        Box {
            SpaceIconButton(
                Icons.Rounded.MoreVert,
                stringResource(R.string.post_more),
                { menuOpen = true },
            )
            RemoveMenu(
                menuOpen,
                stringResource(R.string.chat_remove),
                onDismiss = { menuOpen = false },
                onRemove = { removing = true },
            )
        }
    }
    if (removing) {
        ConfirmDialog(
            stringResource(R.string.chat_remove_title, model.plainName(friend)),
            stringResource(R.string.chat_remove_body),
            stringResource(R.string.common_remove),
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
    fresh: Boolean,
    onHeart: (() -> Unit)?,
    modifier: Modifier = Modifier,
    quote: @Composable () -> Unit,
) {
    val arrive = remember { Animatable(if (fresh) 0f else 1f) }
    val hearted = message.loved
    val heart by rememberUpdatedState(onHeart)
    val pop by animateFloatAsState(if (hearted) 1f else 0f, label = "heart")
    val room by animateDpAsState(if (hearted) Gap.md else 0.dp, label = "heartRoom")
    val heartLabel =
        stringResource(if (hearted) R.string.chat_remove_heart else R.string.chat_heart)
    LaunchedEffect(Unit) { if (fresh) arrive.animateTo(1f) }

    Column(
        modifier.fillMaxWidth().padding(bottom = room).graphicsLayer {
            val landed = arrive.value
            alpha = landed.coerceIn(0f, 1f)
            scaleX = 0.72f + 0.28f * landed
            scaleY = 0.72f + 0.28f * landed
            transformOrigin = TransformOrigin(if (message.mine) 1f else 0f, 1f)
        },
        horizontalAlignment = if (message.mine) Alignment.End else Alignment.Start,
    ) {
        quote()
        Box(contentAlignment = if (message.mine) Alignment.BottomStart else Alignment.BottomEnd) {
            val said =
                if (message.mine) stringResource(R.string.friends_you_said, message.text)
                else stringResource(R.string.chat_said, sender, message.text)
            Text(
                message.text,
                modifier =
                    Modifier.semantics { contentDescription = said }
                        .widthIn(max = 296.dp)
                        .clip(SpaceShape.lg)
                        .background(if (message.mine) Ink.violet.edge else Ink.lifted)
                        .then(
                            if (onHeart == null) Modifier
                            else
                                Modifier.pointerInput(Unit) {
                                        detectTapGestures(onDoubleTap = { heart?.invoke() })
                                    }
                                    .semantics {
                                        customActions =
                                            listOf(
                                                CustomAccessibilityAction(heartLabel) {
                                                    onHeart()
                                                    true
                                                }
                                            )
                                    }
                        )
                        .padding(horizontal = Gap.lg, vertical = Gap.sm),
                style = SpaceType.prose,
            )
            Icon(
                Icons.Rounded.Favorite,
                contentDescription = if (hearted) stringResource(R.string.chat_hearted) else null,
                modifier =
                    Modifier.offset(x = if (message.mine) (-8).dp else 8.dp, y = 9.dp)
                        .size(22.dp)
                        .graphicsLayer {
                            scaleX = pop.coerceAtLeast(0f)
                            scaleY = pop.coerceAtLeast(0f)
                            alpha = pop.coerceIn(0f, 1f)
                        }
                        .clip(CircleShape)
                        .background(Ink.canvas)
                        .padding(Gap.xs),
                tint = Ink.ember,
            )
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
            .clickable(onClickLabel = stringResource(R.string.common_open_post), onClick = onOpen),
        description = stringResource(R.string.common_quoted_photo),
        onGone = { gone = true },
    )
}

@Composable
private fun QuoteGone() {
    Text(
        stringResource(R.string.wall_gone),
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
