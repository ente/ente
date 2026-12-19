package io.ente.native_video_editor.core

data class SlideshowMotion(
    val startScale: Float,
    val endScale: Float,
    val startX: Float,
    val startY: Float,
    val endX: Float,
    val endY: Float,
    val holdMs: Long = 0
) {
    init {
        require(
            listOf(startScale, endScale, startX, startY, endX, endY).all { it.isFinite() } &&
                startScale > 0f &&
                endScale > 0f &&
                holdMs >= 0
        ) { "Invalid slideshow motion" }
    }
}

data class SlideshowViewport(val left: Float, val top: Float, val right: Float, val bottom: Float) {
    init {
        require(left >= 0f && top >= 0f && left < right && top < bottom && right <= 1f && bottom <= 1f) {
            "Slideshow viewport must be inside the frame"
        }
    }
}

sealed class SlideshowItem {
    abstract val path: String

    data class Photo(
        override val path: String,
        val durationMs: Long,
        val motion: SlideshowMotion,
        val viewport: SlideshowViewport? = null,
        val backgroundPath: String? = null
    ) : SlideshowItem() {
        init {
            require(path.isNotBlank() && durationMs > 0) { "Invalid slideshow photo" }
        }
    }

    data class Video(
        override val path: String,
        val isMuted: Boolean,
        val maxDurationMs: Long?,
        val viewport: SlideshowViewport? = null,
        val scale: Float? = null
    ) : SlideshowItem() {
        init {
            require(
                path.isNotBlank() && (maxDurationMs == null || maxDurationMs > 0) &&
                    (scale == null || scale.isFinite() && scale > 0f)
            ) {
                "Invalid slideshow video"
            }
        }
    }
}

data class SlideshowMusic(
    val path: String,
    val fadeInMs: Long,
    val fadeOutMs: Long,
    val duckedVolume: Double,
    val duckFadeMs: Long
) {
    init {
        require(
            path.isNotBlank() &&
                fadeInMs >= 0 &&
                fadeOutMs >= 0 &&
                duckFadeMs >= 0 &&
                duckedVolume in 0.0..1.0
        ) { "Invalid slideshow music" }
    }

    val videoAudioGain: Double get() = 1 / (1 + duckedVolume)
    val duckedMusicGain: Double get() = duckedVolume * videoAudioGain
}

data class SlideshowOpening(
    val path: String,
    val holdMs: Long,
    val fadeMs: Long,
    val subtitlePath: String? = null,
    val titleOpacity: List<Float> = emptyList(),
    val subtitleOpacity: List<Float> = emptyList(),
    val arrivalOffsetY: Float = 0f
) {
    init {
        require(path.isNotBlank() && holdMs > 0 && fadeMs > 0) { "Invalid slideshow opening" }
        require(
            titleOpacity.all { it in 0f..1f } && subtitleOpacity.all { it in 0f..1f } &&
                arrivalOffsetY in 0f..0.5f &&
                (subtitlePath == null || (subtitlePath.isNotBlank() &&
                    titleOpacity.isNotEmpty() && titleOpacity.size == subtitleOpacity.size))
        ) { "Invalid slideshow opening animation" }
    }
}

data class SlideshowExportRequest(
    val outputPath: String,
    val width: Int,
    val height: Int,
    val frameRate: Int,
    val crossfadeMs: Long,
    val videoBitrate: Int,
    val items: List<SlideshowItem>,
    val music: SlideshowMusic?,
    val opening: SlideshowOpening? = null,
    val endingPath: String? = null
) {
    init {
        require(outputPath.isNotBlank()) { "Missing output path" }
        require(items.isNotEmpty()) { "Slideshow has no items" }
        require(width > 0 && height > 0 && width % 2 == 0 && height % 2 == 0) {
            "Slideshow size must be positive and even"
        }
        require(frameRate in 1..60) { "Invalid slideshow frame rate" }
        require(crossfadeMs >= 0) { "Invalid slideshow crossfade" }
        require(videoBitrate > 0) { "Invalid slideshow video bitrate" }
        require(
            items.filterIsInstance<SlideshowItem.Photo>().all { crossfadeMs <= it.durationMs }
        ) { "Photo durations must exceed the crossfade" }
        require(
            items.filterIsInstance<SlideshowItem.Video>().all {
                it.maxDurationMs == null || crossfadeMs <= it.maxDurationMs
            }
        ) { "Video clips must exceed the crossfade" }
        if (opening != null) {
            val firstPhoto = items.first() as? SlideshowItem.Photo
            require(
                if (firstPhoto != null) opening.holdMs <= firstPhoto.durationMs - opening.fadeMs
                else opening.subtitlePath != null
            ) { "Invalid timing for the slideshow opening" }
        }
        if (endingPath != null) {
            require(endingPath.isNotBlank() && items.last() is SlideshowItem.Photo) {
                "A slideshow ending requires a path and a final photo"
            }
        }
    }
}
