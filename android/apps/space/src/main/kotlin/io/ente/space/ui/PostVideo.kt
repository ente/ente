package io.ente.space.ui

import android.content.Context
import android.media.MediaPlayer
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
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.runtime.Composable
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
import androidx.compose.ui.unit.dp
import io.ente.components.IconAction
import io.ente.components.IconActionKind
import io.ente.space.Load
import io.ente.space.SpaceModel
import io.ente.space.Strings
import java.io.File
import java.util.UUID
import kotlinx.coroutines.awaitCancellation

internal val Context.videoFolder
    get() = File(cacheDir, "videos")

@Composable
fun PostVideo(
    model: SpaceModel,
    picture: String,
    visible: Boolean,
    modifier: Modifier = Modifier,
) {
    val nav = LocalSpaceNav.current
    val folder = LocalContext.current.videoFolder
    val file = remember { File(folder, "${UUID.randomUUID()}.mp4") }
    var load by remember { mutableStateOf<Load?>(null) }
    var playing by remember { mutableStateOf(false) }
    val isVisible by rememberUpdatedState(visible)

    LaunchedEffect(visible) { if (!visible) playing = false }

    if (load != null) {
        LaunchedEffect(Unit) {
            try {
                folder.mkdirs()
                if (model.saveVideo(picture, file.path)) {
                    load = Load.Ready
                    if (isVisible) playing = true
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
            playing && visible -> {
                var aspect by remember { mutableFloatStateOf(0f) }
                var hasSound by remember { mutableStateOf(false) }
                var sound by remember { mutableStateOf(false) }
                BoxWithConstraints(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                    val fill =
                        when {
                            aspect == 0f -> Modifier.size(maxWidth, maxHeight)
                            aspect > maxWidth / maxHeight ->
                                Modifier.requiredSize(maxHeight * aspect, maxHeight)
                            else -> Modifier.requiredSize(maxWidth, maxWidth / aspect)
                        }
                    MediaPlayerSurface(
                        setSource = { it.setDataSource(file.path) },
                        onPrepared = { player ->
                            hasSound =
                                player.trackInfo.any {
                                    it.trackType == MediaPlayer.TrackInfo.MEDIA_TRACK_TYPE_AUDIO
                                }
                            player.start()
                        },
                        onVideoSize = { w, h -> if (h > 0) aspect = w.toFloat() / h },
                        onCompletion = { playing = false },
                        onError = {
                            nav.say(Strings.postVideoFailed, Ink.ember)
                            playing = false
                            load = null
                        },
                        muted = !sound,
                        requestAudioFocus = sound,
                        modifier = fill,
                    )
                    if (hasSound) {
                        Box(
                            Modifier.fillMaxSize().clickable(
                                interactionSource = null,
                                indication = null,
                            ) {
                                sound = !sound
                            }
                        ) {
                            Box(
                                Modifier.align(Alignment.BottomEnd)
                                    .padding(Gap.md)
                                    .clip(CircleShape)
                                    .background(Ink.scrim)
                                    .padding(Gap.sm)
                            ) {
                                Icon(
                                    if (sound) SpaceIcons.SoundOn else SpaceIcons.SoundOff,
                                    contentDescription =
                                        if (sound) Strings.postVideoSoundOn
                                        else Strings.postVideoSoundOff,
                                    modifier = Modifier.size(20.dp),
                                    tint = Ink.onPhoto,
                                )
                            }
                        }
                    }
                }
            }
            load == Load.Loading ->
                Box(Modifier.clip(CircleShape).background(Ink.scrim).padding(Gap.md)) {
                    CircularProgressIndicator(
                        Modifier.size(28.dp),
                        color = Ink.onPhoto,
                        strokeWidth = 2.5.dp,
                    )
                }
            else ->
                IconAction(
                    onClick = { if (load == Load.Ready) playing = true else load = Load.Loading },
                    kind = IconActionKind.OnMedia,
                    modifier = Modifier.clip(CircleShape).background(Ink.scrim),
                ) {
                    Icon(
                        Icons.Rounded.PlayArrow,
                        contentDescription = Strings.postVideoPlay,
                        tint = Ink.onPhoto,
                    )
                }
        }
    }
}
