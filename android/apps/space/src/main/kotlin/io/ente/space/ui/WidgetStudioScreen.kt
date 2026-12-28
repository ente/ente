package io.ente.space.ui

import androidx.annotation.StringRes
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.Image
import androidx.compose.foundation.LocalIndication
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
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
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.DpOffset
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import io.ente.space.R
import io.ente.space.SpaceModel
import io.ente.space.SpacePerson
import io.ente.space.SpacePost
import io.ente.space.SpaceWidget
import io.ente.space.stacksWidgets
import io.ente.space.widgetPictures
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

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
    val savedNames = spokenList(model.friends.filter { it.id in saved }.map { model.plainName(it) })
    val ticked = model.friends.count { it.id in draft }
    val status =
        when {
            justSaved -> StudioStatus(stringResource(R.string.widget_status_saved), Ink.leaf)
            dirty && ticked == 0 ->
                StudioStatus(stringResource(R.string.widget_status_unsaved_none), Ink.paper)
            dirty ->
                StudioStatus(
                    pluralStringResource(R.plurals.widget_status_unsaved, ticked, ticked),
                    Ink.paper,
                )
            savedNames.isEmpty() ->
                StudioStatus(stringResource(R.string.widget_status_none), Ink.dust)
            else ->
                StudioStatus(stringResource(R.string.widget_status_selected, savedNames), Ink.dust)
        }

    LaunchedEffect(justSaved) {
        if (justSaved) {
            delay(1800)
            justSaved = false
        }
    }

    Column(Modifier.screenSurface().statusBarsPadding()) {
        TopBar(
            Icons.AutoMirrored.Rounded.ArrowBack,
            stringResource(R.string.common_back),
            onLeave = { nav.widgetStudio = false },
            middle = { BarTitle(stringResource(R.string.widget_title)) },
        )

        WidgetStage(
            face = face,
            wide = wide,
            onOpen = { post ->
                haptics.tap()
                nav.jumpToPost(post.id, model)
            },
            modifier = Modifier.padding(horizontal = SpaceMetrics.margin),
        )

        Row(
            Modifier.fillMaxWidth().padding(horizontal = SpaceMetrics.margin, vertical = Gap.sm),
            horizontalArrangement = Arrangement.spacedBy(Gap.md),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                stringResource(R.string.widget_try),
                modifier = Modifier.weight(1f),
                style = SpaceType.small,
                color = Ink.dust,
            )
            SizeSwitch(wide) { next ->
                if (next != wide) {
                    haptics.tick()
                    wide = next
                }
            }
        }

        Column(
            Modifier.weight(1f)
                .verticalScroll(rememberScrollState())
                .padding(top = Gap.xs, bottom = Gap.xxl),
            verticalArrangement = Arrangement.spacedBy(Gap.lg),
        ) {
            SectionHead(
                stringResource(R.string.widget_who),
                stringResource(R.string.widget_who_detail),
            )
            if (model.friends.isEmpty()) {
                Text(
                    stringResource(R.string.widget_no_friends),
                    modifier = Modifier.padding(horizontal = SpaceMetrics.margin),
                    style = SpaceType.whisper,
                    color = Ink.dust,
                )
            } else {
                Row(
                    Modifier.horizontalScroll(rememberScrollState())
                        .padding(horizontal = SpaceMetrics.margin)
                        .padding(top = Gap.sm),
                    horizontalArrangement = Arrangement.spacedBy(Gap.md),
                ) {
                    model.friends.forEach { person ->
                        key(person.id) {
                            FriendCard(person, model, chosen = person.id in draft) { on ->
                                haptics.tick()
                                justSaved = false
                                draft = if (on) draft + person.id else draft - person.id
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
                    if (!SpaceWidget.requestPin(context)) {
                        nav.say(R.string.widget_cannot_pin, Ink.dust)
                    }
                },
                modifier = Modifier.fillMaxWidth().padding(horizontal = SpaceMetrics.margin),
                container = Ink.lifted,
                ink = Ink.paper,
                icon = SpaceIcons.Widgets,
            )

            Column(
                Modifier.padding(horizontal = SpaceMetrics.margin).padding(top = Gap.sm),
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

        SaveBar(status, dirty, justSaved) {
            model.saveWidget(draft)
            draft = model.widgetIDs
            haptics.success()
            justSaved = true
        }
    }
}

internal sealed interface WidgetFace {
    val id: String
}

internal data class FacePhoto(val post: SpacePost, val author: String) : WidgetFace {
    override val id: String
        get() = "photo:${post.id}:$author"
}

internal data class FaceNeutral(@StringRes val line: Int) : WidgetFace {
    override val id: String
        get() = "neutral:$line"
}

private data class StudioStatus(val text: String, val tint: Color)

private val TileShape = SpaceShape.lg
private const val StackDepth = 4
private val LauncherTile = 160.dp
internal const val FrontCardShare = 0.9f
private const val StackStep = (1f - FrontCardShare) / 3
private const val HasLeft = 0.8f
private val UnderWords =
    Brush.verticalGradient(listOf(Color.Transparent, Color(0x94000000), Color(0xCC000000)))
private val CardEdge = Color(0x66FFFFFF)
private val TileBackground = Brush.linearGradient(listOf(Color(0xFF20372C), Color(0xFF111413)))
internal val Wallpaper =
    Brush.linearGradient(listOf(Color(0xFF3B2F52), Color(0xFF27394A), Color(0xFF4B3629)))

internal fun widgetFace(model: SpaceModel, ids: Set<String>): WidgetFace {
    val post = model.previewPost(ids)
    return when {
        post != null -> photoFace(model, post)
        ids.isEmpty() -> FaceNeutral(R.string.widget_select)
        else -> FaceNeutral(R.string.widget_empty)
    }
}

internal fun photoFace(model: SpaceModel, post: SpacePost): FacePhoto {
    val author = post.author
    val namesake = model.friends.any { it.id != author.id && it.name == author.name }
    return FacePhoto(post, if (namesake) "@${author.username}" else author.name)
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
private fun WidgetStage(
    face: WidgetFace,
    wide: Boolean,
    onOpen: (SpacePost) -> Unit,
    modifier: Modifier = Modifier,
) {
    val stageShape = SpaceShape.xl
    val appsShown by
        animateFloatAsState(if (wide) 0f else 1f, SpaceMotion.settle(), label = "stageApps")
    BoxWithConstraints(
        modifier
            .fillMaxWidth()
            .clip(stageShape)
            .background(Wallpaper)
            .border(1.dp, Ink.line, stageShape),
        contentAlignment = Alignment.TopCenter,
    ) {
        val cell = minOf((maxWidth - 28.dp) / 4, 68.dp)
        val gap = Gap.xs
        val tileWidth by
            animateDpAsState(
                if (wide) cell * 4 - gap * 2 else cell * 2 - gap * 2,
                SpaceMotion.settle(),
                label = "tileWidth",
            )
        Column(
            Modifier.width(cell * 4).padding(vertical = Gap.md),
            verticalArrangement = Arrangement.spacedBy(Gap.sm),
        ) {
            Box(Modifier.fillMaxWidth().height(cell * 2)) {
                Column(
                    Modifier.align(Alignment.TopEnd)
                        .size(cell * 2)
                        .graphicsLayer {
                            alpha = appsShown
                            scaleX = 0.8f + 0.2f * appsShown
                            scaleY = 0.8f + 0.2f * appsShown
                            translationX = (1f - appsShown) * 24.dp.toPx()
                        }
                        .clearAndSetSemantics {}
                ) {
                    repeat(2) { row ->
                        Row(Modifier.weight(1f)) {
                            repeat(2) { column ->
                                Box(
                                    Modifier.weight(1f).fillMaxHeight(),
                                    contentAlignment = Alignment.Center,
                                ) {
                                    BlankApp()
                                }
                            }
                        }
                    }
                }
                val tileHeight = cell * 2 - gap * 2
                val density = LocalDensity.current
                Box(Modifier.padding(gap).size(tileWidth, tileHeight)) {
                    // Smaller than on a launcher, so its words have to be as well.
                    CompositionLocalProvider(
                        LocalDensity provides
                            Density(
                                density.density * (tileHeight / LauncherTile),
                                density.fontScale,
                            )
                    ) {
                        WidgetTile(face, onOpen, Modifier.fillMaxSize())
                    }
                }
            }
            Dock(Modifier.padding(horizontal = gap).clearAndSetSemantics {})
        }
    }
}

@Composable
internal fun Dock(modifier: Modifier = Modifier, app: Dp = 28.dp) {
    Row(
        modifier.fillMaxWidth().clip(CircleShape).background(Ink.glass).padding(vertical = Gap.sm),
        horizontalArrangement = Arrangement.SpaceEvenly,
    ) {
        repeat(4) { Box(Modifier.size(app).clip(CircleShape).background(Ink.glass)) }
    }
}

@Composable
internal fun BlankApp(size: Dp = 40.dp, tint: Color = Ink.glass) {
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(Gap.xs),
    ) {
        Box(Modifier.size(size).clip(CircleShape).background(tint))
        Box(Modifier.size(width = 24.dp, height = 4.dp).clip(CircleShape).background(Ink.glass))
    }
}

@Composable
internal fun WidgetTile(
    face: WidgetFace,
    onOpen: (SpacePost) -> Unit,
    modifier: Modifier = Modifier,
    turned: Float = 0f,
    keeps: Alignment = Alignment.Center,
) {
    val haptics = LocalHaptics.current
    val scope = rememberCoroutineScope()
    val nudge = remember { Animatable(0f) }

    val label =
        when (val seen = face) {
            is FacePhoto -> {
                val author = seen.post.author
                stringResource(
                    R.string.widget_photo,
                    author.name,
                    author.username,
                    shortAge(seen.post),
                )
            }
            is FaceNeutral -> stringResource(seen.line)
        }
    val description = stringResource(R.string.widget_preview, label)
    val stacked = (face as? FacePhoto)?.let { widgetPictures(it.post).size > 1 } == true

    Box(
        modifier
            .graphicsLayer { translationX = nudge.value * 10.dp.toPx() }
            .then(
                if (stacked) Modifier
                else Modifier.shadow(14.dp, TileShape).clip(TileShape).background(TileBackground)
            )
            .clickable(role = Role.Button) {
                val now = face
                if (now is FacePhoto) {
                    onOpen(now.post)
                } else {
                    haptics.tick()
                    scope.launch { nudge.animateTo(0f, SpaceMotion.pop(), initialVelocity = 30f) }
                }
            }
            .semantics { contentDescription = description }
    ) {
        AnimatedContent(
            targetState = face,
            modifier = Modifier.fillMaxSize(),
            transitionSpec = {
                val swap =
                    when {
                        initialState is FacePhoto || targetState is FacePhoto ->
                            slideInHorizontally(SpaceMotion.lively()) { width -> width } +
                                fadeIn(SpaceMotion.quick()) togetherWith
                                slideOutHorizontally(SpaceMotion.settle()) { width -> -width } +
                                    fadeOut(SpaceMotion.quick())
                        else ->
                            fadeIn(SpaceMotion.quick()) togetherWith fadeOut(SpaceMotion.quick())
                    }
                swap.using(null)
            },
            contentKey = { state -> state.id },
            label = "widgetFace",
        ) { current ->
            when (current) {
                is FacePhoto -> {
                    val pictures = widgetPictures(current.post).take(StackDepth)
                    if (pictures.size > 1)
                        StackTile(current.post, current.author, pictures, turned, keeps)
                    else PhotoTile(current.post, current.author, pictures.first(), keeps)
                }
                is FaceNeutral -> NeutralTile(stringResource(current.line))
            }
        }
    }
}

// The way a launcher stacks them: the first at the bottom left, the rest peeking out behind it.
@Composable
private fun StackTile(
    post: SpacePost,
    author: String,
    pictures: List<String>,
    turned: Float,
    keeps: Alignment,
) {
    val lines =
        pictures.indices.map {
            stringResource(
                R.string.widget_place,
                shortAge(post),
                it + 1,
                widgetPictures(post).size,
            )
        }
    val front = turned.toInt()
    val turn = turned - front
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val step = DpOffset(maxWidth * StackStep, -maxHeight * StackStep)
        val card =
            Modifier.align(Alignment.BottomStart)
                .size(maxWidth * FrontCardShare, maxHeight * FrontCardShare)
        for (place in pictures.lastIndex downTo front + 1) {
            val depth = place - turned
            PhotoTile(
                post,
                author,
                pictures[place],
                keeps,
                card
                    .offset(step.x * depth, step.y * depth)
                    .clip(TileShape)
                    .border(1.dp, CardEdge, TileShape),
            )
        }
        // The front card is a frame that stays. The next picture lies ready in it, and gets its
        // words when the one on top has left.
        Box(card.clip(TileShape).border(1.dp, CardEdge, TileShape)) {
            if (turn > 0f) {
                PhotoTile(
                    post,
                    author,
                    pictures[front + 1],
                    keeps,
                    line = lines[front + 1],
                    words = ((turn - HasLeft) / (1f - HasLeft)).coerceAtLeast(0f),
                )
            }
            PhotoTile(
                post,
                author,
                pictures[front],
                keeps,
                Modifier.graphicsLayer {
                        translationY = size.height * (turn / HasLeft).coerceAtMost(1f)
                    }
                    .clip(TileShape),
                line = lines[front],
                words = 1f - (turn * 6f).coerceAtMost(1f),
            )
        }
    }
}

@Composable
private fun PhotoTile(
    post: SpacePost,
    author: String,
    picture: String,
    keeps: Alignment,
    modifier: Modifier = Modifier,
    line: String = shortAge(post),
    words: Float = 1f,
) {
    val video = picture in post.videos
    Box(modifier.fillMaxSize()) {
        SpacePhoto(picture, Modifier.fillMaxSize(), alignment = keeps)
        if (video || post.images.size > 1 && !stacksWidgets) {
            Box(
                Modifier.align(Alignment.TopEnd)
                    .padding(Gap.md)
                    .size(28.dp)
                    .clip(CircleShape)
                    .background(Ink.scrim),
                contentAlignment = Alignment.Center,
            ) {
                Icon(
                    if (video) Icons.Rounded.PlayArrow else SpaceIcons.Album,
                    contentDescription = null,
                    modifier = Modifier.size(16.dp),
                    tint = Ink.onPhoto,
                )
            }
        }
        Row(
            Modifier.align(Alignment.BottomStart)
                .fillMaxWidth()
                .graphicsLayer { alpha = words }
                .background(UnderWords)
                .padding(start = Gap.md, top = Gap.xxl, end = Gap.md, bottom = Gap.md),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (post.author.avatar.isNotEmpty()) {
                SpacePhoto(post.author.avatar, Modifier.size(26.dp).clip(CircleShape))
            }
            Column(Modifier.weight(1f).padding(start = Gap.xs)) {
                Text(
                    author,
                    style = if (author.startsWith("@")) SpaceType.small else SpaceType.label,
                    color = Ink.onPhoto,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                Text(
                    line,
                    style = SpaceType.small,
                    color = Ink.onPhoto,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
    }
}

@Composable
private fun NeutralTile(line: String) {
    Column(
        Modifier.fillMaxSize().background(TileBackground).padding(Gap.md),
        verticalArrangement = Arrangement.Center,
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Image(
            painter = painterResource(R.drawable.space_icon),
            contentDescription = null,
            modifier = Modifier.size(48.dp).clip(CircleShape),
        )
        Text(
            line,
            modifier = Modifier.padding(top = Gap.sm),
            style = SpaceType.label,
            color = Ink.onPhoto,
            textAlign = TextAlign.Center,
        )
    }
}

@Composable
private fun SizeSwitch(wide: Boolean, modifier: Modifier = Modifier, onChange: (Boolean) -> Unit) {
    Row(modifier.clip(CircleShape).background(Ink.lifted).selectableGroup()) {
        SizeOption(
            stringResource(R.string.widget_small),
            stringResource(R.string.widget_small_label),
            selected = !wide,
        ) {
            onChange(false)
        }
        SizeOption(
            stringResource(R.string.widget_wide),
            stringResource(R.string.widget_wide_label),
            selected = wide,
        ) {
            onChange(true)
        }
    }
}

@Composable
private fun SizeOption(text: String, description: String, selected: Boolean, onClick: () -> Unit) {
    val fill by
        animateColorAsState(if (selected) Ink.paper else Color.Transparent, label = "sizeFill")
    val ink by animateColorAsState(if (selected) Ink.canvas else Ink.dust, label = "sizeInk")
    Box(
        Modifier.height(48.dp)
            .selectable(selected = selected, role = Role.RadioButton, onClick = onClick)
            .semantics { contentDescription = description }
            .padding(Gap.xs)
            .clip(CircleShape)
            .background(fill)
            .padding(horizontal = Gap.md),
        contentAlignment = Alignment.Center,
    ) {
        Text(text, style = SpaceType.label, color = ink, maxLines = 1)
    }
}

@Composable
private fun SectionHead(title: String, line: String) {
    Column(
        Modifier.padding(horizontal = SpaceMetrics.margin).padding(top = Gap.md),
        verticalArrangement = Arrangement.spacedBy(Gap.xs),
    ) {
        Text(title, style = SpaceType.title)
        Text(line, style = SpaceType.whisper, color = Ink.dust)
    }
}

@Composable
private fun FriendCard(
    person: SpacePerson,
    model: SpaceModel,
    chosen: Boolean,
    modifier: Modifier = Modifier,
    onToggle: (Boolean) -> Unit,
) {
    val source = remember { MutableInteractionSource() }
    val fill by animateColorAsState(if (chosen) Ink.leaf else Ink.lifted, label = "checkFill")
    val edge by
        animateColorAsState(if (chosen) Ink.leaf.copy(alpha = 0.7f) else Ink.line, label = "edge")
    val rim by animateColorAsState(if (chosen) Ink.leaf else Ink.faint, label = "checkRim")
    val lift by
        animateDpAsState(if (chosen) (-4).dp else 0.dp, SpaceMotion.lively(), label = "cardLift")
    val cardShape = SpaceShape.xl
    Column(
        modifier
            .offset { IntOffset(0, lift.roundToPx()) }
            .width(148.dp)
            .pressScale(source)
            .clip(cardShape)
            .background(Ink.raised)
            .border(1.5.dp, edge, cardShape)
            .toggleable(
                value = chosen,
                interactionSource = source,
                indication = LocalIndication.current,
                role = Role.Checkbox,
                onValueChange = onToggle,
            )
            .padding(horizontal = Gap.md, vertical = Gap.lg),
        verticalArrangement = Arrangement.spacedBy(Gap.sm),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Box(contentAlignment = Alignment.BottomEnd) {
            PersonFace(person, 76.dp)
            Box(
                Modifier.size(30.dp)
                    .clip(CircleShape)
                    .background(fill)
                    .border(1.5.dp, rim, CircleShape),
                contentAlignment = Alignment.Center,
            ) {
                if (chosen) {
                    Icon(
                        Icons.Rounded.Check,
                        contentDescription = null,
                        modifier = Modifier.size(18.dp),
                        tint = Ink.canvas,
                    )
                }
            }
        }
        PersonName(person, model, saysYou = false)
    }
}

@Composable
private fun SaveBar(status: StudioStatus, dirty: Boolean, justSaved: Boolean, onSave: () -> Unit) {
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
                targetState = status,
                modifier = Modifier.weight(1f),
                transitionSpec = {
                    fadeIn(SpaceMotion.quick()) togetherWith fadeOut(SpaceMotion.quick())
                },
                label = "saveStatus",
            ) { line ->
                Text(
                    line.text,
                    style = SpaceType.whisper,
                    color = line.tint,
                    maxLines = 3,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            SpaceButton(
                stringResource(if (justSaved) R.string.widget_saved else R.string.widget_save),
                onClick = onSave,
                enabled = dirty,
                icon = if (justSaved) Icons.Rounded.Check else null,
            )
        }
    }
}
