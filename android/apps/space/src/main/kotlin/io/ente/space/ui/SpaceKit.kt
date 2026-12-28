package io.ente.space.ui

import android.graphics.SurfaceTexture
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaPlayer
import android.os.Build
import android.view.HapticFeedbackConstants
import android.view.Surface
import android.view.TextureView
import android.view.View
import androidx.annotation.StringRes
import androidx.compose.animation.animateColorAsState
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.Send
import androidx.compose.material.icons.rounded.Delete
import androidx.compose.material.icons.rounded.Favorite
import androidx.compose.material.icons.rounded.FavoriteBorder
import androidx.compose.material.icons.rounded.Lock
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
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
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.compose.LifecycleStartEffect
import io.ente.space.Load
import io.ente.space.Pictures
import io.ente.space.R
import io.ente.space.SpaceApp
import io.ente.space.SpaceModel
import io.ente.space.avatar
import io.ente.space.bindings.Person
import io.ente.space.displayName
import io.ente.space.isStranger
import java.io.IOException
import kotlinx.coroutines.delay

class SpaceHaptics(private val view: View) {
    fun tick() = view.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)

    fun tap() = view.performHapticFeedback(HapticFeedbackConstants.CONTEXT_CLICK)

    fun hold() = view.performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)

    fun success() =
        view.performHapticFeedback(
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) HapticFeedbackConstants.CONFIRM
            else HapticFeedbackConstants.CONTEXT_CLICK
        )

    fun warning() =
        view.performHapticFeedback(
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) HapticFeedbackConstants.REJECT
            else HapticFeedbackConstants.LONG_PRESS
        )

    fun heart() {
        tap()
        view.postDelayed({ success() }, 90)
    }
}

val LocalHaptics = staticCompositionLocalOf<SpaceHaptics> { error("SpaceRoot provides haptics") }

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
    val store = pictures
    var box by remember { mutableStateOf(IntSize.Zero) }
    var picture by remember(id) { mutableStateOf(store.cached(id)) }
    LaunchedEffect(id, box, store.round) {
        if (box == IntSize.Zero) return@LaunchedEffect
        if (picture != null && !store.covers(id, box)) delay(120)
        store.load(id, box)?.let { picture = it }
        if (store.isGone(id)) onGone()
    }
    val spoken =
        if (description == null) Modifier
        else
            Modifier.semantics {
                contentDescription = description
                role = Role.Image
            }
    Box(modifier.then(spoken).background(Ink.raised).onSizeChanged { box = it }) {
        if (picture == null) {
            store.placeholder(id)?.let {
                Image(
                    it,
                    contentDescription = null,
                    modifier = Modifier.matchParentSize(),
                    alignment = alignment,
                    contentScale = ContentScale.Crop,
                )
            }
        } else {
            picture?.let {
                Image(
                    it,
                    contentDescription = null,
                    modifier = Modifier.matchParentSize(),
                    alignment = alignment,
                    contentScale = ContentScale.Crop,
                )
            }
        }
    }
}

@Composable fun photoAspect(id: String, known: Float? = null): Float = known ?: pictures.aspect(id)

fun printAspect(aspect: Float): Float = aspect.coerceIn(0.72f, 1.6f)

@Composable
fun PersonFace(
    person: Person,
    size: Dp,
    modifier: Modifier = Modifier,
    ring: Color? = null,
) {
    Box(modifier, contentAlignment = Alignment.Center) {
        val inset = Modifier.padding(if (ring != null) Gap.xs else 0.dp)
        if (person.avatar.isEmpty()) {
            val source = if (person.isStranger) person.username else person.displayName
            val initial =
                source
                    .take(if (source.firstOrNull()?.isHighSurrogate() == true) 2 else 1)
                    .uppercase()
            Box(
                inset
                    .size(size)
                    .clip(CircleShape)
                    .background(if (person.isStranger) Ink.raised else Ink.lifted)
                    .border(1.dp, Ink.line, CircleShape),
                contentAlignment = Alignment.Center,
            ) {
                Text(
                    initial,
                    style = SpaceType.title.copy(fontSize = (size.value * 0.4f).sp),
                    color = if (person.isStranger) Ink.dust else Ink.paper,
                )
            }
        } else {
            SpacePhoto(person.avatar, inset.size(size).clip(CircleShape))
        }
        if (ring != null) Box(Modifier.size(size + 10.dp).border(2.5.dp, ring, CircleShape))
    }
}

@Composable
fun PersonName(
    person: Person,
    model: SpaceModel,
    modifier: Modifier = Modifier,
    style: TextStyle = SpaceType.name,
    color: Color = Ink.paper,
    saysYou: Boolean = true,
) {
    Row(modifier, horizontalArrangement = Arrangement.spacedBy(Gap.xs)) {
        Text(
            if (saysYou && person.id == model.me.id) stringResource(R.string.common_you)
            else person.displayName,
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

@Composable
fun TopBar(
    icon: ImageVector,
    label: String,
    onLeave: () -> Unit,
    middle: @Composable RowScope.() -> Unit = { Spacer(Modifier.weight(1f)) },
    actions: @Composable RowScope.() -> Unit = {},
) {
    Row(
        Modifier.fillMaxWidth()
            .padding(horizontal = SpaceMetrics.margin, vertical = Gap.sm)
            .height(48.dp),
        horizontalArrangement = Arrangement.spacedBy(Gap.sm),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        SpaceIconButton(icon, label, onLeave)
        middle()
        actions()
    }
}

@Composable
fun RowScope.BarTitle(text: String) {
    Text(
        text,
        modifier = Modifier.weight(1f).padding(start = Gap.xs).semantics { heading() },
        style = SpaceType.title,
        maxLines = 1,
        overflow = TextOverflow.Ellipsis,
    )
}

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
    val fill by animateColorAsState(if (enabled) container else Ink.lifted, label = "buttonFill")
    val tint = if (enabled) ink else Ink.faint
    Row(
        modifier
            .heightIn(min = 52.dp)
            .clip(CircleShape)
            .background(fill)
            .clickable(enabled = enabled && !busy, role = Role.Button, onClick = onClick)
            .padding(horizontal = Gap.xl),
        horizontalArrangement = Arrangement.Center,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (busy) {
            CircularProgressIndicator(Modifier.size(18.dp), color = tint, strokeWidth = 2.dp)
            Spacer(Modifier.width(Gap.sm))
        } else if (icon != null) {
            Icon(icon, contentDescription = null, modifier = Modifier.size(20.dp), tint = tint)
            Spacer(Modifier.width(Gap.sm))
        }
        Text(
            text,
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
    enabled: Boolean = true,
    container: Color = Ink.lifted,
    tint: Color = Ink.paper,
) {
    Box(
        modifier
            .size(48.dp)
            .clip(CircleShape)
            .background(container)
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick),
        contentAlignment = Alignment.Center,
    ) {
        Icon(
            icon,
            contentDescription = description,
            modifier = Modifier.size(22.dp),
            tint = if (enabled) tint else Ink.faint,
        )
    }
}

@Composable
fun TextAction(
    text: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    tint: Color = Ink.paper,
) {
    Box(
        modifier
            .heightIn(min = 44.dp)
            .clip(CircleShape)
            .background(Ink.lifted)
            .clickable(role = Role.Button, onClick = onClick)
            .padding(horizontal = Gap.lg),
        contentAlignment = Alignment.Center,
    ) {
        Text(text, style = SpaceType.label, color = tint, maxLines = 1)
    }
}

data class SegmentOption<T>(
    val value: T,
    val label: String,
    val icon: ImageVector? = null,
    val tint: Color = Ink.paper,
    val onTint: Color = Ink.canvas,
    val badge: Int = 0,
)

@Composable
fun <T> SegmentedPill(
    selected: T,
    options: List<SegmentOption<T>>,
    onSelect: (T) -> Unit,
    modifier: Modifier = Modifier,
) {
    val haptics = LocalHaptics.current
    Row(
        modifier.clip(CircleShape).background(Ink.lifted).padding(Gap.xs).selectableGroup(),
        horizontalArrangement = Arrangement.spacedBy(Gap.xs),
    ) {
        options.forEach { option ->
            val isSelected = option.value == selected
            val fill by
                animateColorAsState(
                    if (isSelected) option.tint else Color.Transparent,
                    label = "segFill",
                )
            val ink by
                animateColorAsState(if (isSelected) option.onTint else Ink.dust, label = "segInk")
            Row(
                Modifier.weight(1f)
                    .height(44.dp)
                    .clip(CircleShape)
                    .background(fill)
                    .selectable(selected = isSelected, role = Role.RadioButton) {
                        if (!isSelected) {
                            haptics.tick()
                            onSelect(option.value)
                        }
                    }
                    .padding(horizontal = Gap.md),
                horizontalArrangement = Arrangement.spacedBy(Gap.xs, Alignment.CenterHorizontally),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                if (option.icon != null) {
                    Box {
                        Icon(option.icon, null, Modifier.size(16.dp), tint = ink)
                        if (option.badge > 0) {
                            Box(
                                Modifier.align(Alignment.TopEnd)
                                    .size(8.dp)
                                    .clip(CircleShape)
                                    .background(Ink.violet)
                            )
                        }
                    }
                }
                Text(option.label, style = SpaceType.label, color = ink, maxLines = 1)
            }
        }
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
            .clickable(enabled = enabled, role = Role.Button) {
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
                Modifier.padding(start = Gap.sm),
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
    Row(
        modifier
            .fillMaxWidth()
            .clip(SpaceShape.xl)
            .background(Ink.lifted)
            .border(1.5.dp, tint.copy(alpha = 0.65f), SpaceShape.xl)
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

@Composable
internal fun Hint(text: String, style: TextStyle, color: Color) {
    Text(text, Modifier.clearAndSetSemantics {}, style = style, color = color)
}

@Composable
fun LoadNote(
    load: Load,
    @StringRes failed: Int,
    onRetry: () -> Unit,
    modifier: Modifier = Modifier,
) {
    Row(
        modifier.fillMaxWidth().padding(Gap.lg),
        horizontalArrangement = Arrangement.spacedBy(Gap.md, Alignment.CenterHorizontally),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (load == Load.Failed) {
            Text(stringResource(failed), style = SpaceType.label, color = Ink.dust)
            TextAction(stringResource(R.string.common_try_again), onRetry)
        } else {
            CircularProgressIndicator(Modifier.size(24.dp), color = Ink.dust, strokeWidth = 2.5.dp)
        }
    }
}

@Composable
fun RemoveMenu(open: Boolean, label: String, onDismiss: () -> Unit, onRemove: () -> Unit) {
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
            Box(
                Modifier.size(if (i == index) 16.dp else 6.dp, 6.dp)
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

fun Modifier.screenSurface(color: Color = Ink.canvas): Modifier =
    background(color).pointerInput(Unit) {}

@Composable
fun MediaPlayerSurface(
    setSource: (MediaPlayer) -> Unit,
    onError: () -> Unit,
    muted: Boolean,
    requestAudioFocus: Boolean,
    modifier: Modifier = Modifier,
    onPrepared: (MediaPlayer) -> Unit = {},
    onVideoSize: (Int, Int) -> Unit = { _, _ -> },
    onCompletion: () -> Unit = {},
    effectKey: Any = Unit,
    activeLoop: (suspend (MediaPlayer) -> Unit)? = null,
) {
    val context = LocalContext.current
    val audio = remember(context) { context.getSystemService(AudioManager::class.java) }
    val player = remember { MediaPlayer() }
    val focus = remember {
        AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT).build()
    }
    val preparedCb by rememberUpdatedState(onPrepared)
    val sizeCb by rememberUpdatedState(onVideoSize)
    val doneCb by rememberUpdatedState(onCompletion)
    val errorCb by rememberUpdatedState(onError)
    val sourceCb by rememberUpdatedState(setSource)
    var isPrepared by remember { mutableStateOf(false) }
    var isVisible by remember { mutableStateOf(false) }

    DisposableEffect(Unit) {
        player.setOnVideoSizeChangedListener { _, w, h -> sizeCb(w, h) }
        player.setOnPreparedListener {
            isPrepared = true
            preparedCb(it)
        }
        player.setOnCompletionListener { doneCb() }
        player.setOnErrorListener { _, _, _ ->
            isPrepared = false
            errorCb()
            true
        }
        try {
            sourceCb(player)
            player.prepareAsync()
        } catch (_: IOException) {
            errorCb()
        }
        onDispose {
            player.release()
            audio.abandonAudioFocusRequest(focus)
        }
    }
    LifecycleStartEffect(Unit) {
        isVisible = true
        onStopOrDispose {
            isVisible = false
            if (activeLoop == null) doneCb()
        }
    }
    LaunchedEffect(muted, requestAudioFocus, isVisible) {
        val vol = if (muted) 0f else 1f
        player.setVolume(vol, vol)
        if (!muted && requestAudioFocus && isVisible) {
            audio.requestAudioFocus(focus)
        } else {
            audio.abandonAudioFocusRequest(focus)
        }
    }
    if (activeLoop != null) {
        LaunchedEffect(isPrepared, isVisible, effectKey) {
            if (isPrepared && isVisible) activeLoop(player)
            else if (isPrepared && player.isPlaying) player.pause()
        }
    }
    AndroidView(
        factory = { ctx ->
            TextureView(ctx).apply {
                isOpaque = false
                surfaceTextureListener =
                    object : TextureView.SurfaceTextureListener {
                        override fun onSurfaceTextureAvailable(t: SurfaceTexture, w: Int, h: Int) =
                            player.setSurface(Surface(t))

                        override fun onSurfaceTextureSizeChanged(
                            t: SurfaceTexture,
                            w: Int,
                            h: Int,
                        ) = Unit

                        override fun onSurfaceTextureDestroyed(t: SurfaceTexture) = true

                        override fun onSurfaceTextureUpdated(t: SurfaceTexture) = Unit
                    }
            }
        },
        modifier = modifier,
    )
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
