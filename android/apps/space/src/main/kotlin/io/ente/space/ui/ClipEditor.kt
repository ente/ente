package io.ente.space.ui

import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaPlayer
import android.view.TextureView
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.draggable
import androidx.compose.foundation.gestures.rememberDraggableState
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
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
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.systemGestureExclusion
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.ProgressBarRangeInfo
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.progressBarRangeInfo
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.setProgress
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.net.toUri
import androidx.lifecycle.compose.LifecycleStartEffect
import io.ente.space.ClipEdit
import io.ente.space.ClipFrames
import io.ente.space.ClipSource
import io.ente.space.R
import io.ente.space.clipSeconds
import io.ente.space.clipTime
import java.io.IOException
import kotlin.math.max
import kotlin.math.min
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext

private val StripHeight = 64.dp
private val Grip = 14.dp
private val Reach = 48.dp
private const val Tiles = 8

// A long video shows this much of itself at a time, or its handles would be too close to hold.
private const val LongestViewMs = 60_000L

@Composable
internal fun ClipEditor(
    source: ClipSource,
    initial: ClipEdit,
    onDone: (ClipEdit) -> Unit,
    onCancel: () -> Unit,
) {
    val nav = LocalSpaceNav.current
    val context = LocalContext.current
    val haptics = LocalHaptics.current
    var edit by remember { mutableStateOf(initial) }
    // What a finger is on, shown still. The clip plays while nothing is held.
    var held by remember { mutableStateOf<Long?>(null) }
    val frames = remember { ClipFrames(context, source) }
    LaunchedEffect(Unit) {
        try {
            awaitCancellation()
        } finally {
            withContext(NonCancellable) { frames.close() }
        }
    }
    BackHandler(onBack = onCancel)

    Column(Modifier.screenSurface().statusBarsPadding().navigationBarsPadding()) {
        TopBar(
            Icons.Rounded.Close,
            stringResource(R.string.clip_cancel),
            onCancel,
            middle = { BarTitle(stringResource(R.string.clip_title)) },
        ) {
            SpaceButton(
                stringResource(R.string.clip_done),
                onClick = { onDone(edit) },
                modifier = Modifier.height(48.dp),
                container = Ink.accent,
                ink = Ink.onAccent,
            )
        }
        ClipPreview(
            source,
            edit,
            held,
            onFailed = {
                nav.say(R.string.clip_unreadable, Ink.ember)
                onCancel()
            },
            modifier =
                Modifier.weight(1f)
                    .fillMaxWidth()
                    .padding(horizontal = SpaceMetrics.margin, vertical = Gap.xs),
        )
        Row(
            Modifier.fillMaxWidth().padding(horizontal = SpaceMetrics.margin, vertical = Gap.sm),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Column(Modifier.weight(1f)) {
                Text(clipTime(edit.lengthMs), style = SpaceType.name)
                if (source.durationMs > edit.rules.maxVideoDurationMs.toLong()) {
                    Text(
                        stringResource(R.string.clip_limit),
                        style = SpaceType.small,
                        color = Ink.dust,
                    )
                }
            }
            if (source.hasSound) {
                SpaceIconButton(
                    if (edit.sound) SpaceIcons.SoundOn else SpaceIcons.SoundOff,
                    stringResource(
                        if (edit.sound) R.string.post_video_mute else R.string.post_video_unmute
                    ),
                    onClick = {
                        haptics.tick()
                        edit = edit.copy(sound = !edit.sound)
                    },
                )
            }
        }
        // Time runs left to right in every language.
        CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr) {
            TrimStrip(
                frames,
                edit,
                onEdit = { next, at ->
                    edit = next
                    held = at
                },
                onRelease = { held = null },
            )
            Text(
                stringResource(R.string.clip_cover),
                modifier =
                    Modifier.padding(start = SpaceMetrics.margin, top = Gap.lg, bottom = Gap.xs),
                style = SpaceType.label,
                color = Ink.dust,
            )
            CoverStrip(
                frames,
                edit,
                onEdit = {
                    edit = it
                    held = it.coverMs
                },
                onRelease = { held = null },
            )
        }
    }
}

@Composable
private fun ClipPreview(
    source: ClipSource,
    edit: ClipEdit,
    held: Long?,
    onFailed: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val context = LocalContext.current
    val audio = context.getSystemService(AudioManager::class.java)
    val failed by rememberUpdatedState(onFailed)
    val player = remember { MediaPlayer() }
    val focus = remember {
        AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT).build()
    }
    var isPrepared by remember { mutableStateOf(false) }
    var isVisible by remember { mutableStateOf(false) }

    DisposableEffect(Unit) {
        player.setOnPreparedListener { isPrepared = true }
        player.setOnErrorListener { _, _, _ ->
            isPrepared = false
            failed()
            true
        }
        try {
            player.setDataSource(context, source.uri.toUri())
            player.prepareAsync()
        } catch (_: IOException) {
            failed()
        }
        onDispose {
            player.release()
            audio.abandonAudioFocusRequest(focus)
        }
    }
    LifecycleStartEffect(Unit) {
        isVisible = true
        onStopOrDispose { isVisible = false }
    }
    LaunchedEffect(edit.sound, isVisible) {
        val volume = if (edit.sound) 1f else 0f
        player.setVolume(volume, volume)
        val isHeard = source.hasSound && edit.sound && isVisible
        if (isHeard) audio.requestAudioFocus(focus) else audio.abandonAudioFocusRequest(focus)
    }
    LaunchedEffect(isPrepared, isVisible, held, edit.startMs, edit.endMs) {
        if (!isPrepared) return@LaunchedEffect
        if (held != null || !isVisible) {
            if (player.isPlaying) player.pause()
            if (held != null) player.seekTo(held, MediaPlayer.SEEK_CLOSEST)
            return@LaunchedEffect
        }
        while (player.restart(edit.startMs)) {
            while (player.isBefore(edit.endMs)) delay(16)
            delay(16)
        }
    }

    BoxWithConstraints(modifier, contentAlignment = Alignment.Center) {
        val aspect = source.width.toFloat() / source.height
        AndroidView(
            factory = { TextureView(it).apply { show(player) } },
            modifier =
                Modifier.aspectRatio(
                        aspect,
                        matchHeightConstraintsFirst = aspect < maxWidth / maxHeight,
                    )
                    .clip(SpaceShape.xl),
        )
    }
}

// A player that has failed refuses every call, for the moment until its error listener is told.
private fun MediaPlayer.restart(ms: Long): Boolean =
    try {
        seekTo(ms, MediaPlayer.SEEK_CLOSEST)
        start()
        true
    } catch (_: IllegalStateException) {
        false
    }

private fun MediaPlayer.isBefore(ms: Long): Boolean =
    try {
        isPlaying && currentPosition < ms
    } catch (_: IllegalStateException) {
        false
    }

@Composable
private fun TrimStrip(
    frames: ClipFrames,
    edit: ClipEdit,
    onEdit: (ClipEdit, Long) -> Unit,
    onRelease: () -> Unit,
) {
    BoxWithConstraints(
        Modifier.fillMaxWidth().padding(horizontal = SpaceMetrics.margin + Grip).height(StripHeight)
    ) {
        val view = min(edit.durationMs, LongestViewMs)
        var shown by remember { mutableLongStateOf(0) }
        // Slides along with a clip that is dragged past either side.
        val from =
            shown.coerceIn(edit.endMs - view, edit.startMs).coerceIn(0, edit.durationMs - view)
        SideEffect { shown = from }
        val width = maxWidth
        val msPerPx = view / constraints.maxWidth.toFloat()
        fun x(ms: Long): Dp = width * ((ms - from) / view.toFloat())
        val start = x(edit.startMs)
        val end = x(edit.endMs)

        Box(Modifier.fillMaxSize().clip(SpaceShape.xs).background(Ink.raised)) {
            val tile = max(1, view / Tiles)
            for (index in from / tile..(from + view - 1) / tile) {
                key(index) {
                    NearFrame(
                        frames,
                        min(index * tile + tile / 2, edit.durationMs),
                        Modifier.offset(x(index * tile)).size(width / Tiles, StripHeight),
                    )
                }
            }
            Box(Modifier.width(start).fillMaxHeight().background(Ink.shade))
            Box(Modifier.offset(end).width(width - end).fillMaxHeight().background(Ink.shade))
        }
        Box(
            Modifier.offset(start)
                .width(end - start)
                .fillMaxHeight()
                .border(2.dp, Ink.accent)
                .slides(
                    msPerPx,
                    from = { edit.startMs },
                    onSlide = { ms -> edit.movedTo(ms).let { onEdit(it, it.startMs) } },
                    onRelease,
                )
                .adjusts(stringResource(R.string.clip_place), edit.startMs, edit.places) { ms ->
                    edit.movedTo(ms).let { onEdit(it, it.startMs) }
                    onRelease()
                }
        )
        TrimHandle(
            Modifier.offset(start - Reach)
                .slides(
                    msPerPx,
                    from = { edit.startMs },
                    onSlide = { ms -> edit.startingAt(ms).let { onEdit(it, it.startMs) } },
                    onRelease,
                )
                .adjusts(stringResource(R.string.clip_start), edit.startMs, edit.starts) { ms ->
                    edit.startingAt(ms).let { onEdit(it, it.startMs) }
                    onRelease()
                },
            Alignment.CenterEnd,
        )
        TrimHandle(
            Modifier.offset(end)
                .slides(
                    msPerPx,
                    from = { edit.endMs },
                    onSlide = { ms -> edit.endingAt(ms).let { onEdit(it, it.endMs) } },
                    onRelease,
                )
                .adjusts(stringResource(R.string.clip_end), edit.endMs, edit.ends) { ms ->
                    edit.endingAt(ms).let { onEdit(it, it.endMs) }
                    onRelease()
                },
            Alignment.CenterStart,
        )
    }
}

@Composable
private fun TrimHandle(modifier: Modifier, side: Alignment) {
    Box(modifier.size(Reach, StripHeight), contentAlignment = side) {
        Box(
            Modifier.size(Grip, StripHeight).clip(SpaceShape.xs).background(Ink.accent),
            contentAlignment = Alignment.Center,
        ) {
            Box(Modifier.size(3.dp, 20.dp).clip(CircleShape).background(Ink.onAccent))
        }
    }
}

@Composable
private fun CoverStrip(
    frames: ClipFrames,
    edit: ClipEdit,
    onEdit: (ClipEdit) -> Unit,
    onRelease: () -> Unit,
) {
    val side = with(LocalDensity.current) { StripHeight.roundToPx() }
    var frame by remember { mutableStateOf<ImageBitmap?>(null) }
    LaunchedEffect(edit.coverMs) { frames.at(edit.coverMs, side)?.let { frame = it } }
    BoxWithConstraints(
        Modifier.fillMaxWidth()
            .padding(horizontal = SpaceMetrics.margin)
            .padding(bottom = Gap.md)
            .height(StripHeight),
        contentAlignment = Alignment.CenterStart,
    ) {
        val room = maxWidth - Reach
        val msPerPx = edit.lengthMs / with(LocalDensity.current) { room.toPx() }
        Box(Modifier.fillMaxWidth().height(Gap.xs).clip(CircleShape).background(Ink.lifted))
        Box(
            Modifier.offset(room * ((edit.coverMs - edit.startMs) / edit.lengthMs.toFloat()))
                .size(Reach, StripHeight)
                .slides(
                    msPerPx,
                    from = { edit.coverMs },
                    onSlide = { onEdit(edit.coveredAt(it)) },
                    onRelease,
                )
                .adjusts(stringResource(R.string.clip_cover), edit.coverMs, edit.covers) {
                    onEdit(edit.coveredAt(it))
                    onRelease()
                }
                .clip(SpaceShape.xs)
                .background(Ink.raised)
                .border(2.dp, Ink.paper, SpaceShape.xs)
        ) {
            FrameImage(frame, Modifier.fillMaxSize())
        }
    }
}

@Composable
private fun NearFrame(frames: ClipFrames, atMs: Long, modifier: Modifier) {
    val side = with(LocalDensity.current) { StripHeight.roundToPx() }
    val frame by produceState<ImageBitmap?>(null, atMs) { value = frames.near(atMs, side) }
    FrameImage(frame, modifier)
}

@Composable
private fun FrameImage(frame: ImageBitmap?, modifier: Modifier) {
    if (frame != null) {
        Image(frame, contentDescription = null, modifier, contentScale = ContentScale.Crop)
    }
}

// Counts on past a limit, so a finger that comes back finds the handle where it left it.
private fun Modifier.slides(
    msPerPx: Float,
    from: () -> Long,
    onSlide: (Long) -> Unit,
    onRelease: () -> Unit,
): Modifier = composed {
    var at by remember { mutableFloatStateOf(0f) }
    val state = rememberDraggableState {
        at += it * msPerPx
        onSlide(at.toLong())
    }
    // At their ends they lie where a swipe would go back.
    systemGestureExclusion()
        .draggable(
            state,
            Orientation.Horizontal,
            onDragStarted = { at = from().toFloat() },
            onDragStopped = { onRelease() },
        )
}

private fun Modifier.adjusts(
    name: String,
    ms: Long,
    range: LongRange,
    onChange: (Long) -> Unit,
): Modifier = composed {
    val seconds = clipSeconds(ms)
    val spoken = pluralStringResource(R.plurals.clip_seconds, seconds, seconds)
    semantics {
        contentDescription = name
        stateDescription = spoken
        progressBarRangeInfo =
            ProgressBarRangeInfo(ms.toFloat(), range.first.toFloat()..range.last.toFloat())
        setProgress {
            onChange(it.toLong())
            true
        }
    }
}
