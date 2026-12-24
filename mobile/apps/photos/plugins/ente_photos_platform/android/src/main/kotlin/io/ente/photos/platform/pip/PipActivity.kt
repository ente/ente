package io.ente.photos.platform.pip

import android.app.Activity
import android.app.PictureInPictureParams
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.Rect
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.Rational
import android.view.Gravity
import android.view.SurfaceView
import android.view.WindowManager
import android.widget.FrameLayout
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.VideoSize
import androidx.media3.exoplayer.ExoPlayer
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference
import kotlin.math.roundToInt

internal interface PipOwner {
    fun reportHeld(paths: List<String>)

    fun restore(
        path: String,
        positionMs: Long,
        isPlaying: Boolean,
    )
}

internal data class PipVideo(
    val owner: PipOwner,
    val path: String,
    val mediaItem: MediaItem,
    val positionMs: Long,
    val muted: Boolean,
    val speed: Float,
    val loop: Boolean,
    val isSecure: Boolean,
)

@android.annotation.TargetApi(26)
class PipActivity :
    Activity(),
    Player.Listener {
    private lateinit var player: ExoPlayer
    private lateinit var session: MediaSession
    private lateinit var surface: VideoSurface
    private lateinit var content: FrameLayout
    private var canEnterPip = false
    private var hasRequestedPip = false
    private var hasEnteredPip = false
    private var isStopped = false
    private var resumeOnStart = false
    private val isPlaying
        get() = player.playWhenReady && player.playbackState != Player.STATE_ENDED

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val video = video
        if (savedInstanceState != null || video == null || instance.get() != null) {
            finish()
            return
        }
        instance = WeakReference(this)
        surface = VideoSurface(this)
        surface.holder.setFormat(PixelFormat.TRANSLUCENT)
        surface.addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> onSurfaceLaidOut() }
        content = FrameLayout(this)
        content.addView(
            surface,
            FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT,
                Gravity.CENTER,
            ),
        )
        setContentView(content)
        session = MediaSession(this, "EntePip")
        session.setCallback(
            object : MediaSession.Callback() {
                override fun onPlay() {
                    if (player.playbackState == Player.STATE_ENDED) player.seekToDefaultPosition()
                    player.play()
                }

                override fun onPause() {
                    player.pause()
                }
            },
        )
        session.isActive = true
        player = ExoPlayer.Builder(this).build()
        player.addListener(this)
        player.setVideoSurfaceView(surface)
        player.setHandleAudioBecomingNoisy(true)
        load(video, play = false)
    }

    override fun onResume() {
        super.onResume()
        canEnterPip = true
        if (!surface.isLayoutRequested) enterPipWhenReady()
    }

    override fun onPause() {
        super.onPause()
        canEnterPip = false
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        enterPip()
    }

    override fun onStart() {
        super.onStart()
        isStopped = false
        if (resumeOnStart) player.play()
        resumeOnStart = false
    }

    override fun onStop() {
        super.onStop()
        isStopped = true
        if (!isInPictureInPictureMode) {
            close()
            return
        }
        resumeOnStart = player.playWhenReady
        player.pause()
    }

    override fun onDestroy() {
        if (instance.get() === this) {
            instance.clear()
            end("CLOSED")
        }
        if (::player.isInitialized) {
            player.release()
            session.release()
        }
        super.onDestroy()
    }

    override fun onPictureInPictureModeChanged(
        isInPictureInPictureMode: Boolean,
        newConfig: Configuration,
    ) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        when {
            isInPictureInPictureMode -> {
                hasEnteredPip = true
                content.setBackgroundColor(Color.BLACK)
                player.play()
                completeStart()
            }
            isStopped -> close()
            else -> restoreIfExpanded()
        }
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) restoreIfExpanded()
    }

    override fun onPlaybackStateChanged(playbackState: Int) {
        completeStart()
    }

    override fun onVideoSizeChanged(videoSize: VideoSize) {
        if (videoSize.width == 0 || videoSize.height == 0) return
        surface.aspectRatio = videoSize.width * videoSize.pixelWidthHeightRatio / videoSize.height
    }

    override fun onPlayerError(error: PlaybackException) {
        fail("LOAD_FAILED", error.message)
    }

    override fun onEvents(player: Player, events: Player.Events) {
        surface.keepScreenOn = player.isPlaying
        session.setPlaybackState(
            PlaybackState.Builder()
                .setActions(
                    PlaybackState.ACTION_PLAY or
                        PlaybackState.ACTION_PAUSE or
                        PlaybackState.ACTION_PLAY_PAUSE,
                )
                .setState(
                    if (isPlaying) PlaybackState.STATE_PLAYING else PlaybackState.STATE_PAUSED,
                    player.currentPosition,
                    player.playbackParameters.speed,
                )
                .build(),
        )
    }

    private fun load(
        video: PipVideo,
        play: Boolean,
    ) {
        val secureFlag = WindowManager.LayoutParams.FLAG_SECURE
        window.setFlags(if (video.isSecure) secureFlag else 0, secureFlag)
        player.setAudioAttributes(audioAttributes, !video.muted)
        player.volume = if (video.muted) 0f else 1f
        player.repeatMode = if (video.loop) Player.REPEAT_MODE_ONE else Player.REPEAT_MODE_OFF
        player.setPlaybackSpeed(video.speed)
        player.setMediaItem(video.mediaItem, video.positionMs)
        player.playWhenReady = play
        player.prepare()
    }

    private fun completeStart() {
        val result = pending ?: return
        if (!hasEnteredPip || !isInPictureInPictureMode) return
        val state = player.playbackState
        if (state != Player.STATE_READY && state != Player.STATE_ENDED) return
        result.success(null)
        pending = null
        hold(video, null)
    }

    private fun fail(
        code: String,
        message: String? = null,
    ) {
        val previous = fallback
        if (pending == null || previous == null || !hasEnteredPip) {
            close(code, message)
            return
        }
        endPending(code, message)
        hold(previous, null)
        load(previous, resumeFallback)
    }

    private fun restoreIfExpanded() {
        if (!hasEnteredPip || isInPictureInPictureMode || !hasWindowFocus() || isFinishing) return
        val restoring = video.takeIf { pending == null }
        val positionMs = player.currentPosition
        val wasPlaying = isPlaying
        packageManager.getLaunchIntentForPackage(packageName)?.let(::startActivity)
        close()
        restoring?.owner?.restore(restoring.path, positionMs, wasPlaying)
    }

    private fun close(
        code: String = "CLOSED",
        message: String? = null,
    ) {
        if (instance.get() === this) {
            instance.clear()
            end(code, message)
        }
        player.removeListener(this)
        player.pause()
        finishAndRemoveTask()
    }

    private fun onSurfaceLaidOut() {
        if (hasRequestedPip) updatePipParams(enter = false) else enterPipWhenReady()
    }

    private fun enterPipWhenReady() {
        if (canEnterPip && surface.aspectRatio > 0f) enterPip()
    }

    private fun enterPip() {
        if (hasRequestedPip || isFinishing) return
        hasRequestedPip = true
        if (!updatePipParams(enter = true)) close("START_FAILED")
    }

    private fun updatePipParams(enter: Boolean): Boolean {
        val params = pipParams()
        return try {
            if (enter) {
                enterPictureInPictureMode(params)
            } else {
                setPictureInPictureParams(params)
                true
            }
        } catch (e: IllegalArgumentException) {
            false
        } catch (e: IllegalStateException) {
            false
        }
    }

    private fun pipParams(): PictureInPictureParams {
        val builder = PictureInPictureParams.Builder()
        val size = player.videoSize
        if (size.width > 0 && size.height > 0) {
            val ratio = Rational((size.width * size.pixelWidthHeightRatio).roundToInt(), size.height)
            builder.setAspectRatio(ratio.coerceIn(minAspectRatio, maxAspectRatio))
        }
        val hint = Rect()
        if (surface.getGlobalVisibleRect(hint)) builder.setSourceRectHint(hint)
        return builder.build()
    }

    private class VideoSurface(
        context: Context,
    ) : SurfaceView(context) {
        var aspectRatio = 0f
            set(value) {
                if (field == value) return
                field = value
                requestLayout()
            }

        override fun onMeasure(
            widthMeasureSpec: Int,
            heightMeasureSpec: Int,
        ) {
            super.onMeasure(widthMeasureSpec, heightMeasureSpec)
            if (aspectRatio <= 0f) return
            val width = measuredWidth
            val height = measuredHeight
            if (width > height * aspectRatio) {
                setMeasuredDimension((height * aspectRatio).roundToInt(), height)
            } else {
                setMeasuredDimension(width, (width / aspectRatio).roundToInt())
            }
        }
    }

    internal companion object {
        private const val START_TIMEOUT_MS = 10_000L
        private val minAspectRatio = Rational(100, 239)
        private val maxAspectRatio = Rational(239, 100)
        private val audioAttributes =
            AudioAttributes.Builder()
                .setUsage(C.USAGE_MEDIA)
                .setContentType(C.AUDIO_CONTENT_TYPE_MOVIE)
                .build()
        private val handler = Handler(Looper.getMainLooper())
        private var instance = WeakReference<PipActivity>(null)
        private var video: PipVideo? = null
        private var fallback: PipVideo? = null
        private var resumeFallback = false
        private var pending: MethodChannel.Result? = null

        fun start(
            context: Context,
            next: PipVideo,
            result: MethodChannel.Result,
        ) {
            val activity = instance.get()
            if (activity != null && pending == null) {
                fallback = video?.copy(positionMs = activity.player.currentPosition)
                resumeFallback = activity.player.playWhenReady
            }
            endPending("REPLACED")
            hold(next, fallback)
            pending = result
            if (activity != null) {
                activity.load(next, play = activity.hasEnteredPip)
            } else {
                context.startActivity(
                    Intent(context, PipActivity::class.java)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_NO_ANIMATION),
                )
            }
            handler.postDelayed({
                if (pending !== result) return@postDelayed
                instance.get()?.fail("TIMEOUT") ?: end("TIMEOUT")
            }, START_TIMEOUT_MS)
        }

        fun stop() {
            instance.get()?.close() ?: end("CLOSED")
        }

        fun release(owner: PipOwner) {
            if (video?.owner === owner) stop()
        }

        private fun endPending(
            code: String,
            message: String? = null,
        ) {
            pending?.error(code, message, null)
            pending = null
        }

        private fun end(
            code: String,
            message: String? = null,
        ) {
            endPending(code, message)
            hold(null, null)
        }

        private fun hold(
            next: PipVideo?,
            nextFallback: PipVideo?,
        ) {
            val owners = listOfNotNull(video, fallback, next, nextFallback).map { it.owner }.distinct()
            video = next
            fallback = nextFallback
            val held = listOfNotNull(next, nextFallback)
            for (owner in owners) {
                owner.reportHeld(held.filter { it.owner === owner }.map { it.path })
            }
        }
    }
}
