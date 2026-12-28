package io.ente.space.ui

import androidx.annotation.StringRes
import androidx.compose.animation.BoundsTransform
import androidx.compose.animation.ExperimentalSharedTransitionApi
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.LocalIndication
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.InteractionSource
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.Send
import androidx.compose.material.icons.rounded.Delete
import androidx.compose.material.icons.rounded.Favorite
import androidx.compose.material.icons.rounded.FavoriteBorder
import androidx.compose.material.icons.rounded.Lock
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.material3.pulltorefresh.rememberPullToRefreshState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.PathBuilder
import androidx.compose.ui.graphics.vector.path
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.ente.space.Load
import io.ente.space.Pictures
import io.ente.space.R
import io.ente.space.SpaceApp
import io.ente.space.SpaceModel
import io.ente.space.SpacePerson
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

private const val Settling = 120L

private val pictures: Pictures
    @Composable get() = (LocalContext.current.applicationContext as SpaceApp).pictures

@Composable
fun SpacePhoto(
    id: String,
    modifier: Modifier = Modifier,
    description: String? = null,
    alignment: Alignment = Alignment.Center,
    onGone: () -> Unit = {},
) {
    val pictures = pictures
    var box by remember { mutableStateOf(IntSize.Zero) }
    var picture by remember(id) { mutableStateOf(pictures.cached(id)) }
    val shown = remember(id) { Animatable(if (picture == null) 0f else 1f) }
    val isCovered by remember(id) { derivedStateOf { shown.value == 1f } }
    LaunchedEffect(id, box, pictures.round) {
        if (box == IntSize.Zero) return@LaunchedEffect
        // A photo that is being opened grows on every frame, so sharpen it once it has stopped.
        if (picture != null && !pictures.covers(id, box)) delay(Settling)
        pictures.load(id, box)?.let { picture = it }
        if (pictures.isGone(id)) onGone()
    }
    LaunchedEffect(id, picture == null) {
        if (picture != null) shown.animateTo(1f, SpaceMotion.fade())
    }
    val spoken =
        if (description == null) Modifier
        else
            Modifier.semantics {
                contentDescription = description
                role = Role.Image
            }
    Box(modifier.then(spoken).background(Ink.raised).onSizeChanged { box = it }) {
        if (!isCovered) {
            pictures.placeholder(id)?.let {
                Image(
                    it,
                    contentDescription = null,
                    modifier = Modifier.matchParentSize(),
                    alignment = alignment,
                    contentScale = ContentScale.Crop,
                )
            }
        }
        picture?.let {
            Image(
                it,
                contentDescription = null,
                modifier = Modifier.matchParentSize().graphicsLayer { alpha = shown.value },
                alignment = alignment,
                contentScale = ContentScale.Crop,
            )
        }
    }
}

@Composable
fun photoAspect(id: String, known: Float? = null): Float {
    return known ?: pictures.aspect(id)
}

fun printAspect(aspect: Float): Float = aspect.coerceIn(0.72f, 1.6f)

@Composable
fun PersonFace(
    person: SpacePerson,
    size: Dp,
    modifier: Modifier = Modifier,
    ring: Color? = null,
) {
    Box(modifier, contentAlignment = Alignment.Center) {
        val inset = Modifier.padding(if (ring != null) Gap.xs else 0.dp)
        if (person.avatar.isEmpty())
            LetterFace(if (person.isStranger) person.username else person.name, size, inset)
        else SpacePhoto(person.avatar, inset.size(size).clip(CircleShape))
        if (ring != null) Box(Modifier.size(size + 10.dp).border(2.5.dp, ring, CircleShape))
    }
}

@Composable
fun LetterFace(name: String, size: Dp, modifier: Modifier = Modifier) {
    Box(
        modifier
            .size(size)
            .clip(CircleShape)
            .background(Ink.lifted)
            .border(1.dp, Ink.line, CircleShape),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            initial(name),
            style = SpaceType.title.copy(fontSize = (size.value * 0.4f).sp),
            color = Ink.paper,
        )
    }
}

// An emoji can take two characters.
internal fun initial(name: String): String =
    name.take(if (name.firstOrNull()?.isHighSurrogate() == true) 2 else 1).uppercase()

@Composable
fun PersonName(
    person: SpacePerson,
    model: SpaceModel,
    modifier: Modifier = Modifier,
    style: TextStyle = SpaceType.name,
    color: Color = Ink.paper,
    saysYou: Boolean = true,
) {
    Row(modifier, horizontalArrangement = Arrangement.spacedBy(Gap.xs)) {
        Text(
            if (saysYou && person.id == model.me.id) stringResource(R.string.common_you)
            else person.name,
            modifier = Modifier.alignByBaseline(),
            style = style,
            color = color,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
        if (model.isNamesake(person)) {
            Text(
                "@${person.username}",
                modifier = Modifier.alignByBaseline(),
                style = SpaceType.small,
                color = Ink.dust,
                maxLines = 1,
            )
        }
    }
}

fun Modifier.pressScale(source: InteractionSource, pressed: Float = 0.95f): Modifier = composed {
    val isPressed by source.collectIsPressedAsState()
    val scale by
        animateFloatAsState(if (isPressed) pressed else 1f, SpaceMotion.pop(), label = "press")
    graphicsLayer {
        scaleX = scale
        scaleY = scale
    }
}

fun Modifier.screenSurface(color: Color = Ink.canvas): Modifier =
    fillMaxSize().background(color).pointerInput(Unit) {}

@Composable
fun SpaceButton(
    text: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    container: Color = Ink.paper,
    ink: Color = Ink.canvas,
    icon: ImageVector? = null,
    busy: Boolean = false,
) {
    val source = remember { MutableInteractionSource() }
    val pressed by source.collectIsPressedAsState()
    val corner by
        animateDpAsState(
            if (pressed) Corner.sm else Corner.xl,
            SpaceMotion.pop(),
            label = "buttonCorner",
        )
    val fill by animateColorAsState(if (enabled) container else Ink.lifted, label = "buttonFill")
    val tint = if (enabled) ink else Ink.faint
    Row(
        modifier
            .heightIn(min = 56.dp)
            .clip(RoundedCornerShape(corner))
            .background(fill)
            .clickable(
                interactionSource = source,
                indication = LocalIndication.current,
                enabled = enabled && !busy,
                role = Role.Button,
                onClick = onClick,
            )
            .padding(horizontal = Gap.xl),
        horizontalArrangement = Arrangement.Center,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (busy) {
            WaitingSquiggle(28.dp, 8.dp, tint, waves = 2)
            Spacer(Modifier.width(Gap.sm))
        } else if (icon != null) {
            Icon(icon, contentDescription = null, modifier = Modifier.size(20.dp), tint = tint)
            Spacer(Modifier.width(Gap.sm))
        }
        Text(
            text,
            Modifier.weight(1f, fill = false).padding(vertical = Gap.sm),
            style = SpaceType.name,
            color = tint,
            textAlign = TextAlign.Center,
            maxLines = 2,
        )
    }
}

@Composable
fun SpaceIconButton(
    icon: ImageVector,
    description: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    container: Color = Ink.lifted,
    tint: Color = Ink.paper,
) {
    val source = remember { MutableInteractionSource() }
    Box(
        modifier
            .size(48.dp)
            .pressScale(source, 0.9f)
            .clip(CircleShape)
            .background(container)
            .clickable(
                interactionSource = source,
                indication = LocalIndication.current,
                role = Role.Button,
                onClick = onClick,
            ),
        contentAlignment = Alignment.Center,
    ) {
        Icon(icon, contentDescription = description, modifier = Modifier.size(22.dp), tint = tint)
    }
}

@Composable
fun LikeButton(
    liked: Boolean,
    count: Int,
    onToggle: () -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
) {
    val haptics = LocalHaptics.current
    val tint by animateColorAsState(if (liked) Ink.ember else Ink.paper, label = "likeTint")
    val description =
        when {
            count > 0 -> pluralStringResource(R.plurals.common_likes, count, count)
            liked -> stringResource(R.string.common_liked)
            else -> stringResource(R.string.common_not_liked)
        }
    Row(
        modifier
            .clip(CircleShape)
            .clickable(
                enabled = enabled,
                role = Role.Button,
                onClickLabel =
                    stringResource(if (liked) R.string.common_unlike else R.string.common_like),
            ) {
                haptics.tap()
                onToggle()
            }
            .semantics { contentDescription = description }
            .padding(end = if (count > 0) Gap.md else 0.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(
            Modifier.size(48.dp).clip(CircleShape).background(Ink.lifted),
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                if (liked) Icons.Rounded.Favorite else Icons.Rounded.FavoriteBorder,
                contentDescription = null,
                modifier = Modifier.size(22.dp),
                tint = tint,
            )
        }
        if (count > 0) {
            Text(
                count.toString(),
                modifier = Modifier.padding(start = Gap.sm),
                style = SpaceType.label,
                color = Ink.paper,
            )
        }
    }
}

@Composable
fun AudienceTag(audience: Audience, text: String, modifier: Modifier = Modifier) {
    Row(
        modifier,
        horizontalArrangement = Arrangement.spacedBy(Gap.xs),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(
            if (audience == Audience.OnlyYou) Icons.Rounded.Lock else SpaceIcons.People,
            contentDescription = null,
            modifier = Modifier.size(14.dp),
            tint = audience.tint,
        )
        Text(text, style = SpaceType.small, color = audience.tint)
    }
}

@Composable
fun AudienceField(
    value: String,
    onValueChange: (String) -> Unit,
    audience: Audience,
    placeholder: String,
    onSend: () -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
) {
    val tint by animateColorAsState(audience.tint, label = "audienceTint")
    val ready = enabled && value.isNotBlank()
    val shape = SpaceShape.xl
    Row(
        modifier
            .fillMaxWidth()
            .clip(shape)
            .background(Ink.lifted)
            .border(1.5.dp, tint.copy(alpha = 0.65f), shape)
            .padding(start = Gap.lg, top = Gap.xs, end = Gap.xs, bottom = Gap.xs),
        verticalAlignment = Alignment.Bottom,
    ) {
        Box(Modifier.weight(1f).padding(vertical = Gap.md)) {
            if (value.isEmpty()) Hint(placeholder, SpaceType.prose, Ink.dust)
            BasicTextField(
                value = value,
                onValueChange = { onValueChange(capped(it)) },
                modifier = Modifier.fillMaxWidth().semantics { contentDescription = placeholder },
                textStyle = SpaceType.prose.copy(color = Ink.paper),
                keyboardOptions =
                    KeyboardOptions(capitalization = KeyboardCapitalization.Sentences),
                maxLines = 4,
                cursorBrush = SolidColor(tint),
            )
        }
        Box(
            Modifier.size(48.dp)
                .padding(Gap.xs)
                .clip(CircleShape)
                .background(if (ready) tint else Ink.faint)
                .clickable(enabled = ready, role = Role.Button, onClick = onSend),
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                Icons.AutoMirrored.Rounded.Send,
                contentDescription = stringResource(R.string.common_send),
                modifier = Modifier.size(20.dp),
                tint = audience.onTint,
            )
        }
    }
}

// What a field is for, which the field itself says to a screen reader even when it is not empty.
@Composable
internal fun Hint(text: String, style: TextStyle, color: Color) {
    Text(text, Modifier.clearAndSetSemantics {}, style = style, color = color)
}

@Composable
fun Squiggle(
    modifier: Modifier = Modifier,
    color: Color = Ink.dust,
    progress: Float = 1f,
    waves: Int = 5,
    stroke: Dp = 3.dp,
) {
    Canvas(modifier) {
        val path = Path()
        val step = size.width / (waves * 2)
        val mid = size.height / 2f
        val reach = size.height * 2f / 3f
        var x = 0f
        var up = true
        path.moveTo(0f, mid)
        while (x < size.width - 0.5f) {
            val next = min(x + step, size.width)
            val peak = if (up) mid - reach else mid + reach
            path.cubicTo(x + (next - x) / 3f, peak, x + (next - x) * 2f / 3f, peak, next, mid)
            x = next
            up = !up
        }
        val line = stroke.toPx()
        clipRect(
            left = -line,
            top = -line,
            right = (size.width + line) * progress.coerceIn(0f, 1f),
            bottom = size.height + line,
        ) {
            drawPath(path, color, style = Stroke(line, cap = StrokeCap.Round))
        }
    }
}

private val Wander =
    infiniteRepeatable<Float>(tween(900, easing = LinearEasing), RepeatMode.Reverse)

@Composable
fun WaitingSquiggle(
    width: Dp = 120.dp,
    height: Dp = 14.dp,
    color: Color = Ink.accent,
    waves: Int = 5,
) {
    val drawn by rememberInfiniteTransition(label = "waiting").animateFloat(0f, 1f, Wander, "line")
    Squiggle(Modifier.size(width, height), color, drawn, waves)
}

@Composable
fun LoadNote(
    load: Load,
    @StringRes failed: Int,
    onRetry: () -> Unit,
    modifier: Modifier = Modifier,
) {
    Column(
        modifier.fillMaxWidth().padding(Gap.xl),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(Gap.md),
    ) {
        if (load == Load.Failed) {
            Text(stringResource(failed), style = SpaceType.label, color = Ink.dust)
            TextAction(stringResource(R.string.common_try_again), onRetry)
        } else {
            WaitingSquiggle()
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun RefreshBox(model: SpaceModel, content: @Composable () -> Unit) {
    val scope = rememberCoroutineScope()
    val pull = rememberPullToRefreshState()
    var refreshing by remember { mutableStateOf(false) }
    PullToRefreshBox(
        isRefreshing = refreshing,
        onRefresh = {
            scope.launch {
                refreshing = true
                // The box hides its mark when it sees a refresh end, so it first has to see it
                // begin.
                withFrameNanos {}
                model.pullToRefresh()?.join()
                refreshing = false
            }
        },
        state = pull,
        indicator = {
            Box(
                Modifier.align(Alignment.TopCenter)
                    .statusBarsPadding()
                    .graphicsLayer {
                        val reach = pull.distanceFraction.coerceIn(0f, 1f)
                        alpha = reach
                        translationY = size.height * (reach - 1f)
                    }
                    .clip(CircleShape)
                    .background(Ink.lifted)
                    .padding(horizontal = Gap.xl, vertical = Gap.lg)
            ) {
                if (refreshing) WaitingSquiggle()
                else
                    Squiggle(
                        Modifier.size(width = 120.dp, height = 14.dp),
                        Ink.accent,
                        pull.distanceFraction,
                    )
            }
        },
    ) {
        content()
    }
}

@Composable
fun RemoveMenu(
    open: Boolean,
    label: String,
    onDismiss: () -> Unit,
    onRemove: () -> Unit,
) {
    DropdownMenu(
        expanded = open,
        onDismissRequest = onDismiss,
        modifier = Modifier.background(Ink.lifted),
    ) {
        DropdownMenuItem(
            text = { Text(label, style = SpaceType.label, color = Ink.ember) },
            onClick = {
                onDismiss()
                onRemove()
            },
            leadingIcon = {
                Icon(Icons.Rounded.Delete, contentDescription = null, tint = Ink.ember)
            },
        )
    }
}

@Composable
fun RemoveDialog(
    title: String,
    body: String,
    keep: String,
    onDismiss: () -> Unit,
    onRemove: () -> Unit,
) {
    AlertDialog(
        onDismissRequest = onDismiss,
        confirmButton = {
            TextButton(
                onClick = {
                    onDismiss()
                    onRemove()
                }
            ) {
                Text(
                    stringResource(R.string.common_remove),
                    style = SpaceType.label,
                    color = Ink.ember,
                )
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) {
                Text(keep, style = SpaceType.label, color = Ink.paper)
            }
        },
        title = { Text(title, style = SpaceType.title) },
        text = { Text(body, style = SpaceType.prose) },
        containerColor = Ink.lifted,
        titleContentColor = Ink.paper,
        textContentColor = Ink.dust,
    )
}

private val HeartFlight = tween<Float>(900, easing = LinearEasing)

internal data class HeartBurst(val id: Long, val at: Offset)

@Stable
class HeartBursts {
    internal val items = mutableStateListOf<HeartBurst>()
    private var next = 0L

    fun pop(at: Offset) {
        items += HeartBurst(next++, at)
    }
}

@Composable
fun HeartBurstLayer(bursts: HeartBursts, modifier: Modifier = Modifier, sparks: Int = 6) {
    Box(modifier) {
        bursts.items.forEach { burst ->
            key(burst.id) {
                val time = remember { Animatable(0f) }
                LaunchedEffect(Unit) {
                    time.animateTo(1f, HeartFlight)
                    bursts.items.remove(burst)
                }
                HeartGlyphs(burst.at, time.value, sparks)
            }
        }
    }
}

@Composable
private fun HeartGlyphs(at: Offset, time: Float, sparks: Int) {
    val grow = (time / 0.22f).coerceAtMost(1f)
    val overshoot = 1f + 0.22f * sin(grow * PI.toFloat())
    val fade = 1f - ((time - 0.55f) / 0.45f).coerceIn(0f, 1f)
    val big = 96.dp
    Icon(
        Icons.Rounded.Favorite,
        contentDescription = null,
        modifier =
            Modifier.offset { IntOffset(at.x.roundToInt(), at.y.roundToInt()) }
                .size(big)
                .graphicsLayer {
                    translationX = -size.width / 2f
                    translationY = -size.height / 2f - 60.dp.toPx() * (1f - fade)
                    scaleX = grow * overshoot
                    scaleY = grow * overshoot
                    alpha = fade
                },
        tint = Ink.ember,
    )
    repeat(sparks) { i ->
        val angle = (i * 60f + 20f) * PI.toFloat() / 180f
        Icon(
            Icons.Rounded.Favorite,
            contentDescription = null,
            modifier =
                Modifier.offset { IntOffset(at.x.roundToInt(), at.y.roundToInt()) }
                    .size(18.dp)
                    .graphicsLayer {
                        val reach = 86.dp.toPx() * (1f - (1f - time) * (1f - time))
                        translationX = -size.width / 2f + cos(angle) * reach
                        translationY = -size.height / 2f + sin(angle) * reach
                        alpha = (1f - time) * grow
                    },
            tint = if (i % 2 == 0) Ink.ember else Ink.accent,
        )
    }
}

@Composable
fun CarouselDots(count: Int, index: Int, modifier: Modifier = Modifier) {
    val description = stringResource(R.string.common_photo_position, index + 1, count)
    Row(
        modifier
            .clip(CircleShape)
            .background(Ink.scrim)
            .padding(horizontal = Gap.sm, vertical = Gap.xs)
            .semantics { contentDescription = description },
        horizontalArrangement = Arrangement.spacedBy(Gap.xs),
    ) {
        repeat(count) { i ->
            val width by animateDpAsState(if (i == index) 16.dp else 6.dp, label = "dot")
            Box(
                Modifier.size(width, 6.dp)
                    .clip(CircleShape)
                    .background(Ink.onPhoto.copy(alpha = if (i == index) 0.95f else 0.45f))
            )
        }
    }
}

@Composable
fun VideoBadge(modifier: Modifier = Modifier) {
    Box(
        modifier.size(28.dp).clip(CircleShape).background(Ink.scrim),
        contentAlignment = Alignment.Center,
    ) {
        Icon(
            Icons.Rounded.PlayArrow,
            contentDescription = stringResource(R.string.common_video),
            modifier = Modifier.size(16.dp),
            tint = Ink.onPhoto,
        )
    }
}

@OptIn(ExperimentalSharedTransitionApi::class)
private val PhotoBounds = BoundsTransform { _, _ -> SpaceMotion.lift() }

@OptIn(ExperimentalSharedTransitionApi::class)
fun Modifier.sharedPhoto(postId: String): Modifier = composed {
    val shared = LocalSharedScope.current ?: return@composed this
    val nav = LocalSpaceNav.current
    val opened = LocalPostScope.current
    with(shared) {
        val state = rememberSharedContentState(key = "photo-$postId")
        if (opened != null) {
            this@composed.sharedElement(
                state,
                opened,
                boundsTransform = PhotoBounds,
                // The wall stays behind an open post, and as long as it has the same photo Compose
                // would draw this one over everything, the bar it scrolls under included.
                renderInOverlayDuringTransition =
                    opened.transition.currentState != opened.transition.targetState,
            )
        } else {
            this@composed.sharedElementWithCallerManagedVisibility(
                state,
                nav.postId != postId,
                boundsTransform = PhotoBounds,
            )
        }
    }
}

object SpaceIcons {
    val People: ImageVector by lazy {
        glyph("People") {
            moveTo(9f, 4.5f)
            arcToRelative(3.5f, 3.5f, 0f, true, false, 0f, 7f)
            arcToRelative(3.5f, 3.5f, 0f, true, false, 0f, -7f)
            close()
            moveTo(2f, 19f)
            curveToRelative(0f, -3.1f, 3.1f, -5f, 7f, -5f)
            reflectiveCurveToRelative(7f, 1.9f, 7f, 5f)
            verticalLineToRelative(1f)
            horizontalLineTo(2f)
            close()
            moveTo(17f, 6f)
            arcToRelative(3f, 3f, 0f, true, false, 0f, 6f)
            arcToRelative(3f, 3f, 0f, true, false, 0f, -6f)
            close()
            moveTo(17.6f, 14.1f)
            curveToRelative(2.6f, 0.4f, 4.4f, 2f, 4.4f, 4.4f)
            verticalLineTo(20f)
            horizontalLineToRelative(-4f)
            verticalLineToRelative(-1f)
            curveToRelative(0f, -1.9f, -0.9f, -3.6f, -2.3f, -4.7f)
            close()
        }
    }

    val AddPerson: ImageVector by lazy {
        glyph("AddPerson") {
            moveTo(9f, 4.5f)
            arcToRelative(3.5f, 3.5f, 0f, true, false, 0f, 7f)
            arcToRelative(3.5f, 3.5f, 0f, true, false, 0f, -7f)
            close()
            moveTo(2f, 19f)
            curveToRelative(0f, -3.1f, 3.1f, -5f, 7f, -5f)
            reflectiveCurveToRelative(7f, 1.9f, 7f, 5f)
            verticalLineToRelative(1f)
            horizontalLineTo(2f)
            close()
            moveTo(18f, 6f)
            horizontalLineToRelative(2f)
            verticalLineToRelative(3f)
            horizontalLineToRelative(3f)
            verticalLineToRelative(2f)
            horizontalLineToRelative(-3f)
            verticalLineToRelative(3f)
            horizontalLineToRelative(-2f)
            verticalLineToRelative(-3f)
            horizontalLineToRelative(-3f)
            verticalLineToRelative(-2f)
            horizontalLineToRelative(3f)
            close()
        }
    }

    val SoundOn: ImageVector by lazy {
        glyph("SoundOn") {
            speaker()
            moveTo(16f, 8f)
            curveToRelative(1.7f, 0.8f, 2.8f, 2.3f, 2.8f, 4f)
            reflectiveCurveToRelative(-1.1f, 3.2f, -2.8f, 4f)
            close()
        }
    }

    val SoundOff: ImageVector by lazy {
        glyph("SoundOff") {
            speaker()
            moveTo(15.5f, 10f)
            lineToRelative(1f, -1f)
            lineToRelative(2f, 2f)
            lineToRelative(2f, -2f)
            lineToRelative(1f, 1f)
            lineToRelative(-2f, 2f)
            lineToRelative(2f, 2f)
            lineToRelative(-1f, 1f)
            lineToRelative(-2f, -2f)
            lineToRelative(-2f, 2f)
            lineToRelative(-1f, -1f)
            lineToRelative(2f, -2f)
            close()
        }
    }

    val Chat: ImageVector by lazy {
        glyph("Chat") {
            moveTo(6f, 4f)
            horizontalLineToRelative(12f)
            arcToRelative(3f, 3f, 0f, false, true, 3f, 3f)
            verticalLineToRelative(7f)
            arcToRelative(3f, 3f, 0f, false, true, -3f, 3f)
            horizontalLineToRelative(-8f)
            lineToRelative(-4f, 3.5f)
            verticalLineToRelative(-3.5f)
            arcToRelative(3f, 3f, 0f, false, true, -3f, -3f)
            verticalLineTo(7f)
            arcToRelative(3f, 3f, 0f, false, true, 3f, -3f)
            close()
        }
    }

    val Widgets: ImageVector by lazy {
        glyph("Widgets") {
            tile(3f, 3f, 8f, 2.2f)
            tile(13f, 3f, 8f, 2.2f)
            tile(3f, 13f, 8f, 2.2f)
            tile(13f, 13f, 8f, 2.2f)
        }
    }

    val Album: ImageVector by lazy {
        glyph("Album") {
            tile(3f, 7f, 14f, 3f)
            moveTo(8f, 3f)
            horizontalLineToRelative(10f)
            arcToRelative(3f, 3f, 0f, false, true, 3f, 3f)
            verticalLineToRelative(10f)
            arcToRelative(1f, 1f, 0f, false, true, -2f, 0f)
            verticalLineTo(6f)
            arcToRelative(1f, 1f, 0f, false, false, -1f, -1f)
            horizontalLineTo(8f)
            arcToRelative(1f, 1f, 0f, false, true, 0f, -2f)
            close()
        }
    }
}

private fun glyph(name: String, block: PathBuilder.() -> Unit): ImageVector =
    ImageVector.Builder(
            name = name,
            defaultWidth = 24.dp,
            defaultHeight = 24.dp,
            viewportWidth = 24f,
            viewportHeight = 24f,
        )
        .apply { path(fill = SolidColor(Color.Black), pathBuilder = block) }
        .build()

private fun PathBuilder.speaker() {
    moveTo(3f, 9f)
    horizontalLineToRelative(4f)
    lineToRelative(6f, -5f)
    verticalLineToRelative(16f)
    lineToRelative(-6f, -5f)
    horizontalLineToRelative(-4f)
    close()
}

private fun PathBuilder.tile(x: Float, y: Float, side: Float, r: Float) {
    val edge = side - 2 * r
    moveTo(x + r, y)
    horizontalLineToRelative(edge)
    arcToRelative(r, r, 0f, false, true, r, r)
    verticalLineToRelative(edge)
    arcToRelative(r, r, 0f, false, true, -r, r)
    horizontalLineToRelative(-edge)
    arcToRelative(r, r, 0f, false, true, -r, -r)
    verticalLineToRelative(-edge)
    arcToRelative(r, r, 0f, false, true, r, -r)
    close()
}
