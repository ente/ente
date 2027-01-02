package io.ente.photos.lab.gallery

import android.content.Context
import android.graphics.SurfaceTexture
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaPlayer
import android.net.Uri
import android.util.Log
import android.view.Surface
import android.view.TextureView
import androidx.activity.ComponentActivity
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.rememberVectorPainter
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import io.ente.components.EnteSpacing
import io.ente.components.EnteTypography
import io.ente.photos.lab.R
import io.ente.photos.lab.Strings
import java.io.IOException
import kotlinx.coroutines.delay

private const val LoadingIndicatorDelayMs = 200L
private const val VideoPrepareTimeoutMs = 15_000L
private const val NoticeDurationMs = 3_000L

@Composable
internal fun VideoPage(
    gallery: LocalGalleryModel,
    photo: Photo,
    tileSide: Int,
    contentVersion: Int,
    isCurrent: Boolean,
    showsControls: Boolean,
    onPosterSize: (PixelSize) -> Unit,
    modifier: Modifier,
) {
    Box(
        modifier.clearAndSetSemantics { contentDescription = spokenLabel(photo) },
        contentAlignment = Alignment.Center,
    ) {
        Poster(gallery, photo, tileSide, onPosterSize)
    }
    if (!isCurrent) return
    var visible by
        remember(photo.id, photo.visibilityEpoch, contentVersion) { mutableStateOf(false) }
    LaunchedEffect(photo.id, photo.visibilityEpoch, contentVersion) {
        visible = gallery.isPhotoVisible(photo)
    }
    if (visible) {
        Video(photo, contentVersion, showsControls, modifier)
    }
}

@Composable
private fun Video(
    photo: Photo,
    contentVersion: Int,
    showsControls: Boolean,
    modifier: Modifier,
) {
    val activity = LocalContext.current as ComponentActivity
    val playback =
        remember(photo.id, photo.visibilityEpoch, contentVersion) { Playback(activity, photo.uri) }
    DisposableEffect(playback) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_STOP) playback.pause()
        }
        activity.lifecycle.addObserver(observer)
        onDispose {
            activity.lifecycle.removeObserver(observer)
            playback.release()
        }
    }
    LaunchedEffect(playback.isPlaying) {
        while (playback.isPlaying) {
            playback.follow()
            delay(100)
        }
    }
    var showLoading by remember(playback) { mutableStateOf(false) }
    LaunchedEffect(playback, playback.ready, playback.failed) {
        if (playback.ready || playback.failed) {
            showLoading = false
            return@LaunchedEffect
        }
        delay(LoadingIndicatorDelayMs)
        showLoading = true
        delay(VideoPrepareTimeoutMs - LoadingIndicatorDelayMs)
        playback.onPrepareTimeout()
    }
    LaunchedEffect(playback, playback.notice) {
        if (playback.notice != null) {
            delay(NoticeDurationMs)
            playback.clearNotice()
        }
    }
    val aspect = playback.aspect
    Box(modifier, contentAlignment = Alignment.Center) {
        if (aspect != null) {
            AndroidView(
                { TextureView(it).apply { surfaceTextureListener = playback } },
                Modifier.aspectRatio(aspect),
            ) { view ->
                view.isOpaque = false
                view.keepScreenOn = playback.isPlaying
            }
        }
        if (showLoading && !playback.ready && !playback.failed) {
            Box(
                Modifier.size(56.dp).background(MediaShade, CircleShape),
                contentAlignment = Alignment.Center,
            ) {
                CircularProgressIndicator(
                    Modifier.size(28.dp),
                    color = Color.White,
                    strokeWidth = 3.dp,
                )
            }
        }
    }
    AnimatedVisibility(
        showsControls || playback.failed || playback.notice != null,
        enter = fadeIn(),
        exit = fadeOut(),
    ) {
        Box(Modifier.fillMaxSize()) {
            if (playback.failed) {
                ViewerMessage(Strings.couldNotPlay, Modifier.align(Alignment.Center))
            } else if (playback.ready) {
                if (showsControls) {
                    PlayButton(playback)
                    SeekBar(playback)
                }
                playback.notice?.let { message ->
                    ViewerMessage(
                        message,
                        Modifier.align(Alignment.BottomCenter)
                            .windowInsetsPadding(
                                barInsets.only(
                                    WindowInsetsSides.Bottom + WindowInsetsSides.Horizontal
                                )
                            )
                            .padding(bottom = ActionsHeight + 68.dp),
                    )
                }
            }
        }
    }
}

@Composable
private fun BoxScope.PlayButton(playback: Playback) {
    Box(
        Modifier.align(Alignment.Center)
            .size(72.dp)
            .clip(CircleShape)
            .background(MediaShade)
            .clickable(role = Role.Button) {
                if (playback.isPlaying) playback.pause() else playback.play()
            },
        contentAlignment = Alignment.Center,
    ) {
        Icon(
            if (playback.isPlaying) painterResource(R.drawable.pause)
            else rememberVectorPainter(Icons.Filled.PlayArrow),
            if (playback.isPlaying) Strings.pause else Strings.play,
            Modifier.size(40.dp),
        )
    }
}

@Composable
private fun BoxScope.SeekBar(playback: Playback) {
    Row(
        Modifier.align(Alignment.BottomCenter)
            .windowInsetsPadding(
                barInsets.only(WindowInsetsSides.Bottom + WindowInsetsSides.Horizontal)
            )
            .padding(bottom = ActionsHeight)
            .padding(horizontal = EnteSpacing.md)
            .fillMaxWidth()
            .background(MediaShade, CircleShape)
            .padding(horizontal = EnteSpacing.lg),
        horizontalArrangement = Arrangement.spacedBy(EnteSpacing.md),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        val at = durationLabel(playback.position.toLong())
        val rangeMax = playback.duration.coerceAtLeast(1).toFloat()
        Text(at, Modifier.clearAndSetSemantics {}, style = EnteTypography.mini)
        Slider(
            value = playback.position.toFloat().coerceIn(0f, rangeMax),
            onValueChange = { playback.seek(it.toInt()) },
            modifier =
                Modifier.weight(1f).semantics {
                    contentDescription = Strings.position
                    stateDescription = at
                },
            enabled = playback.duration > 0,
            valueRange = 0f..rangeMax,
            colors =
                SliderDefaults.colors(
                    thumbColor = Color.White,
                    activeTrackColor = Color.White,
                    inactiveTrackColor = Color.White.copy(alpha = .35f),
                ),
        )
        Text(durationLabel(playback.duration.toLong()), style = EnteTypography.mini)
    }
}

@Stable
private class Playback(context: Context, uri: Uri) : TextureView.SurfaceTextureListener {
    var ready by mutableStateOf(false)
        private set

    var aspect by mutableStateOf<Float?>(null)
        private set

    var isPlaying by mutableStateOf(false)
        private set

    var failed by mutableStateOf(false)
        private set

    var notice by mutableStateOf<String?>(null)
        private set

    var position by mutableIntStateOf(0)
        private set

    var duration by mutableIntStateOf(0)
        private set

    private var surface: Surface? = null

    private val player = MediaPlayer()
    private val audio = checkNotNull(context.getSystemService(AudioManager::class.java))
    private val attributes =
        AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_MEDIA)
            .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE)
            .build()
    private val focus =
        AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
            .setAudioAttributes(attributes)
            .setOnAudioFocusChangeListener { change -> if (change < 0) pause() }
            .build()

    init {
        player.setAudioAttributes(attributes)
        player.setOnPreparedListener {
            if (it.videoWidth <= 0 || it.videoHeight <= 0) {
                failPlayback()
            } else {
                duration = it.duration.coerceAtLeast(0)
                aspect = it.videoWidth.toFloat() / it.videoHeight.toFloat()
                ready = true
            }
        }
        player.setOnCompletionListener {
            isPlaying = false
            position = duration
            audio.abandonAudioFocusRequest(focus)
        }
        player.setOnErrorListener { _, what, extra ->
            Log.w("LocalGallery", "Video failed: $what, $extra")
            failPlayback()
            true
        }
        try {
            player.setDataSource(context, uri)
            player.prepareAsync()
        } catch (error: IOException) {
            Log.w("LocalGallery", "Video unavailable", error)
            failPlayback()
        } catch (error: SecurityException) {
            Log.w("LocalGallery", "Video unavailable", error)
            failPlayback()
        }
    }

    fun onPrepareTimeout() {
        if (!ready && !failed) failPlayback()
    }

    fun clearNotice() {
        notice = null
    }

    fun play() {
        if (audio.requestAudioFocus(focus) != AudioManager.AUDIOFOCUS_REQUEST_GRANTED) {
            notice = Strings.audioUnavailable
            return
        }
        notice = null
        player.start()
        isPlaying = true
    }

    fun pause() {
        if (!isPlaying) return
        player.pause()
        isPlaying = false
        audio.abandonAudioFocusRequest(focus)
    }

    fun seek(millis: Int) {
        position = millis
        player.seekTo(millis.toLong(), MediaPlayer.SEEK_CLOSEST)
    }

    fun follow() {
        position = player.currentPosition
    }

    fun release() {
        pause()
        player.release()
        surface?.release()
        surface = null
    }

    private fun failPlayback() {
        isPlaying = false
        ready = false
        failed = true
        notice = null
        audio.abandonAudioFocusRequest(focus)
    }

    override fun onSurfaceTextureAvailable(texture: SurfaceTexture, width: Int, height: Int) {
        val next = Surface(texture)
        surface = next
        player.setSurface(next)
    }

    override fun onSurfaceTextureDestroyed(texture: SurfaceTexture): Boolean {
        surface?.release()
        surface = null
        return true
    }

    override fun onSurfaceTextureSizeChanged(texture: SurfaceTexture, width: Int, height: Int) =
        Unit

    override fun onSurfaceTextureUpdated(texture: SurfaceTexture) = Unit
}
