package io.ente.photos.lab.gallery

import kotlin.math.roundToInt
import kotlin.math.sqrt

internal data class PixelSize(val width: Int, val height: Int)

internal data class TileSignature(
    val sourceId: Long,
    val revision: Long,
    val visibilityEpoch: Long,
    val box: Int,
)

internal object PhotoSize {
    private const val SmallDp = 64
    const val Large = 512

    const val OpenedMaxPixels = 4_000_000L
    const val SharpestMaxPixels = 16_000_000L
    const val MaxTextureEdge = 4096
    private const val MinOpenedEdge = 1440

    fun smallBox(density: Float): Int = (SmallDp * density).roundToInt()

    // MediaStore keeps one thumbnail per item and samples it by whole numbers, so a square tile
    // needs a box of 4/3 its side for a 4:3 picture's shorter edge to cover it.
    fun sharpBox(tileSide: Int): Int = tileSide * 4 / 3

    fun needsSharp(tileSide: Int, smallWidth: Int, smallHeight: Int): Boolean =
        tileSide > minOf(smallWidth, smallHeight)

    fun posterSharpBoxes(tileSide: Int): List<Int> {
        val sharp = if (tileSide > 0) sharpBox(tileSide) else 0
        return if (sharp <= 0 || sharp == Large) listOf(Large) else listOf(sharp, Large)
    }

    fun posterLoadBox(tileSide: Int): Int =
        if (tileSide > 0) maxOf(sharpBox(tileSide), Large) else Large

    fun openedTarget(sourceWidth: Int, sourceHeight: Int, screenLongEdge: Int): PixelSize {
        val maxEdge = maxOf(screenLongEdge, MinOpenedEdge).coerceAtMost(MaxTextureEdge)
        return cappedTarget(sourceWidth, sourceHeight, OpenedMaxPixels, maxEdge)
    }

    fun sharpestTarget(sourceWidth: Int, sourceHeight: Int): PixelSize =
        cappedTarget(sourceWidth, sourceHeight, SharpestMaxPixels, MaxTextureEdge)

    private fun cappedTarget(
        sourceWidth: Int,
        sourceHeight: Int,
        maxPixels: Long,
        maxEdge: Int,
    ): PixelSize {
        val longEdge = maxOf(sourceWidth, sourceHeight)
        val edgeScale = minOf(1.0, maxEdge.toDouble() / longEdge.toDouble())
        val area = sourceWidth.toDouble() * sourceHeight.toDouble()
        val areaScale = minOf(1.0, sqrt(maxPixels.toDouble() / area))
        val scale = minOf(edgeScale, areaScale)
        if (scale >= 1.0) return PixelSize(sourceWidth, sourceHeight)
        var width = (sourceWidth * scale).roundToInt().coerceIn(1, maxEdge)
        var height = (sourceHeight * scale).roundToInt().coerceIn(1, maxEdge)
        while (width.toLong() * height.toLong() > maxPixels) {
            if (width >= height) width -= 1 else height -= 1
        }
        return PixelSize(width, height)
    }

    fun canSharpen(
        sourceWidth: Int,
        sourceHeight: Int,
        decodedWidth: Int,
        decodedHeight: Int,
        isAnimated: Boolean,
    ): Boolean {
        if (isAnimated) return false
        val sharpest = sharpestTarget(sourceWidth, sourceHeight)
        return sharpest.width > decodedWidth || sharpest.height > decodedHeight
    }
}

internal object GlideBudget {
    private const val NormalMemoryBytes = 128L * 1024L * 1024L
    private const val LowRamMemoryBytes = 64L * 1024L * 1024L
    private const val LowRamThreads = 4
    private const val MaxSourceThreads = 6

    fun memoryCacheBytes(isLowRam: Boolean): Long =
        if (isLowRam) LowRamMemoryBytes else NormalMemoryBytes

    fun sourceThreads(processors: Int, isLowRam: Boolean): Int {
        val cap = if (isLowRam) LowRamThreads else MaxSourceThreads
        val target = if (processors <= 4) processors else processors - 2
        return target.coerceIn(1, cap)
    }
}

internal object LookAhead {
    private const val ScreensAhead = 3

    fun direction(
        previousIndex: Int,
        previousOffset: Int,
        currentIndex: Int,
        currentOffset: Int,
    ): Int =
        when {
            currentIndex > previousIndex -> 1
            currentIndex < previousIndex -> -1
            currentOffset > previousOffset -> 1
            currentOffset < previousOffset -> -1
            else -> 0
        }

    fun plan(visibleFirst: Int, visibleLast: Int, total: Int, direction: Int): List<Int> {
        if (visibleFirst >= total) return emptyList()
        val last = minOf(visibleLast, total - 1)
        val count = (last - visibleFirst + 1) * ScreensAhead
        if (direction < 0) {
            val start = visibleFirst - 1
            if (start < 0) return emptyList()
            val end = maxOf(0, visibleFirst - count)
            return (start downTo end).toList()
        }
        val start = last + 1
        if (start >= total) return emptyList()
        val end = minOf(total - 1, last + count)
        return (start..end).toList()
    }
}
