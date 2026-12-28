package io.ente.space.ui

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.ente.space.R
import io.ente.space.SpaceModel
import io.ente.space.SpaceWidget
import io.ente.space.WidgetFace
import io.ente.space.avatar
import io.ente.space.bindings.Person
import io.ente.space.bindings.Post
import io.ente.space.displayName
import io.ente.space.widgetFace
import kotlinx.coroutines.delay

@Composable
fun WidgetStudioScreen(model: SpaceModel) {
    val nav = LocalSpaceNav.current
    val haptics = LocalHaptics.current
    val context = LocalContext.current
    var draft by remember { mutableStateOf(model.widgetIDs) }
    var wide by remember { mutableStateOf(false) }
    var justSaved by remember { mutableStateOf(false) }
    val saved = model.widgetIDs
    val dirty = draft != saved
    val face = widgetFace(model, draft)
    val savedNames =
        spokenList(
            model.friends.filter { it.person.id in saved }.map { model.plainName(it.person) }
        )
    val ticked = model.friends.count { it.person.id in draft }
    val statusText: String
    val statusColor: Color
    when {
        justSaved -> {
            statusText = stringResource(R.string.widget_status_saved)
            statusColor = Ink.leaf
        }
        dirty && ticked == 0 -> {
            statusText = stringResource(R.string.widget_status_unsaved_none)
            statusColor = Ink.paper
        }
        dirty -> {
            statusText = pluralStringResource(R.plurals.widget_status_unsaved, ticked, ticked)
            statusColor = Ink.paper
        }
        savedNames.isEmpty() -> {
            statusText = stringResource(R.string.widget_status_none)
            statusColor = Ink.dust
        }
        else -> {
            statusText = stringResource(R.string.widget_status_selected, savedNames)
            statusColor = Ink.dust
        }
    }

    LaunchedEffect(justSaved) {
        if (justSaved) {
            delay(1800)
            justSaved = false
        }
    }

    Column(Modifier.fillMaxSize().screenSurface().statusBarsPadding()) {
        TopBar(
            Icons.AutoMirrored.Rounded.ArrowBack,
            stringResource(R.string.common_back),
            onLeave = { nav.widgetStudio = false },
            middle = { BarTitle(stringResource(R.string.widget_title)) },
        )

        Column(
            Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(bottom = Gap.xxl),
            verticalArrangement = Arrangement.spacedBy(Gap.lg),
        ) {
            Box(
                Modifier.fillMaxWidth().padding(horizontal = SpaceMetrics.margin),
                contentAlignment = Alignment.Center,
            ) {
                WidgetPreview(
                    face,
                    wide = wide,
                    onOpen = { post ->
                        haptics.tap()
                        nav.jumpToPost(post.id, model)
                    },
                )
            }

            Row(
                Modifier.fillMaxWidth().padding(horizontal = SpaceMetrics.margin),
                horizontalArrangement = Arrangement.spacedBy(Gap.md),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    stringResource(R.string.widget_try),
                    Modifier.weight(1f),
                    style = SpaceType.small,
                    color = Ink.dust,
                )
                SegmentedPill(
                    selected = wide,
                    options =
                        listOf(
                            SegmentOption(false, stringResource(R.string.widget_small)),
                            SegmentOption(true, stringResource(R.string.widget_wide)),
                        ),
                    onSelect = { wide = it },
                    modifier = Modifier.width(156.dp),
                )
            }

            Column(
                Modifier.padding(horizontal = SpaceMetrics.margin),
                verticalArrangement = Arrangement.spacedBy(Gap.xs),
            ) {
                Text(stringResource(R.string.widget_who), style = SpaceType.title)
                Text(
                    stringResource(R.string.widget_who_detail),
                    style = SpaceType.whisper,
                    color = Ink.dust,
                )
            }
            if (model.friends.isEmpty()) {
                Text(
                    stringResource(R.string.widget_no_friends),
                    Modifier.padding(horizontal = SpaceMetrics.margin),
                    style = SpaceType.whisper,
                    color = Ink.dust,
                )
            } else {
                Row(
                    Modifier.horizontalScroll(rememberScrollState())
                        .padding(horizontal = SpaceMetrics.margin),
                    horizontalArrangement = Arrangement.spacedBy(Gap.md),
                ) {
                    model.friends.forEach { entry ->
                        key(entry.person.id) {
                            FriendCard(entry.person, model, chosen = entry.person.id in draft) { on
                                ->
                                haptics.tick()
                                justSaved = false
                                draft = if (on) draft + entry.person.id else draft - entry.person.id
                            }
                        }
                    }
                }
            }

            SpaceButton(
                stringResource(R.string.widget_add),
                enabled = !dirty,
                onClick = {
                    haptics.tap()
                    if (!SpaceWidget.requestPin(context))
                        nav.say(R.string.widget_cannot_pin, Ink.dust)
                },
                modifier = Modifier.fillMaxWidth().padding(horizontal = SpaceMetrics.margin),
                container = Ink.lifted,
                ink = Ink.paper,
                icon = SpaceIcons.Widgets,
            )

            Column(
                Modifier.padding(horizontal = SpaceMetrics.margin),
                verticalArrangement = Arrangement.spacedBy(Gap.sm),
            ) {
                Text(
                    stringResource(R.string.widget_note_seen),
                    style = SpaceType.whisper,
                    color = Ink.dust,
                )
                Text(
                    stringResource(R.string.widget_note_removed),
                    style = SpaceType.whisper,
                    color = Ink.dust,
                )
            }
        }

        Column(Modifier.fillMaxWidth().background(Ink.raised)) {
            HorizontalDivider(color = Ink.line)
            Row(
                Modifier.fillMaxWidth()
                    .navigationBarsPadding()
                    .padding(horizontal = SpaceMetrics.margin, vertical = Gap.md),
                horizontalArrangement = Arrangement.spacedBy(Gap.md),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                AnimatedContent(
                    targetState = statusText to statusColor,
                    modifier = Modifier.weight(1f),
                    transitionSpec = { fadeIn() togetherWith fadeOut() },
                    label = "saveStatus",
                ) { (text, tint) ->
                    Text(
                        text,
                        style = SpaceType.whisper,
                        color = tint,
                        maxLines = 3,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                SpaceButton(
                    stringResource(if (justSaved) R.string.widget_saved else R.string.widget_save),
                    onClick = {
                        model.saveWidget(draft)
                        draft = model.widgetIDs
                        haptics.success()
                        justSaved = true
                    },
                    enabled = dirty,
                    icon = if (justSaved) Icons.Rounded.Check else null,
                )
            }
        }
    }
}

@Composable
private fun spokenList(names: List<String>): String =
    when (names.size) {
        0 -> ""
        1 -> names[0]
        else ->
            stringResource(R.string.widget_names, names.dropLast(1).joinToString(), names.last())
    }

@Composable
private fun WidgetPreview(face: WidgetFace, wide: Boolean, onOpen: (Post) -> Unit) {
    val label =
        when (face) {
            is WidgetFace.Photo ->
                stringResource(
                    R.string.widget_photo,
                    face.post.author.displayName,
                    face.post.author.username,
                    shortAge(face.post),
                )
            is WidgetFace.Neutral -> stringResource(face.line)
        }
    val description = stringResource(R.string.widget_preview, label)
    val tileModifier =
        (if (wide) Modifier.fillMaxWidth().aspectRatio(2f) else Modifier.size(180.dp))
            .clip(SpaceShape.xl)
            .background(Ink.raised)
            .border(1.dp, Ink.line, SpaceShape.xl)
            .clickable(enabled = face is WidgetFace.Photo, role = Role.Button) {
                if (face is WidgetFace.Photo) onOpen(face.post)
            }
            .semantics { contentDescription = description }
    Box(tileModifier) {
        when (face) {
            is WidgetFace.Photo -> {
                val first = face.post.photos.first()
                SpacePhoto(first.picture, Modifier.fillMaxSize())
                if (first.video || face.post.photos.size > 1) {
                    Box(
                        Modifier.align(Alignment.TopEnd)
                            .padding(Gap.md)
                            .size(28.dp)
                            .clip(CircleShape)
                            .background(Ink.scrim),
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(
                            if (first.video) Icons.Rounded.PlayArrow else SpaceIcons.Album,
                            contentDescription = null,
                            modifier = Modifier.size(16.dp),
                            tint = Ink.onPhoto,
                        )
                    }
                }
                Row(
                    Modifier.align(Alignment.BottomStart)
                        .fillMaxWidth()
                        .background(Brush.verticalGradient(listOf(Color.Transparent, Ink.shade)))
                        .padding(start = Gap.md, top = Gap.xxl, end = Gap.md, bottom = Gap.md),
                    horizontalArrangement = Arrangement.spacedBy(Gap.xs),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    if (face.post.author.avatar.isNotEmpty()) {
                        SpacePhoto(face.post.author.avatar, Modifier.size(26.dp).clip(CircleShape))
                    }
                    Column(Modifier.weight(1f)) {
                        Text(
                            face.author,
                            style =
                                if (face.author.startsWith("@")) SpaceType.small
                                else SpaceType.label,
                            color = Ink.onPhoto,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        Text(
                            shortAge(face.post),
                            style = SpaceType.small,
                            color = Ink.onPhoto,
                            maxLines = 1,
                        )
                    }
                }
            }
            is WidgetFace.Neutral ->
                Column(
                    Modifier.fillMaxSize().padding(Gap.md),
                    verticalArrangement = Arrangement.Center,
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    Image(
                        painterResource(R.drawable.space_icon),
                        null,
                        Modifier.size(48.dp).clip(CircleShape),
                    )
                    Text(
                        stringResource(face.line),
                        Modifier.padding(top = Gap.sm),
                        style = SpaceType.label,
                        color = Ink.onPhoto,
                        textAlign = TextAlign.Center,
                    )
                }
        }
    }
}

@Composable
private fun FriendCard(
    person: Person,
    model: SpaceModel,
    chosen: Boolean,
    onToggle: (Boolean) -> Unit,
) {
    val fill by animateColorAsState(if (chosen) Ink.leaf else Ink.lifted, label = "checkFill")
    val edge by
        animateColorAsState(if (chosen) Ink.leaf.copy(alpha = 0.7f) else Ink.line, label = "edge")
    val rim by animateColorAsState(if (chosen) Ink.leaf else Ink.faint, label = "checkRim")
    Column(
        Modifier.width(140.dp)
            .clip(SpaceShape.xl)
            .background(Ink.raised)
            .border(1.5.dp, edge, SpaceShape.xl)
            .toggleable(value = chosen, role = Role.Checkbox, onValueChange = onToggle)
            .padding(horizontal = Gap.md, vertical = Gap.lg),
        verticalArrangement = Arrangement.spacedBy(Gap.sm),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Box(contentAlignment = Alignment.BottomEnd) {
            PersonFace(person, 72.dp)
            Box(
                Modifier.size(28.dp)
                    .clip(CircleShape)
                    .background(fill)
                    .border(1.5.dp, rim, CircleShape),
                contentAlignment = Alignment.Center,
            ) {
                if (chosen) Icon(Icons.Rounded.Check, null, Modifier.size(16.dp), tint = Ink.canvas)
            }
        }
        PersonName(person, model, saysYou = false)
    }
}
