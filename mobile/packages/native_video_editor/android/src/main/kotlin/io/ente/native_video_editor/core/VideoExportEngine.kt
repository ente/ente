package io.ente.native_video_editor.core

import android.content.Context
import android.media.MediaExtractor
import android.media.MediaFormat
import android.net.Uri
import android.os.Handler
import android.os.Looper
import androidx.media3.common.C
import androidx.media3.common.Effect
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.audio.SonicAudioProcessor
import androidx.media3.common.audio.SpeedProvider
import androidx.media3.common.util.ExperimentalApi
import androidx.media3.common.util.UnstableApi
import androidx.media3.common.util.Size
import androidx.media3.effect.Crop
import androidx.media3.effect.Presentation
import androidx.media3.effect.ScaleAndRotateTransformation
import androidx.media3.transformer.Composition
import androidx.media3.transformer.DefaultEncoderFactory
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.EditedMediaItemSequence
import androidx.media3.transformer.Effects
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ExportResult
import androidx.media3.transformer.InAppMp4Muxer
import androidx.media3.muxer.BufferInfo
import androidx.media3.muxer.Muxer
import androidx.media3.transformer.ProgressHolder
import androidx.media3.transformer.Transformer
import androidx.media3.transformer.VideoEncoderSettings
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import java.io.File
import java.nio.ByteBuffer
import kotlin.math.max
import kotlin.math.roundToInt
import kotlin.math.roundToLong

@UnstableApi
class VideoExportEngine(
    private val context: Context,
    private val metadataReader: VideoMetadataReader
) {
    suspend fun processVideo(
        request: VideoEditRequest,
        onProgress: ((Float) -> Unit)? = null
    ): VideoEditResult = withContext(Dispatchers.IO) {
        val inputFile = File(request.inputPath).canonicalFile
        val outputFile = File(request.outputPath).canonicalFile
        require(inputFile.isFile && inputFile != outputFile) {
            "Input must be a video file and output must be a different path"
        }

        try {
            val clipRange = resolveVideoClipRangeUs(
                videoDurationUs = getVideoTrackDurationUs(inputFile.path),
                requestedStartUs = request.trimStartMs?.times(1_000L),
                requestedEndUs = request.trimEndMs?.times(1_000L)
            )
            val mediaItem = buildMediaItem(inputFile, clipRange)
            val hasCompressionTarget = request.maxHeight != null || request.videoBitrate != null
            val videoInfo = if (request.crop != null || hasCompressionTarget) {
                metadataReader.read(inputFile.path)
            } else {
                null
            }
            val effects = buildVideoEffects(
                videoInfo = videoInfo,
                crop = request.crop,
                rotateDegrees = request.rotateDegrees,
                maxHeight = request.maxHeight,
                forcePresentation = request.videoBitrate != null
            )
            val audioProcessors = if (request.speed != 1f) {
                listOf(SonicAudioProcessor().apply { setPitch(1f / request.speed) })
            } else {
                emptyList()
            }
            val editedMediaItem = EditedMediaItem.Builder(mediaItem).apply {
                if (request.speed != 1f) {
                    setSpeed(ConstantSpeedProvider(request.speed))
                }
                if (effects.isNotEmpty() || audioProcessors.isNotEmpty()) {
                    setEffects(Effects(audioProcessors, effects))
                }
            }.build()
            @Suppress("DEPRECATION")
            val sequence = EditedMediaItemSequence.Builder(listOf(editedMediaItem)).build()
            val compositionBuilder = Composition.Builder(listOf(sequence))
            if (hasCompressionTarget) {
                compositionBuilder.setHdrMode(Composition.HDR_MODE_TONE_MAP_HDR_TO_SDR_USING_OPEN_GL)
            }
            val composition = compositionBuilder.build()

            val transcodeVideo = effects.isNotEmpty() || request.speed != 1f || hasCompressionTarget
            val effectiveVideoBitrate = request.videoBitrate?.let { requestedBitrate ->
                val sourceBitrate = videoInfo?.bitrate
                if (sourceBitrate != null && sourceBitrate > 0 && sourceBitrate < requestedBitrate.toLong()) {
                    sourceBitrate.toInt()
                } else {
                    requestedBitrate
                }
            }
            val exportResult = withContext(Dispatchers.Main) {
                export(
                    composition = composition,
                    outputPath = outputFile.path,
                    transcodeVideo = transcodeVideo,
                    optimizeTrim = request.trimStartMs != null && !transcodeVideo,
                    maxDurationUs = if (request.speed != 1f) {
                        ((clipRange.endUs - clipRange.startUs) / request.speed.toDouble()).roundToLong()
                    } else {
                        null
                    },
                    videoBitrate = effectiveVideoBitrate,
                    onProgress = onProgress
                )
            }
            require(outputFile.isFile && outputFile.length() > 0) {
                "Output file was not created"
            }
            val isReEncoded = when (exportResult.videoConversionProcess) {
                ExportResult.CONVERSION_PROCESS_TRANSCODED,
                ExportResult.CONVERSION_PROCESS_TRANSMUXED_AND_TRANSCODED -> true
                else -> false
            }
            VideoEditResult(request.outputPath, isReEncoded)
        } catch (error: CancellationException) {
            outputFile.delete()
            throw error
        } catch (error: Exception) {
            outputFile.delete()
            throw VideoProcessingException("Video processing failed: ${error.message}", error)
        }
    }

    suspend fun exportSlideshow(
        request: SlideshowExportRequest,
        onProgress: ((Float) -> Unit)? = null
    ): String = withContext(Dispatchers.IO) {
        val outputFile = File(request.outputPath).canonicalFile
        require(
            request.items.all { File(it.path).canonicalFile != outputFile } &&
                request.music?.let { File(it.path).canonicalFile } != outputFile &&
                request.opening?.let { File(it.path).canonicalFile } != outputFile &&
                request.endingPath?.let { File(it).canonicalFile } != outputFile
        ) { "Slideshow output must differ from its input paths" }

        val composer = SlideshowComposer(context, request.width, request.height)
        try {
            val composition = composer.compose(request)
            withContext(Dispatchers.Main) {
                export(
                    composition = composition,
                    outputPath = outputFile.path,
                    transcodeVideo = true,
                    optimizeTrim = false,
                    maxDurationUs = null,
                    videoBitrate = request.videoBitrate,
                    maxFramesInEncoder = SLIDESHOW_MAX_FRAMES_IN_ENCODER,
                    onProgress = onProgress
                )
            }
            require(outputFile.isFile && outputFile.length() > 0) {
                "Output file was not created"
            }
            request.outputPath
        } catch (error: CancellationException) {
            outputFile.delete()
            throw error
        } catch (error: Exception) {
            outputFile.delete()
            throw VideoProcessingException("Slideshow export failed: ${error.message}", error)
        } finally {
            composer.close()
        }
    }

    internal suspend fun renderSlideshowPhotoEnd(
        photo: SlideshowItem.Photo,
        outputPath: String,
        width: Int,
        height: Int,
        frameRate: Int
    ): String = withContext(Dispatchers.IO) {
        require(outputPath.isNotBlank() && width > 0 && height > 0 && frameRate in 1..60) {
            "Invalid slideshow photo output"
        }
        SlideshowComposer(context, width, height).use {
            it.renderPhotoEnd(photo, outputPath, frameRate)
        }
    }

    private fun buildMediaItem(
        inputFile: File,
        clipRange: VideoClipRangeUs
    ): MediaItem = MediaItem.Builder()
        .setUri(Uri.fromFile(inputFile))
        .setClippingConfiguration(
            MediaItem.ClippingConfiguration.Builder()
                .setStartPositionUs(clipRange.startUs)
                .setEndPositionUs(clipRange.endUs)
                .setStartsAtKeyFrame(false)
                .build()
        )
        .build()

    private fun buildVideoEffects(
        videoInfo: VideoMetadata?,
        crop: VideoCrop?,
        rotateDegrees: Int?,
        maxHeight: Int? = null,
        forcePresentation: Boolean = false
    ): List<Effect> = buildList {
        val cropSize = crop?.let {
            val video = requireNotNull(videoInfo)
            val displayWidth = video.displayWidth
            val displayHeight = video.displayHeight
            require(displayWidth > 0 && displayHeight > 0) {
                "Video dimensions are unavailable"
            }
            require(
                it.x.toLong() + it.width <= displayWidth &&
                    it.y.toLong() + it.height <= displayHeight
            ) { "Crop rectangle exceeds the displayed video" }

            add(
                Crop(
                    -1f + 2f * it.x / displayWidth,
                    -1f + 2f * (it.x + it.width) / displayWidth,
                    1f - 2f * (it.y + it.height) / displayHeight,
                    1f - 2f * it.y / displayHeight
                )
            )
            Size(it.width, it.height)
        }

        if (rotateDegrees != null && rotateDegrees != 0) {
            add(
                ScaleAndRotateTransformation.Builder()
                    .setRotationDegrees(-rotateDegrees.toFloat())
                    .build()
            )
        }

        val swapsDimensions = rotateDegrees == 90 || rotateDegrees == 270
        if (maxHeight != null || forcePresentation) {
            val sourceWidth = cropSize?.width ?: requireNotNull(videoInfo).displayWidth
            val sourceHeight = cropSize?.height ?: requireNotNull(videoInfo).displayHeight
            require(sourceWidth > 0 && sourceHeight > 0) {
                "Video dimensions are unavailable"
            }
            val orientedWidth = if (swapsDimensions) sourceHeight else sourceWidth
            val orientedHeight = if (swapsDimensions) sourceWidth else sourceHeight
            val shortSide = minOf(orientedWidth, orientedHeight)
            val scale = if (maxHeight != null && shortSide > maxHeight) {
                maxHeight.toDouble() / shortSide
            } else {
                1.0
            }
            val targetWidth = evenDimension((orientedWidth * scale).roundToInt())
            val targetHeight = evenDimension((orientedHeight * scale).roundToInt())
            add(
                Presentation.createForWidthAndHeight(
                    targetWidth,
                    targetHeight,
                    if (cropSize != null) {
                        Presentation.LAYOUT_SCALE_TO_FIT_WITH_CROP
                    } else {
                        Presentation.LAYOUT_SCALE_TO_FIT
                    }
                )
            )
        } else if (cropSize != null) {
            add(
                Presentation.createForWidthAndHeight(
                    if (swapsDimensions) cropSize.height else cropSize.width,
                    if (swapsDimensions) cropSize.width else cropSize.height,
                    Presentation.LAYOUT_SCALE_TO_FIT_WITH_CROP
                )
            )
        }
    }

    private fun evenDimension(value: Int): Int = max(2, (value / 2) * 2)

    @androidx.annotation.OptIn(markerClass = [ExperimentalApi::class])
    private suspend fun export(
        composition: Composition,
        outputPath: String,
        transcodeVideo: Boolean,
        optimizeTrim: Boolean,
        maxDurationUs: Long?,
        videoBitrate: Int? = null,
        maxFramesInEncoder: Int? = null,
        onProgress: ((Float) -> Unit)?
    ): ExportResult = coroutineScope {
        var progressJob: Job? = null
        try {
            suspendCancellableCoroutine { continuation ->
                val transformerBuilder = Transformer.Builder(context)
                if (maxDurationUs != null) {
                    transformerBuilder.setMuxerFactory(DurationLimitedMuxerFactory(maxDurationUs))
                }
                if (transcodeVideo) {
                    transformerBuilder.setVideoMimeType(MimeTypes.VIDEO_H264)
                }
                if (videoBitrate != null) {
                    transformerBuilder.setEncoderFactory(
                        DefaultEncoderFactory.Builder(context)
                            .setRequestedVideoEncoderSettings(
                                VideoEncoderSettings.Builder().setBitrate(videoBitrate).build()
                            )
                            .build()
                    )
                }
                if (optimizeTrim) {
                    transformerBuilder.experimentalSetTrimOptimizationEnabled(true)
                }
                if (maxFramesInEncoder != null) {
                    transformerBuilder.experimentalSetMaxFramesInEncoder(maxFramesInEncoder)
                }
                val transformer = transformerBuilder
                    .addListener(object : Transformer.Listener {
                        override fun onCompleted(
                            composition: Composition,
                            exportResult: ExportResult
                        ) {
                            if (continuation.isActive) {
                                onProgress?.invoke(1f)
                                continuation.resumeWith(Result.success(exportResult))
                            }
                        }

                        override fun onError(
                            composition: Composition,
                            exportResult: ExportResult,
                            exportException: ExportException
                        ) {
                            if (continuation.isActive) {
                                continuation.resumeWith(Result.failure(exportException))
                            }
                        }
                    })
                    .build()

                continuation.invokeOnCancellation {
                    Handler(Looper.getMainLooper()).post(transformer::cancel)
                }
                transformer.start(composition, outputPath)
                progressJob = launch {
                    val holder = ProgressHolder()
                    while (isActive && continuation.isActive) {
                        if (transformer.getProgress(holder) == Transformer.PROGRESS_STATE_AVAILABLE) {
                            onProgress?.invoke(holder.progress / 100f)
                        }
                        delay(100)
                    }
                }
            }
        } finally {
            progressJob?.cancel()
        }
    }

    private fun getVideoTrackDurationUs(videoPath: String): Long {
        val extractor = MediaExtractor()
        return try {
            extractor.setDataSource(videoPath)
            for (index in 0 until extractor.trackCount) {
                val format = extractor.getTrackFormat(index)
                val mimeType = format.getString(MediaFormat.KEY_MIME) ?: continue
                if (mimeType.startsWith("video/")) {
                    require(format.containsKey(MediaFormat.KEY_DURATION)) {
                        "Video track duration is unavailable"
                    }
                    return format.getLong(MediaFormat.KEY_DURATION).also {
                        require(it > 0) { "Video track duration is invalid" }
                    }
                }
            }
            throw IllegalArgumentException("Input has no video track")
        } finally {
            extractor.release()
        }
    }

    private companion object {
        const val SLIDESHOW_MAX_FRAMES_IN_ENCODER = 16
    }
}

@UnstableApi
private class DurationLimitedMuxerFactory(
    private val durationUs: Long,
    private val factory: Muxer.Factory = InAppMp4Muxer.Factory().setVideoDurationUs(durationUs)
) : Muxer.Factory by factory {
    override fun create(path: String): Muxer {
        val muxer = factory.create(path)
        return object : Muxer by muxer {
            override fun writeSampleData(trackId: Int, byteBuffer: ByteBuffer, bufferInfo: BufferInfo) {
                if (bufferInfo.presentationTimeUs < durationUs) {
                    muxer.writeSampleData(trackId, byteBuffer, bufferInfo)
                }
            }
        }
    }
}

@UnstableApi
private class ConstantSpeedProvider(private val speed: Float) : SpeedProvider {
    override fun getSpeed(timeUs: Long): Float = speed

    override fun getNextSpeedChangeTimeUs(timeUs: Long): Long = C.TIME_UNSET
}

internal data class VideoClipRangeUs(val startUs: Long, val endUs: Long)

internal fun resolveVideoClipRangeUs(
    videoDurationUs: Long,
    requestedStartUs: Long?,
    requestedEndUs: Long?
): VideoClipRangeUs {
    val startUs = requestedStartUs ?: 0L
    val endUs = minOf(requestedEndUs ?: videoDurationUs, videoDurationUs)
    require(startUs < endUs) {
        "Trim range does not overlap the video track"
    }
    return VideoClipRangeUs(startUs, endUs)
}

class VideoProcessingException(message: String, cause: Throwable? = null) : Exception(message, cause)
