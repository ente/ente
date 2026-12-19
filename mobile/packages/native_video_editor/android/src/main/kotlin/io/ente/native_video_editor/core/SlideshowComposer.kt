package io.ente.native_video_editor.core

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.PorterDuff
import android.graphics.PorterDuffXfermode
import android.graphics.Rect
import android.graphics.RectF
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Build
import android.util.Log
import androidx.exifinterface.media.ExifInterface
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.OverlaySettings
import androidx.media3.common.VideoFrameProcessingException
import androidx.media3.common.audio.AudioProcessor
import androidx.media3.common.audio.BaseAudioProcessor
import androidx.media3.common.audio.DefaultGainProvider
import androidx.media3.common.audio.GainProcessor
import androidx.media3.common.util.ConstantRateTimestampIterator
import androidx.media3.common.util.MediaFormatUtil
import androidx.media3.common.util.Size
import androidx.media3.common.util.UnstableApi
import androidx.media3.effect.BitmapOverlay
import androidx.media3.effect.MatrixTransformation
import androidx.media3.effect.OverlayEffect
import androidx.media3.effect.Presentation
import androidx.media3.effect.StaticOverlaySettings
import androidx.media3.inspector.MediaExtractorCompat
import androidx.media3.transformer.Composition
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.EditedMediaItemSequence
import androidx.media3.transformer.Effects
import java.io.Closeable
import java.io.File
import java.io.FileOutputStream
import java.nio.ByteBuffer
import java.util.UUID
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sqrt
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive

@UnstableApi
internal class SlideshowComposer(
    private val context: Context,
    private val frameWidth: Int,
    private val frameHeight: Int
) : Closeable {
    private val workDir = File(context.cacheDir, "slideshow-${UUID.randomUUID()}")
    private val bitmaps = SlideshowBitmapBudget()

    private val frame = RectF(0f, 0f, frameWidth.toFloat(), frameHeight.toFloat())
    private val blackBackground by lazy {
        val file = File(workDir, "black.jpg")
        val bitmap = Bitmap.createBitmap(2, 2, Bitmap.Config.ARGB_8888)
        try {
            bitmap.eraseColor(Color.BLACK)
            FileOutputStream(file).use { bitmap.compress(Bitmap.CompressFormat.JPEG, 100, it) }
        } finally {
            bitmap.recycle()
        }
        file
    }

    private sealed class Segment(val durationUs: Long, val viewport: RectF?) {
        class Photo(
            val file: File,
            val backgroundFile: File,
            val motion: SlideshowMotion,
            durationUs: Long,
            viewport: RectF?
        ) : Segment(durationUs, viewport)

        class Video(
            val file: File,
            val isMuted: Boolean,
            val audioStartUs: Long?,
            val clipEndUs: Long?,
            durationUs: Long,
            val backdrop: VideoBackdrop?,
            viewport: RectF?,
            val scale: Float
        ) : Segment(durationUs, viewport) {
            var placement: VideoPlacement? = null
            val playsAudio get() = audioStartUs != null
            val audioStartsAfterSlot get() = audioStartUs != null && audioStartUs >= durationUs
        }
    }

    private class VideoBackdrop(val backgroundFile: File, val window: Rect)

    suspend fun compose(request: SlideshowExportRequest): Composition {
        require(workDir.mkdirs() || workDir.isDirectory) { "Cannot create slideshow work directory" }
        val outputFile = File(request.outputPath).canonicalFile
        val crossfadeUs = request.crossfadeMs * 1_000L
        val holdFrameUs = (1_000_000L + request.frameRate - 1) / request.frameRate
        val ending = request.endingPath?.let { path ->
            val file = File(path).canonicalFile
            require(file.isFile && file != outputFile) { "Invalid slideshow ending input" }
            val format = videoFormats(file).singleOrNull()
            require(
                format != null &&
                    format.intOrNull(MediaFormat.KEY_WIDTH) == frameWidth &&
                    format.intOrNull(MediaFormat.KEY_HEIGHT) == frameHeight &&
                    format.intOr(MediaFormat.KEY_ROTATION, 0) == 0 &&
                    format.floatOr(MediaFormatUtil.KEY_PIXEL_WIDTH_HEIGHT_RATIO_FLOAT, 1f) == 1f
            ) {
                "Slideshow ending must match the output size"
            }
            val presentation = Presentation.createForWidthAndHeight(
                frameWidth,
                frameHeight,
                Presentation.LAYOUT_SCALE_TO_FIT
            )
            EditedMediaItem.Builder(MediaItem.fromUri(Uri.fromFile(file)))
                .setDurationUs(format.getLong(MediaFormat.KEY_DURATION))
                .setFrameRate(request.frameRate)
                .setRemoveAudio(true)
                .setEffects(Effects(emptyList(), listOf(presentation)))
                .build()
        }
        fun openingLayer(
            index: Int,
            startUs: Long,
            path: String,
            settings: SlideshowOpening,
            opacity: List<Float>
        ): OpeningOverlay {
            val file = File(path).canonicalFile
            require(file.isFile && file != outputFile) { "Invalid slideshow opening input" }
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(file.path, bounds)
            require(
                bounds.outMimeType == MimeTypes.IMAGE_PNG &&
                    bounds.outWidth == frameWidth &&
                    bounds.outHeight == frameHeight
            ) { "Slideshow opening must be a PNG matching the output size" }
            return OpeningOverlay(
                index = index,
                segmentStartUs = startUs,
                budget = bitmaps,
                holdMs = settings.holdMs,
                fadeMs = settings.fadeMs,
                frameRate = request.frameRate,
                samples = opacity,
                arrivalOffsetY = settings.arrivalOffsetY
            ) {
                val options = BitmapFactory.Options().apply {
                    inPreferredConfig = Bitmap.Config.ARGB_8888
                    inPremultiplied = false
                }
                BitmapFactory.decodeFile(file.path, options)
                    ?: throw IllegalStateException("Cannot decode slideshow opening")
            }
        }
        val segments = request.items.mapIndexed { index, item ->
            currentCoroutineContext().ensureActive()
            val file = File(item.path).canonicalFile
            require(file.isFile && file != outputFile) { "Invalid slideshow input: ${item.path}" }
            when (item) {
                is SlideshowItem.Photo -> preparePhoto(item, file, index, outputFile)

                is SlideshowItem.Video -> {
                    val fullDurationUs = mediaDurationUs(file)
                    val clipEndUs = item.maxDurationMs
                        ?.times(1_000L)
                        ?.takeIf { it < fullDurationUs }
                    Segment.Video(
                        file = file,
                        isMuted = item.isMuted,
                        audioStartUs = if (item.isMuted) null else readAudioStartUs(file),
                        clipEndUs = clipEndUs,
                        durationUs = clipEndUs ?: fullDurationUs,
                        backdrop = if (item.viewport == null && item.scale == null) videoBackdrop(file, index) else null,
                        viewport = item.viewport?.toPixels(),
                        scale = item.scale ?: 1f
                    )
                }
            }
        }

        val videoAudioGain = request.music?.videoAudioGain?.toFloat()
        var previousPhoto: PhotoOverlay? = null
        var nextStartUs = 0L
        val videoItems = segments.mapIndexed { index, segment ->
            val segmentStartUs = nextStartUs
            nextStartUs += segment.durationUs
            val previousOverlay = previousPhoto
            val viewport = segment.viewport ?: frame
            val mask = segment.viewport?.takeIf {
                it != frame && (segment !is Segment.Video || segment.scale > 1f)
            }?.let { viewportMask(index, it) }
            val viewerDissolve = segment.viewport != null
            val dissolve = if (index == 0 || crossfadeUs <= 0) {
                null
            } else {
                DissolveOverlay(
                    index = index,
                    budget = bitmaps,
                    crossfadeUs = crossfadeUs,
                    viewerDissolve = viewerDissolve,
                    load = {
                        previousFrame(segments[index - 1], previousOverlay?.loadedBitmap, request.frameRate)
                            .also { previousOverlay?.releaseBitmap() }
                    }
                )
            }
            val dissolveShadow = dissolve?.takeIf { viewerDissolve }?.let {
                DissolveShadow(index, bitmaps, crossfadeUs, frameWidth, frameHeight)
            }
            val presentation = Presentation.createForWidthAndHeight(
                frameWidth,
                frameHeight,
                if (segment is Segment.Photo) {
                    Presentation.LAYOUT_STRETCH_TO_FIT
                } else {
                    Presentation.LAYOUT_SCALE_TO_FIT
                }
            )
            val title = request.opening?.takeIf {
                segmentStartUs / 1_000 < it.holdMs + it.fadeMs
            }?.let { settings ->
                listOfNotNull(
                    openingLayer(index, segmentStartUs, settings.path, settings, settings.titleOpacity),
                    settings.subtitlePath?.let {
                        openingLayer(index, segmentStartUs, it, settings, settings.subtitleOpacity)
                    }
                )
            }.orEmpty()
            when (segment) {
                is Segment.Photo -> {
                    val holdForEnding = ending != null && index == segments.lastIndex
                    val lastMotionFrameUs = if (holdForEnding) {
                        finalFrameSampleUs(segment.durationUs, request.frameRate).also { lastUs ->
                            require(dissolve == null || lastUs >= crossfadeUs) {
                                "The final slideshow photo must finish dissolving before the ending"
                            }
                            val openingSettings = request.opening
                            require(
                                title.isEmpty() || openingSettings == null ||
                                    (segmentStartUs + lastUs) / 1_000 >= openingSettings.holdMs + openingSettings.fadeMs
                            ) { "The slideshow opening must finish fading before the ending" }
                        }
                    } else if (segment.viewport != null) {
                        finalFrameSampleUs(segment.durationUs, request.frameRate)
                    } else {
                        segment.durationUs
                    }
                    val photo = PhotoOverlay(
                        index = index,
                        budget = bitmaps,
                        durationUs = segment.durationUs,
                        lastMotionFrameUs = lastMotionFrameUs,
                        motion = segment.motion,
                        frameWidth = frameWidth,
                        frameHeight = frameHeight,
                        viewport = viewport,
                        viewerTiming = segment.viewport != null,
                        load = { decodePhotoForOverlay(segment) }
                    )
                    previousPhoto = photo
                    EditedMediaItem.Builder(
                        MediaItem.Builder()
                            .setUri(Uri.fromFile(segment.backgroundFile))
                            .setMimeType(if (segment.backgroundFile.extension == "png") MimeTypes.IMAGE_PNG else MimeTypes.IMAGE_JPEG)
                            .setImageDurationMs(segment.durationUs / 1_000L)
                            .build()
                    )
                        .setFrameRate(request.frameRate)
                        .apply {
                            if (holdForEnding) setDurationUs(segment.durationUs + holdFrameUs)
                        }
                        .setEffects(
                            Effects(
                                emptyList(),
                                listOf(presentation, OverlayEffect(listOfNotNull(photo, mask, dissolveShadow, dissolve) + title))
                            )
                        )
                        .build()
                }

                is Segment.Video -> {
                    previousPhoto = null
                    val backdropOverlay = segment.backdrop?.let {
                        BackdropOverlay(index = index, budget = bitmaps, load = { backdropBitmap(it) })
                    }
                    EditedMediaItem.Builder(videoMediaItem(segment))
                    .setFrameRate(request.frameRate)
                    .setRemoveAudio(segment.isMuted || segment.audioStartsAfterSlot)
                    .setEffects(
                        Effects(
                            listOfNotNull(
                                audioWindow(segment, startsSequence = index == 0),
                                videoAudioGain?.let {
                                    GainProcessor(DefaultGainProvider.Builder(it).build())
                                }
                            ),
                            listOfNotNull(
                                if (segment.viewport != null || segment.scale != 1f) {
                                    VideoPlacement(frameWidth, frameHeight, viewport, segment.scale, segmentStartUs)
                                        .also { segment.placement = it }
                                } else {
                                    presentation
                                },
                                (listOfNotNull(backdropOverlay, mask, dissolveShadow, dissolve) + title)
                                    .takeIf { it.isNotEmpty() }
                                    ?.let(::OverlayEffect)
                            )
                        )
                    )
                    .build()
                }
            }
        } + listOfNotNull(ending)

        val musicSettings = request.music
        val musicFile = musicSettings?.let { File(it.path).canonicalFile }
        val musicDurationUs = musicFile?.let {
            require(it.isFile && it != outputFile) { "Invalid slideshow music: ${it.path}" }
            mediaDurationUs(it)
        }
        val playsVideoAudio = segments.any { it is Segment.Video && !it.isMuted }
        val hasAudio = musicDurationUs != null || playsVideoAudio

        @Suppress("DEPRECATION")
        val sequences = mutableListOf(
            EditedMediaItemSequence.Builder(videoItems)
                .experimentalSetForceAudioTrack(hasAudio)
                .build()
        )
        if (musicSettings != null && musicFile != null && musicDurationUs != null) {
            val endingDurationUs = ending?.let { it.durationUs + holdFrameUs } ?: 0L
            sequences.add(musicSequence(segments, musicFile, musicDurationUs, musicSettings, endingDurationUs))
        }
        return Composition.Builder(sequences)
            .setHdrMode(Composition.HDR_MODE_TONE_MAP_HDR_TO_SDR_USING_OPEN_GL)
            .build()
    }

    suspend fun renderPhotoEnd(photo: SlideshowItem.Photo, outputPath: String, frameRate: Int): String {
        val input = File(photo.path).canonicalFile
        val output = File(outputPath).canonicalFile
        require(input.isFile && input != output && !output.isDirectory) {
            "Invalid slideshow photo or output path"
        }
        require(workDir.mkdirs() || workDir.isDirectory) { "Cannot create slideshow work directory" }
        val segment = preparePhoto(photo, input, 0, output)
        currentCoroutineContext().ensureActive()
        val frame = previousFrame(
            segment,
            decodedPhoto = null,
            frameRate = frameRate,
            isEnding = true
        )
        try {
            currentCoroutineContext().ensureActive()
            output.parentFile?.mkdirs()
            try {
                FileOutputStream(output).use { stream ->
                    check(frame.compress(Bitmap.CompressFormat.PNG, 100, stream)) {
                        "Cannot write final slideshow photo"
                    }
                }
                currentCoroutineContext().ensureActive()
            } catch (error: Exception) {
                output.delete()
                throw error
            }
            return outputPath
        } finally {
            frame.recycle()
        }
    }

    private fun SlideshowViewport.toPixels() = RectF(
        left * frameWidth, top * frameHeight, right * frameWidth, bottom * frameHeight
    )

    private fun preparePhoto(
        photo: SlideshowItem.Photo,
        file: File,
        index: Int,
        output: File
    ): Segment.Photo {
        val background = photo.backgroundPath?.let { path ->
            File(path).canonicalFile.also {
                require(it.isFile && it != output) { "Invalid slideshow background" }
            }
        } ?: if (photo.viewport != null) blackBackground
        else writeBackground(decodePhoto(file, maxLongSide = BACKGROUND_SAMPLE_SIZE), index)
        return Segment.Photo(
            file = file,
            backgroundFile = background,
            motion = photo.motion,
            durationUs = photo.durationMs * 1_000L,
            viewport = photo.viewport?.toPixels()
        )
    }

    private fun readAudioStartUs(file: File): Long? {
        val extractor = MediaExtractorCompat(context)
        return try {
            extractor.setDataSource(Uri.fromFile(file), 0L)
            val audioTracks = (0 until extractor.trackCount).filter {
                MimeTypes.isAudio(extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME))
            }
            when (audioTracks.size) {
                0 -> null
                1 -> {
                    extractor.selectTrack(audioTracks.single())
                    max(0L, extractor.sampleTime)
                }
                else -> 0L
            }
        } finally {
            extractor.release()
        }
    }

    private fun audioWindow(segment: Segment.Video, startsSequence: Boolean): AudioProcessor? {
        val audioStartUs = segment.audioStartUs
        return when {
            audioStartUs == null -> segment.clipEndUs?.let { AudioWindowProcessor(delayUs = 0, lengthUs = it) }
            segment.audioStartsAfterSlot -> AudioWindowProcessor(delayUs = 0, lengthUs = segment.durationUs)
            startsSequence -> AudioWindowProcessor(delayUs = 0, lengthUs = segment.durationUs - audioStartUs)
            else -> AudioWindowProcessor(delayUs = audioStartUs, lengthUs = segment.durationUs)
        }
    }

    private fun videoMediaItem(segment: Segment.Video): MediaItem {
        val builder = MediaItem.Builder().setUri(Uri.fromFile(segment.file))
        segment.clipEndUs?.let { endUs ->
            builder.setClippingConfiguration(
                MediaItem.ClippingConfiguration.Builder().setEndPositionUs(endUs).build()
            )
        }
        return builder.build()
    }

    private fun musicSequence(
        segments: List<Segment>,
        music: File,
        trackDurationUs: Long,
        settings: SlideshowMusic,
        endingDurationUs: Long
    ): EditedMediaItemSequence {
        val totalUs = segments.sumOf { it.durationUs } + endingDurationUs
        val envelope = MusicEnvelope(
            totalUs = totalUs,
            fadeInUs = settings.fadeInMs * 1_000L,
            fadeOutUs = settings.fadeOutMs * 1_000L,
            duckedMusicGain = settings.duckedMusicGain,
            duckFadeUs = settings.duckFadeMs * 1_000L,
            videoAudio = videoAudioRanges(segments)
        )
        @Suppress("DEPRECATION")
        val builder = EditedMediaItemSequence.Builder().experimentalSetForceAudioTrack(true)
        var offsetUs = 0L
        while (offsetUs < totalUs) {
            val clipUs = min(totalUs - offsetUs, trackDurationUs)
            builder.addItem(
                EditedMediaItem.Builder(
                    MediaItem.Builder()
                        .setUri(Uri.fromFile(music))
                        .setClippingConfiguration(
                            MediaItem.ClippingConfiguration.Builder()
                                .setEndPositionUs(clipUs)
                                .build()
                        )
                        .build()
                )
                    .setEffects(
                        Effects(
                            listOf(GainProcessor(MusicGainProvider(offsetUs, envelope))),
                            emptyList()
                        )
                    )
                    .build()
            )
            offsetUs += clipUs
        }
        return builder.build()
    }

    private fun videoAudioRanges(segments: List<Segment>): List<LongRange> {
        val ranges = mutableListOf<LongRange>()
        var startUs = 0L
        for (segment in segments) {
            val endUs = startUs + segment.durationUs
            if (segment is Segment.Video && segment.playsAudio) ranges.add(startUs until endUs)
            startUs = endUs
        }
        return ranges
    }

    private fun videoBackdrop(video: File, index: Int): VideoBackdrop? {
        val window = videoWindow(video) ?: return null
        if (window == Rect(0, 0, frameWidth, frameHeight)) return null
        val frame = firstFrame(video) ?: return null
        return VideoBackdrop(writeBackground(shrink(frame, BACKGROUND_SAMPLE_SIZE), index), window)
    }

    private fun videoFormats(video: File): List<MediaFormat> {
        val extractor = MediaExtractorCompat(context)
        return try {
            extractor.setDataSource(Uri.fromFile(video), 0L)
            (0 until extractor.trackCount)
                .map(extractor::getTrackFormat)
                .filter { MimeTypes.isVideo(it.getString(MediaFormat.KEY_MIME)) }
        } finally {
            extractor.release()
        }
    }

    private fun videoWindow(video: File): Rect? {
        val videoFormats = videoFormats(video)
        if (videoFormats.size > 1) {
            val trackIds = videoFormats.map { it.intOrNull(TRACK_ID_KEY) }
            if (null in trackIds || trackIds.distinct().size > 1) return null
        }
        return videoFormats.map(::windowFor).distinct().singleOrNull()
    }

    private fun windowFor(format: MediaFormat): Rect {
        val storedWidth = format.getInteger(MediaFormat.KEY_WIDTH)
        val storedHeight = format.getInteger(MediaFormat.KEY_HEIGHT)
        val rotated = format.intOr(MediaFormat.KEY_ROTATION, 0) % 180 != 0
        val width = if (rotated) storedHeight else storedWidth
        val height = if (rotated) storedWidth else storedHeight
        val pixelRatio = format.floatOr(MediaFormatUtil.KEY_PIXEL_WIDTH_HEIGHT_RATIO_FLOAT, 1f)
        val displayWidth = (if (pixelRatio > 1f) (width * pixelRatio).toInt() else width).toFloat()
        val displayHeight = (if (pixelRatio < 1f) (height / pixelRatio).toInt() else height).toFloat()
        val scale = min(frameWidth / displayWidth, frameHeight / displayHeight)
        val sideMargin = windowMargin((frameWidth - displayWidth * scale) / 2)
        val topMargin = windowMargin((frameHeight - displayHeight * scale) / 2)
        return Rect(sideMargin, topMargin, frameWidth - sideMargin, frameHeight - topMargin)
    }

    private fun firstFrame(video: File): Bitmap? {
        val retriever = MediaMetadataRetriever()
        return try {
            retriever.setDataSource(video.path)
            retriever.getFrameAtTime(0L, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
        } catch (error: RuntimeException) {
            Log.w(TAG, "Cannot read a video's first frame; exporting it without a backdrop", error)
            null
        } finally {
            retriever.release()
        }
    }

    private fun backdropBitmap(backdrop: VideoBackdrop): Bitmap {
        val bitmap = BitmapFactory.decodeFile(
            backdrop.backgroundFile.path,
            BitmapFactory.Options().apply { inMutable = true }
        ) ?: throw IllegalStateException("Cannot read slideshow background")
        bitmap.setHasAlpha(true)
        Canvas(bitmap).drawRect(backdrop.window, CLEAR_PAINT)
        return bitmap
    }

    private fun writeBackground(tiny: Bitmap, index: Int): File {
        val background = Bitmap.createBitmap(frameWidth, frameHeight, Bitmap.Config.ARGB_8888)
        try {
            val canvas = Canvas(background)
            val intermediate = Bitmap.createScaledBitmap(
                tiny,
                max(1, tiny.width * BACKGROUND_UPSCALE_STEP),
                max(1, tiny.height * BACKGROUND_UPSCALE_STEP),
                true
            )
            try {
                drawCovered(canvas, intermediate)
            } finally {
                if (intermediate !== tiny) intermediate.recycle()
            }
            val file = File(workDir, "background-$index.jpg")
            FileOutputStream(file).use { stream ->
                require(background.compress(Bitmap.CompressFormat.JPEG, BACKGROUND_JPEG_QUALITY, stream)) {
                    "Cannot write slideshow background"
                }
            }
            return file
        } finally {
            background.recycle()
            tiny.recycle()
        }
    }

    private fun decodePhotoForOverlay(segment: Segment.Photo): Bitmap {
        val maxScale = max(segment.motion.startScale, segment.motion.endScale)
        val photo = decodePhoto(
            segment.file,
            maxLongSide = (max(frameWidth, frameHeight) * maxScale).roundToInt(),
            viewport = segment.viewport,
            scale = maxScale
        )
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU || photo.config != Bitmap.Config.RGBA_1010102) {
            return photo
        }
        return try {
            Bitmap.createBitmap(photo.width, photo.height, Bitmap.Config.ARGB_8888, photo.hasAlpha()).apply {
                Canvas(this).drawBitmap(photo, Matrix(), null)
            }
        } finally {
            photo.recycle()
        }
    }

    private fun viewportMask(index: Int, viewport: RectF): BackdropOverlay {
        val width = if (viewport.width() == frame.width()) 1 else frameWidth
        val height = if (viewport.height() == frame.height()) 1 else frameHeight
        val settings = StaticOverlaySettings.Builder()
            .setScale(frameWidth.toFloat() / width, frameHeight.toFloat() / height)
            .build()
        return BackdropOverlay(index, bitmaps, settings) {
            Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888).apply {
                eraseColor(Color.BLACK)
                Canvas(this).drawRect(viewport, CLEAR_PAINT)
            }
        }
    }

    private fun previousFrame(
        segment: Segment,
        decodedPhoto: Bitmap?,
        frameRate: Int,
        isEnding: Boolean = false
    ): Bitmap {
        fun createFrame() = Bitmap.createBitmap(frameWidth, frameHeight, Bitmap.Config.ARGB_8888).apply {
            eraseColor(Color.BLACK)
        }
        val frame: Bitmap
        when (segment) {
            is Segment.Photo -> {
                val photo = decodedPhoto ?: decodePhotoForOverlay(segment)
                try {
                    frame = createFrame()
                    val canvas = Canvas(frame)
                    val viewport = segment.viewport
                    val matchOverlayAlpha = (isEnding || viewport != null) && photo.hasAlpha()
                    if (matchOverlayAlpha) frame.eraseColor(Color.TRANSPARENT)
                    else drawBackground(canvas, segment.backgroundFile)
                    val motion = segment.motion
                    val progress = if (isEnding || viewport != null || motion.holdMs > 0) {
                        motionProgress(
                            finalFrameSampleUs(segment.durationUs, frameRate),
                            segment.durationUs,
                            motion.holdMs,
                            viewport != null
                        )
                    } else {
                        1f
                    }
                    drawPhoto(
                        canvas,
                        photo,
                        lerp(motion.startScale, motion.endScale, progress),
                        lerp(motion.startX, motion.endX, progress),
                        lerp(motion.startY, motion.endY, progress),
                        viewport ?: this.frame
                    )
                    if (matchOverlayAlpha) {
                        modulateOverlayAlpha(frame)
                        drawBackground(canvas, segment.backgroundFile, BEHIND_PAINT)
                    }
                } finally {
                    if (photo !== decodedPhoto) photo.recycle()
                }
            }

            is Segment.Video -> {
                frame = createFrame()
                val canvas = Canvas(frame)
                segment.backdrop?.let { drawBackground(canvas, it.backgroundFile) }
                val retriever = MediaMetadataRetriever()
                val lastFrame = try {
                    retriever.setDataSource(segment.file.path)
                    val sampleUs = if (segment.viewport != null && segment.clipEndUs != null) {
                        segment.placement?.lastFrameUs?.takeIf { it in 0 until segment.durationUs }
                            ?: finalFrameSampleUs(segment.durationUs, frameRate)
                    } else {
                        max(0L, segment.durationUs - 1)
                    }
                    retriever.getFrameAtTime(sampleUs, MediaMetadataRetriever.OPTION_CLOSEST)
                } finally {
                    retriever.release()
                }
                if (lastFrame != null) {
                    try {
                        drawPhoto(canvas, lastFrame, segment.scale, 0f, 0f, segment.viewport ?: this.frame)
                    } finally {
                        lastFrame.recycle()
                    }
                }
            }
        }
        return frame
    }

    private fun drawBackground(canvas: Canvas, file: File, paint: Paint = FILTER_PAINT) {
        val background = BitmapFactory.decodeFile(file.path)
            ?: throw IllegalStateException("Cannot read slideshow background")
        try {
            canvas.drawBitmap(background, null, frame, paint)
        } finally {
            background.recycle()
        }
    }

    private fun drawCovered(canvas: Canvas, bitmap: Bitmap, paint: Paint = FILTER_PAINT) {
        val scale = max(frameWidth.toFloat() / bitmap.width, frameHeight.toFloat() / bitmap.height)
        val matrix = Matrix().apply {
            postTranslate(-bitmap.width / 2f, -bitmap.height / 2f)
            postScale(scale, scale)
            postTranslate(frameWidth / 2f, frameHeight / 2f)
        }
        canvas.drawBitmap(bitmap, matrix, paint)
    }

    private fun drawPhoto(
        canvas: Canvas, bitmap: Bitmap, scale: Float, offsetX: Float, offsetY: Float, viewport: RectF
    ) {
        val total = viewport.containScale(bitmap.width, bitmap.height) * scale
        val matrix = Matrix().apply {
            postTranslate(-bitmap.width / 2f, -bitmap.height / 2f)
            postScale(total, total)
            postTranslate(
                viewport.centerX() + offsetX * viewport.width(),
                viewport.centerY() + offsetY * viewport.height()
            )
        }
        val save = canvas.save()
        canvas.clipRect(viewport)
        canvas.drawBitmap(bitmap, matrix, FILTER_PAINT)
        canvas.restoreToCount(save)
    }

    override fun close() {
        bitmaps.releaseAll()
        workDir.deleteRecursively()
    }

    private companion object {
        const val TAG = "SlideshowComposer"
        const val BACKGROUND_SAMPLE_SIZE = 32
        const val BACKGROUND_UPSCALE_STEP = 8
        const val BACKGROUND_JPEG_QUALITY = 85
        const val WINDOW_EDGE_OVERLAP = 1
        const val TRACK_ID_KEY = "track-id"
        val FILTER_PAINT = Paint(Paint.FILTER_BITMAP_FLAG or Paint.ANTI_ALIAS_FLAG)
        val BEHIND_PAINT = Paint(FILTER_PAINT).apply { xfermode = PorterDuffXfermode(PorterDuff.Mode.DST_OVER) }
        val CLEAR_PAINT = Paint().apply { xfermode = PorterDuffXfermode(PorterDuff.Mode.CLEAR) }

        fun windowMargin(margin: Float) =
            if (margin < 0.5f) 0 else ceil(margin).toInt() + WINDOW_EDGE_OVERLAP
    }
}

private fun modulateOverlayAlpha(frame: Bitmap) {
    val row = IntArray(frame.width)
    for (y in 0 until frame.height) {
        frame.getPixels(row, 0, row.size, 0, y, row.size, 1)
        var changed = false
        for (x in row.indices) {
            val color = row[x]
            val alpha = Color.alpha(color)
            if (alpha in 1..254) {
                row[x] = Color.argb(
                    alpha,
                    (Color.red(color) * alpha + 127) / 255,
                    (Color.green(color) * alpha + 127) / 255,
                    (Color.blue(color) * alpha + 127) / 255
                )
                changed = true
            }
        }
        if (changed) frame.setPixels(row, 0, row.size, 0, y, row.size, 1)
    }
}

private fun MediaFormat.floatOr(key: String, default: Float) =
    if (containsKey(key)) getFloat(key) else default

private fun MediaFormat.intOr(key: String, default: Int) = intOrNull(key) ?: default

private fun MediaFormat.intOrNull(key: String) = if (containsKey(key)) getInteger(key) else null

private fun shrink(bitmap: Bitmap, maxLongSide: Int): Bitmap {
    var current = bitmap
    while (max(current.width, current.height) > maxLongSide) {
        val factor = max(0.5f, maxLongSide.toFloat() / max(current.width, current.height))
        val width = max(1, (current.width * factor).roundToInt())
        val height = max(1, (current.height * factor).roundToInt())
        val matrix = Matrix().apply {
            setScale(width.toFloat() / current.width, height.toFloat() / current.height)
        }
        val next = Bitmap.createBitmap(current, 0, 0, current.width, current.height, matrix, true)
        if (next !== current) current.recycle()
        current = next
    }
    return current
}

internal fun smoothstep(value: Float): Float {
    val t = value.coerceIn(0f, 1f)
    return t * t * (3f - 2f * t)
}

private fun bezierEase(value: Float, x1: Float, y1: Float, x2: Float, y2: Float): Float {
    if (value <= 0f || value >= 1f) return value.coerceIn(0f, 1f)
    fun point(a: Float, b: Float, t: Float): Float {
        val inverse = 1f - t
        return 3f * a * inverse * inverse * t + 3f * b * inverse * t * t + t * t * t
    }
    var low = 0f
    var high = 1f
    repeat(15) {
        val t = (low + high) / 2f
        if (point(x1, x2, t) < value) low = t else high = t
    }
    return point(y1, y2, (low + high) / 2f)
}

private fun motionProgress(elapsedUs: Long, durationUs: Long, holdMs: Long, viewer: Boolean): Float {
    val progress = (elapsedUs - holdMs * 1_000L).toFloat() / durationUs
    return if (viewer) bezierEase(progress, 0.42f, 0f, 0.58f, 1f) else smoothstep(progress)
}

private fun RectF.containScale(width: Int, height: Int) = min(width() / width, height() / height)

@UnstableApi
private class VideoPlacement(
    private val width: Int,
    private val height: Int,
    private val viewport: RectF,
    private val scale: Float,
    private val startUs: Long
) : MatrixTransformation {
    private val matrix = Matrix()
    @Volatile
    var lastFrameUs = C.TIME_UNSET
        private set

    override fun configure(inputWidth: Int, inputHeight: Int): Size {
        val fit = viewport.containScale(inputWidth, inputHeight) * scale
        matrix.setScale(fit * inputWidth / width, fit * inputHeight / height)
        matrix.postTranslate(2f * viewport.centerX() / width - 1f, 1f - 2f * viewport.centerY() / height)
        return Size(width, height)
    }

    override fun getMatrix(presentationTimeUs: Long): Matrix {
        lastFrameUs = presentationTimeUs - startUs
        return matrix
    }
}

private fun finalFrameSampleUs(durationUs: Long, frameRate: Int): Long =
    ConstantRateTimestampIterator(durationUs, frameRate.toFloat()).lastTimestampUs

private fun lerp(start: Float, end: Float, fraction: Float): Float =
    start + (end - start) * fraction

private fun mediaDurationUs(file: File): Long {
    val retriever = MediaMetadataRetriever()
    return try {
        retriever.setDataSource(file.path)
        val durationMs = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)
            ?.toLongOrNull()
        require(durationMs != null && durationMs > 0) { "Media duration is unavailable: ${file.path}" }
        durationMs * 1_000L
    } finally {
        retriever.release()
    }
}

private fun decodePhoto(
    file: File, maxLongSide: Int, viewport: RectF? = null, scale: Float = 1f
): Bitmap {
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeFile(file.path, bounds)
    require(bounds.outWidth > 0 && bounds.outHeight > 0) { "Cannot decode photo: ${file.path}" }
    val orientation = exifTransform(file)
    val decodeSide = if (viewport == null) {
        maxLongSide
    } else {
        val oriented = RectF(0f, 0f, bounds.outWidth.toFloat(), bounds.outHeight.toFloat())
        orientation?.mapRect(oriented)
        val longest = max(oriented.width(), oriented.height())
        val shortest = min(oriented.width(), oriented.height())
        val fit = viewport.containScale(oriented.width().roundToInt(), oriented.height().roundToInt())
        val budget = sqrt(4_000_000f * longest / shortest)
        ceil(min(fit * scale * longest, budget)).toInt().coerceIn(1, 4096)
    }
    var sampleSize = 1
    while (max(bounds.outWidth, bounds.outHeight) / (sampleSize * 2) >= decodeSide) {
        sampleSize *= 2
    }
    while (viewport != null &&
        (1L + (bounds.outWidth - 1) / sampleSize) * (1L + (bounds.outHeight - 1) / sampleSize) > 8_000_000
    ) {
        sampleSize *= 2
    }
    val decoded = BitmapFactory.decodeFile(
        file.path,
        BitmapFactory.Options().apply {
            inSampleSize = sampleSize
            inPreferredConfig = Bitmap.Config.ARGB_8888
        }
    ) ?: throw IllegalArgumentException("Cannot decode photo: ${file.path}")
    val sampleScale = min(1f, decodeSide.toFloat() / max(decoded.width, decoded.height))
    if (sampleScale == 1f && orientation == null) return decoded
    val matrix = Matrix().apply {
        postScale(sampleScale, sampleScale)
        orientation?.let(::postConcat)
    }
    val transformed = Bitmap.createBitmap(decoded, 0, 0, decoded.width, decoded.height, matrix, true)
    if (transformed !== decoded) decoded.recycle()
    return transformed
}

private fun exifTransform(file: File): Matrix? {
    val orientation = try {
        ExifInterface(file.path).getAttributeInt(
            ExifInterface.TAG_ORIENTATION,
            ExifInterface.ORIENTATION_NORMAL
        )
    } catch (_: Exception) {
        ExifInterface.ORIENTATION_NORMAL
    }
    val matrix = Matrix()
    when (orientation) {
        ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> matrix.setScale(-1f, 1f)
        ExifInterface.ORIENTATION_ROTATE_180 -> matrix.setRotate(180f)
        ExifInterface.ORIENTATION_FLIP_VERTICAL -> matrix.setScale(1f, -1f)
        ExifInterface.ORIENTATION_TRANSPOSE -> {
            matrix.setRotate(90f)
            matrix.postScale(-1f, 1f)
        }

        ExifInterface.ORIENTATION_ROTATE_90 -> matrix.setRotate(90f)
        ExifInterface.ORIENTATION_TRANSVERSE -> {
            matrix.setRotate(-90f)
            matrix.postScale(-1f, 1f)
        }

        ExifInterface.ORIENTATION_ROTATE_270 -> matrix.setRotate(-90f)
        else -> return null
    }
    return matrix
}

@UnstableApi
internal class SlideshowBitmapBudget {
    private val overlays = mutableListOf<LazyBitmapOverlay>()

    @Synchronized
    fun register(overlay: LazyBitmapOverlay) {
        overlays.add(overlay)
    }

    @Synchronized
    fun onItemStarted(index: Int) {
        overlays.forEach {
            if (it.index < index - 1 || (it.index < index && it !is PhotoOverlay)) it.releaseBitmap()
        }
    }

    @Synchronized
    fun releaseAll() {
        overlays.forEach(LazyBitmapOverlay::releaseBitmap)
        overlays.clear()
    }
}

@UnstableApi
internal abstract class LazyBitmapOverlay(
    val index: Int,
    private val budget: SlideshowBitmapBudget,
    private val load: () -> Bitmap
) : BitmapOverlay() {
    private var bitmap: Bitmap? = null
    private var startUs = C.TIME_UNSET

    val loadedBitmap: Bitmap? get() = bitmap

    init {
        budget.register(this)
    }

    protected abstract fun settingsAt(elapsedUs: Long): OverlaySettings

    override fun getBitmap(presentationTimeUs: Long): Bitmap {
        bitmap?.let { return it }
        budget.onItemStarted(index)
        return try {
            load()
        } catch (error: Exception) {
            throw VideoFrameProcessingException(error)
        }.also { bitmap = it }
    }

    override fun getOverlaySettings(presentationTimeUs: Long): OverlaySettings {
        if (startUs == C.TIME_UNSET) startUs = presentationTimeUs
        return settingsAt(presentationTimeUs - startUs)
    }

    fun releaseBitmap() {
        bitmap = null
    }
}

@UnstableApi
private class PhotoOverlay(
    index: Int,
    budget: SlideshowBitmapBudget,
    private val durationUs: Long,
    private val lastMotionFrameUs: Long,
    private val motion: SlideshowMotion,
    private val frameWidth: Int,
    private val frameHeight: Int,
    private val viewport: RectF,
    private val viewerTiming: Boolean,
    load: () -> Bitmap
) : LazyBitmapOverlay(index, budget, load) {
    override fun settingsAt(elapsedUs: Long): OverlaySettings {
        val bitmap = getBitmap(elapsedUs)
        val progress = motionProgress(min(elapsedUs, lastMotionFrameUs), durationUs, motion.holdMs, viewerTiming)
        val scale = lerp(motion.startScale, motion.endScale, progress)
        val offsetX = lerp(motion.startX, motion.endX, progress)
        val offsetY = lerp(motion.startY, motion.endY, progress)
        val overlayScale = viewport.containScale(bitmap.width, bitmap.height) * scale
        val centerX = 2f * (viewport.centerX() + offsetX * viewport.width()) / frameWidth - 1f
        val centerY = 1f - 2f * (viewport.centerY() + offsetY * viewport.height()) / frameHeight
        val backgroundX = centerX.coerceIn(-1f, 1f)
        val backgroundY = centerY.coerceIn(-1f, 1f)
        return StaticOverlaySettings.Builder()
            .setScale(overlayScale, overlayScale)
            .setBackgroundFrameAnchor(backgroundX, backgroundY)
            .setOverlayFrameAnchor(
                ((backgroundX - centerX) * frameWidth / (bitmap.width * overlayScale)).coerceIn(-1f, 1f),
                ((backgroundY - centerY) * frameHeight / (bitmap.height * overlayScale)).coerceIn(-1f, 1f)
            )
            .build()
    }
}

@get:UnstableApi
private val hiddenOverlay by lazy {
    StaticOverlaySettings.Builder()
        .setAlphaScale(0f)
        .setBackgroundFrameAnchor(1f, 1f)
        .setOverlayFrameAnchor(-1f, -1f)
        .build()
}

@UnstableApi
private class DissolveOverlay(
    index: Int,
    budget: SlideshowBitmapBudget,
    private val crossfadeUs: Long,
    private val viewerDissolve: Boolean,
    load: () -> Bitmap
) : LazyBitmapOverlay(index, budget, load) {
    override fun settingsAt(elapsedUs: Long): OverlaySettings {
        if (elapsedUs >= crossfadeUs) return hiddenOverlay
        val t = elapsedUs.toFloat() / crossfadeUs
        val alpha = if (viewerDissolve) {
            (1f - incomingOpacity(t)) * outgoingOpacity(t)
        } else {
            1f - smoothstep(t)
        }
        return StaticOverlaySettings.Builder().setAlphaScale(alpha).build()
    }
}

private fun incomingOpacity(t: Float) = bezierEase(t, 0f, 0f, 0.58f, 1f)

private fun outgoingOpacity(t: Float) = (2f * (1f - t)).coerceIn(0f, 1f)

@UnstableApi
private class DissolveShadow(
    index: Int,
    budget: SlideshowBitmapBudget,
    private val crossfadeUs: Long,
    private val width: Int,
    private val height: Int
) : LazyBitmapOverlay(index, budget, {
    Bitmap.createBitmap(1, 1, Bitmap.Config.ARGB_8888).apply { eraseColor(Color.BLACK) }
}) {
    override fun settingsAt(elapsedUs: Long): OverlaySettings {
        if (elapsedUs <= crossfadeUs / 2 || elapsedUs >= crossfadeUs) return hiddenOverlay
        val t = elapsedUs.toFloat() / crossfadeUs
        val incoming = incomingOpacity(t)
        val old = (1f - incoming) * outgoingOpacity(t)
        val alpha = (1f - incoming / (1f - old)).coerceIn(0f, 1f)
        return StaticOverlaySettings.Builder()
            .setScale(width.toFloat(), height.toFloat())
            .setAlphaScale(alpha)
            .build()
    }
}

@UnstableApi
private class OpeningOverlay(
    index: Int,
    private val segmentStartUs: Long,
    budget: SlideshowBitmapBudget,
    private val holdMs: Long,
    private val fadeMs: Long,
    private val frameRate: Int,
    private val samples: List<Float>,
    private val arrivalOffsetY: Float,
    load: () -> Bitmap
) : LazyBitmapOverlay(index, budget, load) {
    private val arrivalAtDismissal = samples.maxOrNull() ?: 1f

    override fun settingsAt(elapsedUs: Long): OverlaySettings {
        val elapsedMs = (segmentStartUs + elapsedUs) / 1_000.0
        val alpha = if (samples.isEmpty()) {
            1f - smoothstep(((elapsedMs - holdMs) / fadeMs).toFloat())
        } else {
            val frame = (elapsedMs * frameRate / 1_000.0).coerceIn(0.0, samples.lastIndex.toDouble())
            val index = frame.toInt()
            lerp(samples[index], samples[min(index + 1, samples.lastIndex)], (frame - index).toFloat())
        }
        if (alpha <= 0f) return hiddenOverlay
        val arrival = if (elapsedMs < holdMs) alpha else arrivalAtDismissal
        val offset = arrivalOffsetY * (1f - arrival)
        return StaticOverlaySettings.Builder()
            .setAlphaScale(alpha)
            .setBackgroundFrameAnchor(0f, -2f * offset)
            .build()
    }
}

@UnstableApi
private class BackdropOverlay(
    index: Int,
    budget: SlideshowBitmapBudget,
    private val settings: OverlaySettings = StaticOverlaySettings.Builder().build(),
    load: () -> Bitmap
) : LazyBitmapOverlay(index, budget, load) {
    override fun settingsAt(elapsedUs: Long): OverlaySettings = settings
}

private class MusicEnvelope(
    private val totalUs: Long,
    private val fadeInUs: Long,
    private val fadeOutUs: Long,
    private val duckedMusicGain: Double,
    private val duckFadeUs: Long,
    videoAudio: List<LongRange>
) {
    private val ducks = videoAudio.fold(mutableListOf<LongRange>()) { merged, range ->
        val last = merged.lastOrNull()
        if (last != null && range.first - (last.last + 1) <= 2 * duckFadeUs) {
            merged[merged.lastIndex] = last.first..range.last
        } else {
            merged.add(range)
        }
        merged
    }

    fun gainAt(timeUs: Long): Float {
        var gain = 1.0
        if (fadeInUs > 0) gain = min(gain, timeUs.toDouble() / fadeInUs)
        if (fadeOutUs > 0) gain = min(gain, (totalUs - timeUs).toDouble() / fadeOutUs)
        return (gain.coerceIn(0.0, 1.0) * duckLevelAt(timeUs)).toFloat()
    }

    fun nextChangeUs(timeUs: Long): Long? {
        val fadeOutStartUs = (totalUs - fadeOutUs).takeIf { fadeOutUs > 0 && it >= timeUs }
        val duckStartUs = ducks.getOrNull(firstDuckWhere { it.first - duckFadeUs >= timeUs })
            ?.let { it.first - duckFadeUs }
        return listOfNotNull(fadeOutStartUs, duckStartUs).minOrNull()
    }

    private fun duckLevelAt(timeUs: Long): Double {
        var level = 1.0
        var index = firstDuckWhere { it.last >= timeUs - duckFadeUs }
        while (index < ducks.size && ducks[index].first - duckFadeUs <= timeUs) {
            val duck = ducks[index]
            index++
            val depth = when {
                timeUs in duck -> 1.0
                duckFadeUs <= 0 -> 0.0
                timeUs < duck.first -> 1.0 - (duck.first - timeUs).toDouble() / duckFadeUs
                else -> 1.0 - (timeUs - duck.last - 1).toDouble() / duckFadeUs
            }
            if (depth > 0) level = min(level, 1.0 - depth * (1.0 - duckedMusicGain))
        }
        return level
    }

    private inline fun firstDuckWhere(isReached: (LongRange) -> Boolean): Int {
        var low = 0
        var high = ducks.size
        while (low < high) {
            val middle = (low + high) / 2
            if (isReached(ducks[middle])) high = middle else low = middle + 1
        }
        return low
    }
}

private class MusicGainProvider(
    private val offsetUs: Long,
    private val envelope: MusicEnvelope
) : GainProcessor.GainProvider {
    override fun getGainFactorAtSamplePosition(samplePosition: Long, sampleRate: Int): Float =
        envelope.gainAt(timeUs(samplePosition, sampleRate))

    override fun isUnityUntil(samplePosition: Long, sampleRate: Int): Long {
        if (getGainFactorAtSamplePosition(samplePosition, sampleRate) < 1f) return C.TIME_UNSET
        val changeUs = envelope.nextChangeUs(timeUs(samplePosition, sampleRate))
            ?: return C.TIME_END_OF_SOURCE
        val changeSample = (changeUs - offsetUs) * sampleRate / C.MICROS_PER_SECOND
        return if (changeSample > samplePosition) changeSample else samplePosition + 1
    }

    private fun timeUs(samplePosition: Long, sampleRate: Int) =
        offsetUs + samplePosition * C.MICROS_PER_SECOND / sampleRate
}

@UnstableApi
private class AudioWindowProcessor(
    private val delayUs: Long,
    private val lengthUs: Long
) : BaseAudioProcessor() {
    private var pendingSilenceFrames = 0L
    private var remainingFrames = 0L

    override fun onConfigure(inputAudioFormat: AudioProcessor.AudioFormat) = inputAudioFormat

    override fun onFlush(streamMetadata: AudioProcessor.StreamMetadata) {
        remainingFrames = frames(max(0L, lengthUs - streamMetadata.positionOffsetUs))
        pendingSilenceFrames = min(frames(delayUs), remainingFrames)
    }

    override fun queueInput(inputBuffer: ByteBuffer) {
        val bytesPerFrame = inputAudioFormat.bytesPerFrame
        if (pendingSilenceFrames > 0) {
            val silenceFrames = min(pendingSilenceFrames, (silenceChunk.size / bytesPerFrame).toLong())
            pendingSilenceFrames -= silenceFrames
            remainingFrames -= silenceFrames
            val silenceBytes = silenceFrames.toInt() * bytesPerFrame
            replaceOutputBuffer(silenceBytes).put(silenceChunk, 0, silenceBytes).flip()
            return
        }
        val keptFrames = min(inputBuffer.remaining().toLong() / bytesPerFrame, remainingFrames)
        val inputEnd = inputBuffer.limit()
        if (keptFrames > 0) {
            remainingFrames -= keptFrames
            inputBuffer.limit(inputBuffer.position() + keptFrames.toInt() * bytesPerFrame)
            replaceOutputBuffer(keptFrames.toInt() * bytesPerFrame).put(inputBuffer).flip()
            inputBuffer.limit(inputEnd)
        }
        inputBuffer.position(inputEnd)
    }

    private fun frames(durationUs: Long) = durationUs * inputAudioFormat.sampleRate / C.MICROS_PER_SECOND
}

private val silenceChunk = ByteArray(64 * 1024)
