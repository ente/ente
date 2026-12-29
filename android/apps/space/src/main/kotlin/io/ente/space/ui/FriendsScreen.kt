package io.ente.space.ui

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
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
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.ente.components.ActionButton
import io.ente.components.ActionDensity
import io.ente.components.ActionSize
import io.ente.components.ActionVariant
import io.ente.components.IconAction
import io.ente.components.IconActionKind
import io.ente.space.R
import io.ente.space.SpaceModel
import io.ente.space.bindings.Friend
import io.ente.space.bindings.FriendRequest
import io.ente.space.isShowable
import kotlinx.coroutines.delay

@Composable
fun FriendsScreen(model: SpaceModel) {
    val nav = LocalSpaceNav.current
    val view = LocalView.current
    var joined by remember { mutableStateOf(emptySet<String>()) }
    var fresh by remember { mutableStateOf(emptySet<String>()) }
    val friends =
        remember(model.friends, joined) {
            model.friends.sortedWith(
                compareByDescending<Friend> { it.person.id in joined }
                    .thenByDescending { it.unread }
            )
        }
    val waiting = friends.count { it.unread }
    val top = WindowInsets.statusBars.asPaddingValues().calculateTopPadding()
    val bottom = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()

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
            val people = pluralStringResource(R.plurals.friends_count, friends.size, friends.size)
            val news = pluralStringResource(R.plurals.friends_waiting, waiting, waiting)
            val summary =
                when {
                    friends.isEmpty() -> stringResource(R.string.friends_none_yet)
                    waiting == 0 -> people
                    else -> stringResource(R.string.friends_summary, people, news)
                }
            Row(
                Modifier.fillMaxWidth()
                    .padding(horizontal = SpaceMetrics.margin, vertical = Gap.md),
                horizontalArrangement = Arrangement.spacedBy(Gap.sm),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Column(Modifier.weight(1f)) {
                    Text(
                        stringResource(R.string.friends_title),
                        Modifier.semantics { heading() },
                        style = SpaceType.hero,
                    )
                    Text(summary, style = SpaceType.label, color = Ink.dust)
                }
                IconAction({ nav.addingFriend = true }, kind = IconActionKind.Circular) {
                    Icon(
                        SpaceIcons.AddPerson,
                        contentDescription = stringResource(R.string.add_friend),
                        modifier = Modifier.size(22.dp),
                    )
                }
            }
        }

        items(model.requests, key = { "request-${it.id}" }) { request ->
            RequestCard(
                request,
                onAccept = {
                    view.success()
                    joined = joined + request.person.id
                    fresh = fresh + request.person.id
                    model.accept(request)
                },
                onDecline = { model.decline(request) },
            )
        }

        if (friends.isEmpty()) {
            item(key = "empty") {
                Column(
                    Modifier.fillMaxWidth().padding(Gap.xxl),
                    verticalArrangement = Arrangement.spacedBy(Gap.sm),
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    Text(stringResource(R.string.friends_empty), style = SpaceType.title)
                    Text(
                        stringResource(R.string.friends_empty_hint),
                        style = SpaceType.prose,
                        color = Ink.dust,
                        textAlign = TextAlign.Center,
                    )
                    ActionButton(
                        stringResource(R.string.add_friend),
                        onClick = { nav.addingFriend = true },
                        modifier = Modifier.padding(top = Gap.md),
                    )
                }
            }
        }

        items(friends, key = { "friend-${it.person.id}" }) { entry ->
            FriendRow(
                model,
                entry,
                welcomed = entry.person.id in fresh,
                onPoke = {
                    view.success()
                    model.poke(entry.person.id)
                    nav.say(
                        R.string.common_you_poked,
                        Ink.violet,
                        chat = entry.person.id,
                        model.plainName(entry.person),
                    )
                },
            )
        }

        if (model.sent.isNotEmpty()) {
            item(key = "sent") {
                Text(
                    stringResource(R.string.friends_sent),
                    modifier =
                        Modifier.padding(horizontal = SpaceMetrics.margin)
                            .padding(top = Gap.xl, bottom = Gap.xs)
                            .semantics { heading() },
                    style = SpaceType.label,
                    color = Ink.dust,
                )
            }
        }

        items(model.sent, key = { "sent-${it.id}" }) { request ->
            Row(
                Modifier.fillMaxWidth()
                    .padding(horizontal = SpaceMetrics.margin, vertical = Gap.sm),
                horizontalArrangement = Arrangement.spacedBy(Gap.md),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                PersonFace(request.person, 44.dp)
                Text(
                    "@${request.person.username}",
                    modifier = Modifier.weight(1f),
                    style = SpaceType.name,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                ActionButton(
                    stringResource(R.string.friends_cancel),
                    { model.cancelRequest(request) },
                    variant = ActionVariant.Secondary,
                    size = ActionSize.Small,
                    density = ActionDensity.Compact,
                )
            }
        }

        item(key = "widget") { WidgetCard(model) }

        if (friends.isNotEmpty()) {
            item(key = "hint") {
                Text(
                    stringResource(R.string.friends_poke_hint),
                    modifier = Modifier.fillMaxWidth().padding(top = Gap.xl),
                    style = SpaceType.small,
                    color = Ink.dust,
                    textAlign = TextAlign.Center,
                )
            }
        }
    }
}

@Composable
private fun RequestCard(request: FriendRequest, onAccept: () -> Unit, onDecline: () -> Unit) {
    Column(
        Modifier.padding(horizontal = SpaceMetrics.margin, vertical = Gap.sm)
            .fillMaxWidth()
            .clip(SpaceShape.xl)
            .background(Ink.raised)
            .padding(Gap.lg)
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            PersonFace(request.person, 56.dp)
            Column(Modifier.padding(start = Gap.md)) {
                Text(
                    stringResource(R.string.friends_request),
                    style = SpaceType.small,
                    color = Ink.dust,
                )
                Text(
                    "@${request.person.username}",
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
        Row(Modifier.padding(top = Gap.lg), horizontalArrangement = Arrangement.spacedBy(Gap.md)) {
            ActionButton(
                stringResource(R.string.friends_decline),
                onDecline,
                Modifier.weight(1f),
                variant = ActionVariant.Secondary,
            )
            ActionButton(stringResource(R.string.friends_accept), onAccept, Modifier.weight(1f))
        }
    }
}

@Composable
private fun WidgetCard(model: SpaceModel) {
    val nav = LocalSpaceNav.current
    val chosen = model.friends.filter { it.person.id in model.widgetIDs }
    Row(
        Modifier.padding(horizontal = SpaceMetrics.margin, vertical = Gap.sm)
            .fillMaxWidth()
            .clip(SpaceShape.xl)
            .background(Ink.raised)
            .clickable(
                onClickLabel = stringResource(R.string.friends_widget_choose),
                onClick = nav::openWidgetStudio,
            )
            .padding(Gap.lg),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(
            Modifier.size(44.dp).clip(SpaceShape.sm).background(Ink.lifted),
            contentAlignment = Alignment.Center,
        ) {
            Icon(SpaceIcons.Widgets, null, Modifier.size(22.dp), tint = Ink.leaf)
        }
        Column(Modifier.weight(1f).padding(horizontal = Gap.md)) {
            Text(stringResource(R.string.friends_widget), style = SpaceType.name)
            Text(
                if (chosen.isEmpty()) stringResource(R.string.friends_widget_nobody)
                else chosen.joinToString(", ") { model.plainName(it.person) },
                style = SpaceType.small,
                color = Ink.dust,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
        Row(horizontalArrangement = Arrangement.spacedBy(-Gap.sm)) {
            chosen.take(3).forEach { PersonFace(it.person, 32.dp) }
        }
        Icon(
            Icons.AutoMirrored.Rounded.KeyboardArrowRight,
            null,
            Modifier.padding(start = Gap.xs).size(20.dp),
            Ink.dust,
        )
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun FriendRow(model: SpaceModel, entry: Friend, welcomed: Boolean, onPoke: () -> Unit) {
    val nav = LocalSpaceNav.current
    val view = LocalView.current
    val person = entry.person
    val last = entry.last
    val text = last?.text.orEmpty()
    val latest = model.posts.firstOrNull { it.author.id == person.id && it.isShowable }
    val line =
        when {
            welcomed -> stringResource(R.string.friends_welcome)
            last == null && entry.unread -> stringResource(R.string.friends_new_activity)
            last == null -> stringResource(R.string.friends_say_hello)
            last.heart && last.mine -> stringResource(R.string.friends_loved, text)
            last.heart -> stringResource(R.string.friends_you_loved, text)
            last.mine -> stringResource(R.string.friends_you_said, text)
            else -> text
        }
    val ring =
        when {
            welcomed -> Ink.leaf
            entry.unread -> Ink.violet
            else -> null
        }
    val pokeLabel = stringResource(R.string.common_poke)
    Row(
        Modifier.fillMaxWidth()
            .combinedClickable(
                onClickLabel = stringResource(R.string.friends_open_chat),
                onLongClickLabel = pokeLabel,
                onClick = { nav.openChat(person.id) },
                onLongClick = {
                    view.hold()
                    onPoke()
                },
            )
            .semantics {
                customActions =
                    listOf(
                        CustomAccessibilityAction(pokeLabel) {
                            onPoke()
                            true
                        }
                    )
            }
            .padding(horizontal = SpaceMetrics.margin, vertical = Gap.sm),
        horizontalArrangement = Arrangement.spacedBy(Gap.md),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        PersonFace(person, 58.dp, ring = ring)
        Column(Modifier.weight(1f)) {
            Row(
                horizontalArrangement = Arrangement.spacedBy(Gap.sm),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                PersonName(person, model, Modifier.weight(1f, fill = false))
                if (entry.unread) {
                    val newLabel = stringResource(R.string.friends_unread)
                    Box(
                        Modifier.size(9.dp).clip(CircleShape).background(Ink.violet).semantics {
                            contentDescription = newLabel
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
                        entry.unread -> Ink.paper
                        else -> Ink.dust
                    },
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
        if (latest != null) {
            Box {
                SpacePhoto(
                    latest.photos.first().picture,
                    Modifier.size(52.dp).clip(SpaceShape.md).clickable(
                        onClickLabel = stringResource(R.string.common_open_post)
                    ) {
                        nav.openPost(latest.id, model)
                    },
                    description =
                        stringResource(R.string.friends_latest_photo, model.plainName(person)),
                )
                if (latest.fresh) {
                    Box(
                        Modifier.align(Alignment.TopEnd)
                            .offset(x = 3.dp, y = (-3).dp)
                            .size(13.dp)
                            .clip(CircleShape)
                            .background(Ink.canvas)
                            .padding(Gap.hair)
                            .clip(CircleShape)
                            .background(Ink.paper)
                    )
                }
            }
        }
    }
}
