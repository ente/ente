package io.ente.space

import android.content.Context
import android.graphics.Bitmap
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.media.metrics.LogSessionId
import android.net.Uri
import android.os.Build
import androidx.annotation.OptIn
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.unit.IntSize
import androidx.core.net.toUri
import androidx.media3.common.Format
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.util.UnstableApi
import androidx.media3.effect.FrameDropEffect
import androidx.media3.effect.Presentation
import androidx.media3.transformer.Codec
import androidx.media3.transformer.Composition
import androidx.media3.transformer.DefaultEncoderFactory
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.EditedMediaItemSequence
import androidx.media3.transformer.Effects
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ExportResult
import androidx.media3.transformer.ProgressHolder
import androidx.media3.transformer.Transformer
import androidx.media3.transformer.VideoEncoderSettings
import io.ente.space.bindings.NewPhoto
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlin.math.min
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

private const val FrameRate = 30f

internal val Context.clipFolder
    get() = File(cacheDir, "clips")

@OptIn(UnstableApi::class)
internal class MediaClips(private val context: Context) : ClipExporter {
    // Phones have few encoders, so clips wait for one another.
    private val encoding = Mutex()

    // Null when nothing here can play it.
    suspend fun open(uri: Uri): ClipSource? =
        read({ setDataSource(context, uri) }) {
            val duration = number(MediaMetadataRetriever.METADATA_KEY_DURATION)
            val size = videoSize()
            val hasSound = extractMetadata(MediaMetadataRetriever.METADATA_KEY_HAS_AUDIO) == "yes"
            if (duration == 0 || size == null) null
            else ClipSource(uri.toString(), duration.toLong(), size.width, size.height, hasSound)
        }

    suspend fun frame(source: ClipSource, atMs: Long): NewPhoto? {
        val size = clipSize(IntSize(source.width, source.height))
        return read({ setDataSource(context, source.uri.toUri()) }) { cover(atMs, size) }
    }

    override suspend fun cover(file: File, atMs: Long): NewPhoto =
        read({ setDataSource(file.path) }) { videoSize()?.let { cover(atMs, it) } }
            ?: throw ClipException(R.string.clip_failed)

    override suspend fun export(
        source: ClipSource,
        edit: ClipEdit,
        file: File,
        onProgress: (Float) -> Unit,
    ): Int = encoding.withLock {
        file.parentFile?.mkdirs()
        try {
            transform(source, edit, file, onProgress)
            withContext(Dispatchers.IO) { edit.rules.postedClipMs(file.length(), durationUs(file)) }
        } catch (_: ExportException) {
            throw ClipException(R.string.clip_failed)
        } catch (_: IOException) {
            throw ClipException(R.string.clip_failed)
        }
    }

    private suspend fun transform(
        source: ClipSource,
        edit: ClipEdit,
        file: File,
        onProgress: (Float) -> Unit,
    ) = coroutineScope {
        // Setting only what the picture needs leaves AAC sound to be copied as it is, and other
        // sound to become AAC at about 128 kbps.
        val encoders =
            DefaultEncoderFactory.Builder(context)
                .setRequestedVideoEncoderSettings(
                    VideoEncoderSettings.Builder()
                        .setBitrate(4_000_000)
                        .setiFrameIntervalSeconds(2f)
                        .build()
                )
                .build()
        val transformer =
            Transformer.Builder(context)
                .setVideoMimeType(MimeTypes.VIDEO_H264)
                .setAudioMimeType(MimeTypes.AUDIO_AAC)
                .setEncoderFactory(SlowerFrames(encoders))
                // Otherwise a tall video is written on its side, with a note to turn it.
                .setPortraitEncodingEnabled(true)
                .build()
        val watching = launch {
            val progress = ProgressHolder()
            while (true) {
                if (transformer.getProgress(progress) == Transformer.PROGRESS_STATE_AVAILABLE)
                    onProgress(progress.progress / 100f)
                delay(100)
            }
        }
        suspendCancellableCoroutine { continuation ->
            transformer.addListener(
                object : Transformer.Listener {
                    override fun onCompleted(composition: Composition, result: ExportResult) =
                        continuation.resume(Unit)

                    override fun onError(
                        composition: Composition,
                        result: ExportResult,
                        exception: ExportException,
                    ) = continuation.resumeWithException(exception)
                }
            )
            continuation.invokeOnCancellation { transformer.cancel() }
            transformer.start(composition(source, edit), file.path)
        }
        watching.cancel()
    }

    private fun composition(source: ClipSource, edit: ClipEdit): Composition {
        val size = clipSize(IntSize(source.width, source.height))
        val item =
            MediaItem.Builder()
                .setUri(source.uri)
                .setClippingConfiguration(
                    MediaItem.ClippingConfiguration.Builder()
                        .setStartPositionMs(edit.startMs)
                        .setEndPositionMs(edit.cutEndMs)
                        .build()
                )
                .build()
        val video =
            listOf(
                FrameDropEffect.createDefaultFrameDropEffect(FrameRate),
                Presentation.createForWidthAndHeight(
                    size.width,
                    size.height,
                    Presentation.LAYOUT_STRETCH_TO_FIT,
                ),
            )
        val hasSound = edit.sound && source.hasSound
        val edited =
            listOf(
                EditedMediaItem.Builder(item)
                    .setRemoveAudio(!hasSound)
                    .setEffects(Effects(emptyList(), video))
                    .build()
            )
        // Asked for sound that is not there, Media3 would write a silent track.
        val sequence =
            if (hasSound) EditedMediaItemSequence.withAudioAndVideoFrom(edited)
            else EditedMediaItemSequence.withVideoFrom(edited)
        return Composition.Builder(sequence)
            .setHdrMode(Composition.HDR_MODE_TONE_MAP_HDR_TO_SDR_USING_OPEN_GL)
            .build()
    }
}

// An encoder plans its key frames and its bitrate for the frames it is told to expect, which would
// be the source's and not the ones that are left of them.
@OptIn(UnstableApi::class)
private class SlowerFrames(private val encoders: Codec.EncoderFactory) :
    Codec.EncoderFactory by encoders {
    override fun createForVideoEncoding(format: Format, logSessionId: LogSessionId?): Codec =
        encoders.createForVideoEncoding(
            format.buildUpon().setFrameRate(min(format.frameRate, FrameRate)).build(),
            logSessionId,
        )

    override fun audioNeedsEncoding() = encoders.audioNeedsEncoding()

    override fun videoNeedsEncoding() = encoders.videoNeedsEncoding()
}

// Small frames for the editor, from a source that stays open while it is on screen.
internal class ClipFrames(private val context: Context, private val source: ClipSource) {
    private val reading = Mutex()
    private val retriever = MediaMetadataRetriever()
    private var isOpen = false
    private val near = mutableMapOf<Long, ImageBitmap?>()

    // The closest key frame, which is quick.
    suspend fun near(atMs: Long, side: Int): ImageBitmap? = reading.withLock {
        near.getOrPut(atMs) { read(atMs, side, MediaMetadataRetriever.OPTION_CLOSEST_SYNC) }
    }

    suspend fun at(atMs: Long, side: Int): ImageBitmap? = reading.withLock {
        read(atMs, side, MediaMetadataRetriever.OPTION_CLOSEST)
    }

    suspend fun close() = reading.withLock { withContext(Dispatchers.IO) { retriever.release() } }

    private suspend fun read(atMs: Long, side: Int, option: Int): ImageBitmap? =
        withContext(Dispatchers.IO) {
            try {
                if (!isOpen) retriever.setDataSource(context, source.uri.toUri())
                isOpen = true
                val us = atMs * 1000
                val frame =
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1)
                        retriever.getScaledFrameAtTime(us, option, side, side)
                    else retriever.getFrameAtTime(us, option)
                frame?.asImageBitmap()
            } catch (_: RuntimeException) {
                null
            }
        }
}

// Android answers a file it cannot read with one of several runtime exceptions.
private suspend fun <T> read(
    open: MediaMetadataRetriever.() -> Unit,
    work: MediaMetadataRetriever.() -> T?,
): T? =
    withContext(Dispatchers.IO) {
        val retriever = MediaMetadataRetriever()
        try {
            retriever.open()
            retriever.work()
        } catch (_: RuntimeException) {
            null
        } finally {
            retriever.release()
        }
    }

private fun MediaMetadataRetriever.number(key: Int): Int = extractMetadata(key)?.toInt() ?: 0

private fun MediaMetadataRetriever.videoSize(): IntSize? {
    val width = number(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)
    val height = number(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)
    if (width == 0 || height == 0) return null
    val onItsSide = number(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION) % 180 != 0
    return if (onItsSide) IntSize(height, width) else IntSize(width, height)
}

// The server is told the size of the cover as the size of the video, so they have to match.
private fun MediaMetadataRetriever.cover(atMs: Long, size: IntSize): NewPhoto? {
    val frame: Bitmap =
        getFrameAtTime(atMs * 1000, MediaMetadataRetriever.OPTION_CLOSEST) ?: return null
    val bytes = ByteArrayOutputStream()
    Bitmap.createScaledBitmap(frame, size.width, size.height, true)
        .compress(Bitmap.CompressFormat.JPEG, 82, bytes)
    return NewPhoto(bytes.toByteArray(), size.width, size.height, null)
}

private fun durationUs(file: File): Long {
    val extractor = MediaExtractor()
    try {
        extractor.setDataSource(file.path)
        return (0 until extractor.trackCount).maxOf {
            extractor.getTrackFormat(it).getLong(MediaFormat.KEY_DURATION)
        }
    } finally {
        extractor.release()
    }
}
