package io.ente.space

import android.content.Context
import android.graphics.Bitmap
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.media.metrics.LogSessionId
import android.net.Uri
import android.os.Build
import android.util.LruCache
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
internal class MediaClips(private val context: Context) {
    private val encoding = Mutex()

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

    suspend fun cover(file: File, atMs: Long): NewPhoto =
        read({ setDataSource(file.path) }) { videoSize()?.let { cover(atMs, it) } }
            ?: throw ClipException(Strings.clipFailed)

    suspend fun export(
        source: ClipSource,
        edit: ClipEdit,
        file: File,
        onProgress: (Float) -> Unit,
    ): Int = encoding.withLock {
        file.parentFile?.mkdirs()
        try {
            transform(source, edit, file, onProgress)
            withContext(Dispatchers.IO) { postedClipMs(file.length(), durationUs(file)) }
        } catch (_: ExportException) {
            throw ClipException(Strings.clipFailed)
        } catch (_: IOException) {
            throw ClipException(Strings.clipFailed)
        }
    }

    private suspend fun transform(
        source: ClipSource,
        edit: ClipEdit,
        file: File,
        onProgress: (Float) -> Unit,
    ) = coroutineScope {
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
                // Avoids rotated portrait output with metadata flag.
                .setPortraitEncodingEnabled(true)
                .build()
        val watching = launch {
            val progress = ProgressHolder()
            while (true) {
                if (transformer.getProgress(progress) == Transformer.PROGRESS_STATE_AVAILABLE) {
                    onProgress(progress.progress / 100f)
                }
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
        val sequence =
            if (hasSound) EditedMediaItemSequence.withAudioAndVideoFrom(edited)
            else EditedMediaItemSequence.withVideoFrom(edited)
        return Composition.Builder(sequence)
            .setHdrMode(Composition.HDR_MODE_TONE_MAP_HDR_TO_SDR_USING_OPEN_GL)
            .build()
    }
}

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

internal class ClipFrames(private val context: Context, private val source: ClipSource) {
    private val reading = Mutex()
    private val retriever = MediaMetadataRetriever()
    private var isOpen = false
    private val near =
        object : LruCache<Long, ImageBitmap>(16 * 1024 * 1024) {
            override fun sizeOf(key: Long, value: ImageBitmap) =
                (value.width * value.height * 4).coerceAtLeast(1)
        }

    suspend fun near(atMs: Long, side: Int): ImageBitmap? = reading.withLock {
        near.get(atMs)
            ?: read(atMs, side, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)?.also {
                near.put(atMs, it)
            }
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
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
                        retriever.getScaledFrameAtTime(us, option, side, side)
                    } else retriever.getFrameAtTime(us, option)?.let { scaledToFit(it, side) }
                frame?.asImageBitmap()
            } catch (_: RuntimeException) {
                null
            }
        }
}

private fun scaledToFit(frame: Bitmap, side: Int): Bitmap {
    if (frame.width <= side && frame.height <= side) return frame
    val scale = min(side.toFloat() / frame.width, side.toFloat() / frame.height)
    val width = (frame.width * scale).toInt().coerceAtLeast(1)
    val height = (frame.height * scale).toInt().coerceAtLeast(1)
    val scaled = Bitmap.createScaledBitmap(frame, width, height, true)
    if (scaled !== frame) frame.recycle()
    return scaled
}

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
