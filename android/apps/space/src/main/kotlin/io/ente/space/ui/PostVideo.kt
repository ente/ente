package io.ente.space.ui

import android.content.Context
import android.graphics.SurfaceTexture
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaPlayer
import android.view.Surface
import android.view.TextureView
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.requiredSize
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material3.Icon
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.compose.LifecycleStartEffect
import io.ente.space.Load
import io.ente.space.R
import io.ente.space.SpaceModel
import java.io.File
import java.io.IOException
import java.util.UUID
import kotlinx.coroutines.awaitCancellation

// Decrypted videos, each only for as long as its page is open.
internal val Context.videoFolder
    get() = File(cacheDir, "videos")

@Composable
fun PostVideo(model: SpaceModel, picture: String, modifier: Modifier = Modifier) {
    val folder = LocalContext.current.videoFolder
    val file = remember { File(folder, "${UUID.randomUUID()}.mp4") }
    var load by remember { mutableStateOf<Load?>(null) }
    var playing by remember { mutableStateOf(false) }

    if (load != null) {
        LaunchedEffect(Unit) {
            try {
                folder.mkdirs()
                if (model.saveVideo(picture, file.path)) {
                    load = Load.Ready
                    playing = true
                    awaitCancellation()
                }
                load = null
            } finally {
                file.delete()
            }
        }
    }

    Box(modifier, contentAlignment = Alignment.Center) {
        when {
            playing ->
                VideoPlayer(
                    file,
                    onEnd = { playing = false },
                    onFailed = {
                        playing = false
                        load = null
                    },
                )
            load == Load.Loading ->
                Box(Modifier.clip(CircleShape).background(Ink.scrim).padding(Gap.lg)) {
                    WaitingSquiggle()
                }
            else ->
                SpaceIconButton(
                    Icons.Rounded.PlayArrow,
                    stringResource(R.string.post_video_play),
                    onClick = { if (load == Load.Ready) playing = true else load = Load.Loading },
                    container = Ink.scrim,
                    tint = Ink.onPhoto,
                )
        }
    }
}

@Composable
private fun VideoPlayer(file: File, onEnd: () -> Unit, onFailed: () -> Unit) {
    val nav = LocalSpaceNav.current
    val audio = LocalContext.current.getSystemService(AudioManager::class.java)
    val end by rememberUpdatedState(onEnd)
    val failed = {
        nav.say(R.string.post_video_failed, Ink.ember)
        onFailed()
    }
    val player = remember { MediaPlayer() }
    val focus = remember {
        AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT).build()
    }
    var aspect by remember { mutableFloatStateOf(0f) }
    var hasSound by remember { mutableStateOf(false) }
    var sound by remember { mutableStateOf(false) }

    DisposableEffect(Unit) {
        player.setVolume(0f, 0f)
        player.setOnVideoSizeChangedListener { _, width, height ->
            if (height > 0) aspect = width.toFloat() / height
        }
        player.setOnPreparedListener {
            hasSound =
                it.trackInfo.any { track ->
                    track.trackType == MediaPlayer.TrackInfo.MEDIA_TRACK_TYPE_AUDIO
                }
            it.start()
        }
        player.setOnCompletionListener { end() }
        player.setOnErrorListener { _, _, _ ->
            failed()
            true
        }
        try {
            player.setDataSource(file.path)
            player.prepareAsync()
        } catch (_: IOException) {
            failed()
        }
        onDispose {
            player.release()
            audio.abandonAudioFocusRequest(focus)
        }
    }
    LifecycleStartEffect(Unit) { onStopOrDispose { end() } }

    BoxWithConstraints(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        val fill =
            when {
                aspect == 0f -> Modifier.size(maxWidth, maxHeight)
                aspect > maxWidth / maxHeight ->
                    Modifier.requiredSize(maxHeight * aspect, maxHeight)
                else -> Modifier.requiredSize(maxWidth, maxWidth / aspect)
            }
        AndroidView(factory = { TextureView(it).apply { show(player) } }, modifier = fill)
        if (hasSound) {
            SoundSwitch(sound) {
                sound = !sound
                if (sound) audio.requestAudioFocus(focus) else audio.abandonAudioFocusRequest(focus)
                val volume = if (sound) 1f else 0f
                player.setVolume(volume, volume)
            }
        }
    }
}

// The whole picture is the switch.
@Composable
private fun SoundSwitch(isOn: Boolean, onSwitch: () -> Unit) {
    Box(
        Modifier.fillMaxSize()
            .clickable(
                interactionSource = null,
                indication = null,
                onClickLabel =
                    stringResource(
                        if (isOn) R.string.post_video_mute else R.string.post_video_unmute
                    ),
                onClick = onSwitch,
            )
    ) {
        Box(
            Modifier.align(Alignment.BottomEnd)
                .padding(Gap.md)
                .clip(CircleShape)
                .background(Ink.scrim)
                .padding(Gap.sm)
        ) {
            Icon(
                if (isOn) SpaceIcons.SoundOn else SpaceIcons.SoundOff,
                contentDescription =
                    stringResource(
                        if (isOn) R.string.post_video_sound_on else R.string.post_video_sound_off
                    ),
                modifier = Modifier.size(20.dp),
                tint = Ink.onPhoto,
            )
        }
    }
}

// Clear until the first frame, so the poster stays in view behind it.
internal fun TextureView.show(player: MediaPlayer) {
    isOpaque = false
    surfaceTextureListener =
        object : TextureView.SurfaceTextureListener {
            override fun onSurfaceTextureAvailable(texture: SurfaceTexture, w: Int, h: Int) =
                player.setSurface(Surface(texture))

            override fun onSurfaceTextureSizeChanged(texture: SurfaceTexture, w: Int, h: Int) = Unit

            override fun onSurfaceTextureDestroyed(texture: SurfaceTexture) = true

            override fun onSurfaceTextureUpdated(texture: SurfaceTexture) = Unit
        }
}
