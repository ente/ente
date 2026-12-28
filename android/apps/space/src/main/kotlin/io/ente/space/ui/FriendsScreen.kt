package io.ente.space.ui

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.LinearOutSlowInEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.waitForUpOrCancellation
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.rounded.Check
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
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathMeasure
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.addOutline
import androidx.compose.ui.graphics.drawOutline
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.ente.space.R
import io.ente.space.SpaceModel
import io.ente.space.SpacePerson
import io.ente.space.SpacePost
import kotlin.math.PI
import kotlin.math.sin
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

private const val HoldDelay = 160L
private const val HoldFill = 480
private val PokeRipple = tween<Float>(760, easing = LinearOutSlowInEasing)
private val PokeGlyph = 26.sp

@Composable
fun FriendsScreen(model: SpaceModel) {
    val nav = LocalSpaceNav.current
    val haptics = LocalHaptics.current
    val scope = rememberCoroutineScope()
    var joined by remember { mutableStateOf(emptyList<String>()) }
    var fresh by remember { mutableStateOf(emptySet<String>()) }
    val friends =
        remember(model.friends, model.unreadIDs, joined) {
            model.friends.sortedWith(
                compareByDescending<SpacePerson> { it.id in joined }
                    .thenByDescending { it.id in model.unreadIDs }
            )
        }
    val waiting = friends.count { it.id in model.unreadIDs }
    val top = WindowInsets.statusBars.asPaddingValues().calculateTopPadding()
    val bottom = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()
    val poke: (SpacePerson) -> Unit = { who ->
        model.poke(who.id)
        nav.say(R.string.common_you_poked, Ink.violet, chat = who.id, model.plainName(who))
        scope.launch {
            delay(110)
            haptics.success()
        }
    }

    LaunchedEffect(fresh) {
        if (fresh.isNotEmpty()) {
            delay(2800)
            fresh = emptySet()
        }
    }

    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        state = nav.friendsList,
        contentPadding =
            PaddingValues(top = top + Gap.sm, bottom = bottom + SpaceMetrics.barClearance),
    ) {
        item(key = "title") {
            FriendsTitle(
                friends.size,
                waiting,
                onAdd = { nav.addingFriend = true },
                modifier = Modifier.animateItem(),
            )
        }

        items(model.requests, key = { "person-${it.id}" }) { person ->
            RequestCard(
                person,
                onAccept = {
                    haptics.success()
                    joined = joined + person.id
                    fresh = fresh + person.id
                    model.accept(person.id)
                },
                onDecline = { model.decline(person.id) },
                modifier = Modifier.animateItem(placementSpec = SpaceMotion.lively()),
            )
        }

        if (friends.isEmpty()) {
            item(key = "empty") {
                NoFriends(onAdd = { nav.addingFriend = true }, modifier = Modifier.animateItem())
            }
        }

        items(friends, key = { "person-${it.id}" }) { person ->
            FriendRow(
                model,
                person,
                welcomed = person.id in fresh,
                onPoke = { poke(person) },
                modifier = Modifier.animateItem(placementSpec = SpaceMotion.lively()),
            )
        }

        if (model.sent.isNotEmpty()) {
            item(key = "sent") {
                Text(
                    stringResource(R.string.friends_sent),
                    modifier =
                        Modifier.animateItem()
                            .padding(horizontal = SpaceMetrics.margin)
                            .padding(top = Gap.xl, bottom = Gap.xs)
                            .semantics { heading() },
                    style = SpaceType.label,
                    color = Ink.dust,
                )
            }
        }

        items(model.sent, key = { "person-${it.id}" }) { person ->
            SentRow(
                person,
                onCancel = { model.cancelRequest(person.id) },
                modifier = Modifier.animateItem(placementSpec = SpaceMotion.lively()),
            )
        }

        item(key = "widget") { WidgetCard(model, Modifier.animateItem()) }

        if (friends.isNotEmpty()) {
            item(key = "hint") { PokeHint(Modifier.animateItem()) }
        }
    }
}

@Composable
private fun FriendsTitle(
    count: Int,
    waiting: Int,
    onAdd: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val people = pluralStringResource(R.plurals.friends_count, count, count)
    val news = pluralStringResource(R.plurals.friends_waiting, waiting, waiting)
    val summary =
        when {
            count == 0 -> stringResource(R.string.friends_none_yet)
            waiting == 0 -> people
            else -> stringResource(R.string.friends_summary, people, news)
        }
    LargeTitle(
        stringResource(R.string.friends_title),
        summary,
        modifier.padding(horizontal = SpaceMetrics.margin).padding(bottom = Gap.md),
    ) {
        SpaceIconButton(SpaceIcons.AddPerson, stringResource(R.string.add_friend), onAdd)
    }
}

@Composable
private fun RequestCard(
    person: SpacePerson,
    onAccept: () -> Unit,
    onDecline: () -> Unit,
    modifier: Modifier = Modifier,
) {
    Column(
        modifier
            .padding(horizontal = SpaceMetrics.margin, vertical = Gap.sm)
            .fillMaxWidth()
            .clip(SpaceShape.xl)
            .background(Ink.raised)
            .padding(Gap.lg)
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            LetterFace(person.username, 60.dp)
            Column(Modifier.padding(start = Gap.md)) {
                Text(
                    stringResource(R.string.friends_request),
                    style = SpaceType.small,
                    color = Ink.dust,
                )
                Text(
                    "@${person.username}",
                    style = SpaceType.title,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
        Text(
            stringResource(R.string.friends_request_hint),
            modifier = Modifier.padding(top = Gap.lg),
            style = SpaceType.label,
            color = Ink.dust,
        )
        Row(
            Modifier.padding(top = Gap.lg),
            horizontalArrangement = Arrangement.spacedBy(Gap.md),
        ) {
            SpaceButton(
                stringResource(R.string.friends_decline),
                onDecline,
                Modifier.weight(1f),
                container = Ink.lifted,
                ink = Ink.paper,
            )
            SpaceButton(
                stringResource(R.string.friends_accept),
                onAccept,
                Modifier.weight(1f),
                container = Ink.leaf,
                icon = Icons.Rounded.Check,
            )
        }
    }
}

@Composable
private fun SentRow(person: SpacePerson, onCancel: () -> Unit, modifier: Modifier = Modifier) {
    Row(
        modifier.fillMaxWidth().padding(horizontal = SpaceMetrics.margin, vertical = Gap.sm),
        horizontalArrangement = Arrangement.spacedBy(Gap.md),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        LetterFace(person.username, 48.dp)
        Text(
            "@${person.username}",
            modifier = Modifier.weight(1f),
            style = SpaceType.name,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
        TextAction(stringResource(R.string.friends_cancel), onCancel, tint = Ink.dust)
    }
}

@Composable
private fun WidgetCard(model: SpaceModel, modifier: Modifier = Modifier) {
    val nav = LocalSpaceNav.current
    val chosen = model.friends.filter { it.id in model.widgetIDs }
    Row(
        modifier
            .padding(horizontal = SpaceMetrics.margin, vertical = Gap.sm)
            .fillMaxWidth()
            .clip(SpaceShape.xl)
            .background(Ink.raised)
            .clickable(onClickLabel = stringResource(R.string.friends_widget_choose)) {
                nav.openWidgetStudio()
            }
            .padding(Gap.lg),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(
            Modifier.size(44.dp).clip(SpaceShape.sm).background(Ink.lifted),
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                SpaceIcons.Widgets,
                contentDescription = null,
                modifier = Modifier.size(22.dp),
                tint = Ink.leaf,
            )
        }
        Column(Modifier.weight(1f).padding(horizontal = Gap.md)) {
            Text(stringResource(R.string.friends_widget), style = SpaceType.name)
            Text(
                if (chosen.isEmpty()) stringResource(R.string.friends_widget_nobody)
                else chosen.joinToString(", ") { model.plainName(it) },
                style = SpaceType.small,
                color = Ink.dust,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
        Row(horizontalArrangement = Arrangement.spacedBy(-Gap.sm)) {
            chosen.take(3).forEach { PersonFace(it, 32.dp) }
        }
        Icon(
            Icons.AutoMirrored.Rounded.KeyboardArrowRight,
            contentDescription = null,
            modifier = Modifier.padding(start = Gap.xs).size(20.dp),
            tint = Ink.dust,
        )
    }
}

@Composable
private fun FriendRow(
    model: SpaceModel,
    person: SpacePerson,
    welcomed: Boolean,
    onPoke: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val nav = LocalSpaceNav.current
    val unread = person.id in model.unreadIDs
    val last = model.latestMessage(person.id)
    val latest =
        model.posts.firstOrNull {
            it.author.id == person.id && !it.unavailable && it.images.isNotEmpty()
        }
    val line =
        when {
            welcomed -> stringResource(R.string.friends_welcome)
            last == null && unread -> stringResource(R.string.friends_new_activity)
            last == null -> stringResource(R.string.friends_say_hello)
            last.loved ->
                stringResource(
                    if (last.author.id == model.me.id) R.string.friends_loved
                    else R.string.friends_you_loved,
                    last.text,
                )
            last.author.id == model.me.id -> stringResource(R.string.friends_you_said, last.text)
            else -> last.text
        }
    val ring =
        when {
            welcomed -> Ink.leaf
            unread -> Ink.violet
            else -> null
        }
    val pokeLabel = stringResource(R.string.common_poke)
    Row(
        modifier
            .fillMaxWidth()
            .clickable(onClickLabel = stringResource(R.string.friends_open_chat)) {
                nav.openChat(person.id)
            }
            .semantics {
                customActions =
                    listOf(
                        CustomAccessibilityAction(pokeLabel) {
                            onPoke()
                            true
                        }
                    )
            }
            .padding(start = Gap.sm, top = Gap.hair, end = SpaceMetrics.margin, bottom = Gap.hair),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        PokeFace(person, ring, onOpen = { nav.openChat(person.id) }, onPoke = onPoke)
        Column(Modifier.weight(1f).padding(start = Gap.xs, end = Gap.md)) {
            Row(
                horizontalArrangement = Arrangement.spacedBy(Gap.sm),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                PersonName(person, model, Modifier.weight(1f, fill = false))
                if (unread) {
                    val new = stringResource(R.string.friends_unread)
                    Box(
                        Modifier.size(9.dp).clip(CircleShape).background(Ink.violet).semantics {
                            contentDescription = new
                        }
                    )
                }
            }
            Text(
                line,
                modifier = Modifier.padding(top = Gap.hair),
                style = SpaceType.whisper,
                color =
                    when {
                        welcomed -> Ink.leaf
                        unread -> Ink.paper
                        else -> Ink.dust
                    },
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
        if (latest != null) {
            LatestPhoto(latest, model.plainName(person)) { nav.openPost(latest.id, model) }
        }
    }
}

@Composable
private fun PokeFace(
    person: SpacePerson,
    ring: Color?,
    onOpen: () -> Unit,
    onPoke: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val haptics = LocalHaptics.current
    val scope = rememberCoroutineScope()
    val open by rememberUpdatedState(onOpen)
    val poke by rememberUpdatedState(onPoke)
    val fill = remember { Animatable(0f) }
    val bounce = remember { Animatable(1f) }
    val ripple = remember { Animatable(1f) }
    var holding by remember { mutableStateOf(false) }
    var poked by remember { mutableStateOf(false) }

    LaunchedEffect(holding) {
        if (!holding) {
            fill.animateTo(0f, SpaceMotion.settle())
            return@LaunchedEffect
        }
        delay(HoldDelay)
        // The clock decides, as animations can be switched off.
        launch { fill.animateTo(1f, tween(HoldFill, easing = LinearEasing)) }
        repeat(3) {
            haptics.tick()
            delay(HoldFill / 3L)
        }
        poked = true
        haptics.hold()
        poke()
        fill.snapTo(0f)
        bounce.snapTo(0.86f)
        scope.launch { bounce.animateTo(1f, SpaceMotion.lively()) }
        scope.launch {
            ripple.snapTo(0f)
            ripple.animateTo(1f, PokeRipple)
        }
    }

    Box(
        modifier
            .size(88.dp)
            .pointerInput(person.id) {
                awaitEachGesture {
                    awaitFirstDown().consume()
                    poked = false
                    holding = true
                    val up = waitForUpOrCancellation()
                    holding = false
                    if (up != null) {
                        up.consume()
                        if (!poked) open()
                    }
                }
            }
            .drawBehind {
                val outline = CircleShape.createOutline(size, layoutDirection, this)
                val spread = ripple.value
                if (spread < 1f) {
                    repeat(2) { index ->
                        val start = index * 0.22f
                        val t = ((spread - start) / (1f - start)).coerceIn(0f, 1f)
                        if (t > 0f) {
                            scale(1f + 0.7f * t) {
                                drawOutline(
                                    outline,
                                    Ink.violet,
                                    alpha = (1f - t) * 0.8f,
                                    style = Stroke(2.5.dp.toPx()),
                                )
                            }
                        }
                    }
                }
                val held = fill.value
                if (held > 0f) {
                    val whole = Path().apply { addOutline(outline) }
                    val measure = PathMeasure()
                    measure.setPath(whole, true)
                    val part = Path()
                    measure.getSegment(0f, measure.length * held, part, true)
                    drawPath(
                        part,
                        Ink.violet,
                        style = Stroke(3.5.dp.toPx(), cap = StrokeCap.Round),
                    )
                }
            },
        contentAlignment = Alignment.Center,
    ) {
        PersonFace(
            person,
            68.dp,
            Modifier.graphicsLayer {
                val squeeze = (1f - 0.14f * fill.value) * bounce.value
                scaleX = squeeze
                scaleY = squeeze
            },
            ring = ring,
        )
        Text(
            "👋",
            modifier =
                Modifier.align(Alignment.TopEnd)
                    .clearAndSetSemantics {}
                    .graphicsLayer {
                        val rise = ripple.value
                        alpha = ((1f - rise) * 2.4f).coerceIn(0f, 1f)
                        translationY = -26.dp.toPx() * rise
                        rotationZ = sin(rise * 4f * PI.toFloat()) * 16f
                    },
            fontSize = PokeGlyph,
        )
    }
}

@Composable
private fun LatestPhoto(post: SpacePost, name: String, onOpen: () -> Unit) {
    Box {
        SpacePhoto(
            post.images.first(),
            Modifier.size(56.dp)
                .clip(SpaceShape.md)
                .clickable(
                    onClickLabel = stringResource(R.string.common_open_post),
                    onClick = onOpen,
                ),
            description = stringResource(R.string.friends_latest_photo, name),
        )
        if (post.isNew) {
            Box(
                Modifier.align(Alignment.TopEnd)
                    .offset(x = 3.dp, y = (-3).dp)
                    .size(13.dp)
                    .clip(CircleShape)
                    .background(Ink.canvas)
                    .padding(Gap.hair)
                    .clip(CircleShape)
                    .background(Ink.accent)
            )
        }
    }
}

@Composable
private fun NoFriends(onAdd: () -> Unit, modifier: Modifier = Modifier) {
    Column(
        modifier.fillMaxWidth().padding(Gap.xxl),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Squiggle(Modifier.size(84.dp, 12.dp))
        Text(
            stringResource(R.string.friends_empty),
            modifier = Modifier.padding(top = Gap.xl),
            style = SpaceType.title,
        )
        Text(
            stringResource(R.string.friends_empty_hint),
            modifier = Modifier.padding(top = Gap.sm),
            style = SpaceType.prose,
            color = Ink.dust,
            textAlign = TextAlign.Center,
        )
        SpaceButton(
            stringResource(R.string.add_friend),
            onAdd,
            Modifier.padding(top = Gap.xl),
            icon = SpaceIcons.AddPerson,
        )
    }
}

@Composable
private fun PokeHint(modifier: Modifier = Modifier) {
    Column(
        modifier.fillMaxWidth().padding(top = Gap.xl),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Squiggle(Modifier.size(64.dp, 10.dp), color = Ink.faint)
        Text(
            stringResource(R.string.friends_poke_hint),
            modifier = Modifier.padding(top = Gap.md),
            style = SpaceType.small,
            color = Ink.dust,
        )
    }
}
