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
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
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
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.PathParser
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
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
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.compose.LifecycleStartEffect
import io.ente.components.ActionButton
import io.ente.components.ActionDensity
import io.ente.components.ActionSize
import io.ente.components.ActionVariant
import io.ente.components.IconAction
import io.ente.components.IconActionKind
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

internal fun View.tick() {
    performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
}

internal fun View.tap() {
    performHapticFeedback(HapticFeedbackConstants.CONTEXT_CLICK)
}

internal fun View.hold() {
    performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
}

internal fun View.success() {
    performHapticFeedback(
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) HapticFeedbackConstants.CONFIRM
        else HapticFeedbackConstants.CONTEXT_CLICK
    )
}

internal fun View.warning() {
    performHapticFeedback(
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) HapticFeedbackConstants.REJECT
        else HapticFeedbackConstants.LONG_PRESS
    )
}

internal fun View.heart() {
    tap()
    postDelayed({ success() }, 90)
}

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
        val shown = picture ?: store.placeholder(id)
        shown?.let {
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

@Composable fun photoAspect(id: String, known: Float? = null): Float = known ?: pictures.aspect(id)

fun printAspect(aspect: Float): Float = aspect.coerceIn(0.72f, 1.6f)

@Composable
fun PersonFace(person: Person, size: Dp, modifier: Modifier = Modifier, ring: Color? = null) {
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
        IconAction(onLeave, kind = IconActionKind.Circular) {
            Icon(icon, contentDescription = label, Modifier.size(22.dp))
        }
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
    val view = LocalView.current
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
                            view.tick()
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
    val view = LocalView.current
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
                view.tap()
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
            ActionButton(
                stringResource(R.string.common_try_again),
                onRetry,
                variant = ActionVariant.Secondary,
                size = ActionSize.Small,
                density = ActionDensity.Compact,
            )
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
        if (!muted && requestAudioFocus && isVisible) audio.requestAudioFocus(focus)
        else audio.abandonAudioFocusRequest(focus)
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
        glyph(
            "People",
            "M9,4.5a3.5,3.5 0 1,0 0,7a3.5,3.5 0 1,0 0,-7Z M2,19c0,-3.1 3.1,-5 7,-5s7,1.9 7,5v1H2Z " +
                "M17,6a3,3 0 1,0 0,6a3,3 0 1,0 0,-6Z M17.6,14.1c2.6,0.4 4.4,2 4.4,4.4V20h-4v-1c0,-1.9 -0.9,-3.6 -2.3,-4.7Z",
        )
    }
    val AddPerson: ImageVector by lazy {
        glyph(
            "AddPerson",
            "M9,4.5a3.5,3.5 0 1,0 0,7a3.5,3.5 0 1,0 0,-7Z M2,19c0,-3.1 3.1,-5 7,-5s7,1.9 7,5v1H2Z " +
                "M18,6h2v3h3v2h-3v3h-2v-3h-3v-2h3Z",
        )
    }
    val SoundOn: ImageVector by lazy {
        glyph("SoundOn", "M3,9h4l6,-5v16l-6,-5H3Z M16,8c1.7,0.8 2.8,2.3 2.8,4s-1.1,3.2 -2.8,4Z")
    }
    val SoundOff: ImageVector by lazy {
        glyph(
            "SoundOff",
            "M3,9h4l6,-5v16l-6,-5H3Z M15.5,10l1,-1l2,2l2,-2l1,1l-2,2l2,2l-1,1l-2,-2l-2,2l-1,-1l2,-2Z",
        )
    }
    val Widgets: ImageVector by lazy {
        glyph(
            "Widgets",
            "M5.2,3h3.6a2.2,2.2 0 0,1 2.2,2.2v3.6a2.2,2.2 0 0,1 -2.2,2.2H5.2a2.2,2.2 0 0,1 -2.2,-2.2V5.2a2.2,2.2 0 0,1 2.2,-2.2Z " +
                "M15.2,3h3.6a2.2,2.2 0 0,1 2.2,2.2v3.6a2.2,2.2 0 0,1 -2.2,2.2h-3.6a2.2,2.2 0 0,1 -2.2,-2.2V5.2a2.2,2.2 0 0,1 2.2,-2.2Z " +
                "M5.2,13h3.6a2.2,2.2 0 0,1 2.2,2.2v3.6a2.2,2.2 0 0,1 -2.2,2.2H5.2a2.2,2.2 0 0,1 -2.2,-2.2v-3.6a2.2,2.2 0 0,1 2.2,-2.2Z " +
                "M15.2,13h3.6a2.2,2.2 0 0,1 2.2,2.2v3.6a2.2,2.2 0 0,1 -2.2,2.2h-3.6a2.2,2.2 0 0,1 -2.2,-2.2v-3.6a2.2,2.2 0 0,1 2.2,-2.2Z",
        )
    }
    val Album: ImageVector by lazy {
        glyph(
            "Album",
            "M6,7h8a3,3 0 0,1 3,3v8a3,3 0 0,1 -3,3H6a3,3 0 0,1 -3,-3v-8a3,3 0 0,1 3,-3Z " +
                "M8,3h10a3,3 0 0,1 3,3v10a1,1 0 0,1 -2,0V6a1,1 0 0,0 -1,-1H8a1,1 0 0,1 0,-2Z",
        )
    }
}

private fun glyph(name: String, pathData: String): ImageVector =
    ImageVector.Builder(name, 24.dp, 24.dp, 24f, 24f)
        .addPath(PathParser().parsePathString(pathData).toNodes(), fill = SolidColor(Color.Black))
        .build()
