package io.ente.space

import androidx.annotation.StringRes
import androidx.compose.ui.unit.IntSize
import io.ente.space.bindings.clipDimensions
import kotlin.math.max
import kotlin.math.min

private const val FrameMarginMs = 100L

internal class ClipException(@get:StringRes val line: Int) : Exception()

internal data class ClipSource(
    val uri: String,
    val durationMs: Long,
    val width: Int,
    val height: Int,
    val hasSound: Boolean,
)

internal data class ClipEdit(
    val durationMs: Long,
    val startMs: Long = 0,
    val endMs: Long = min(durationMs, limits.maxVideoDurationMs.toLong()),
    val coverMs: Long = 0,
    val sound: Boolean = true,
) {
    private val maxDurationMs = limits.maxVideoDurationMs.toLong()
    private val shortestMs = min(limits.minClipDurationMs.toLong(), durationMs)

    val lengthMs
        get() = endMs - startMs

    val cutEndMs
        get() = min(endMs, startMs + maxDurationMs - FrameMarginMs)

    val starts
        get() = max(0, endMs - maxDurationMs)..endMs - shortestMs

    val ends
        get() = startMs + shortestMs..min(durationMs, startMs + maxDurationMs)

    val places
        get() = 0..durationMs - lengthMs

    val covers
        get() = startMs..endMs - 1

    fun startingAt(ms: Long) = copy(startMs = ms.coerceIn(starts)).let { it.coveredAt(it.coverMs) }

    fun endingAt(ms: Long) = copy(endMs = ms.coerceIn(ends)).let { it.coveredAt(it.coverMs) }

    fun movedTo(ms: Long): ClipEdit {
        val start = ms.coerceIn(places)
        return copy(
            startMs = start,
            endMs = start + lengthMs,
            coverMs = coverMs + start - startMs,
        )
    }

    fun coveredAt(ms: Long) = copy(coverMs = ms.coerceIn(covers))

    fun coverIn(exportedMs: Int): Long =
        (coverMs - startMs).coerceAtMost(exportedMs - 100L).coerceAtLeast(0)

    fun cutsLike(other: ClipEdit) =
        startMs == other.startMs && endMs == other.endMs && sound == other.sound
}

internal fun clipSize(source: IntSize): IntSize {
    val size = clipDimensions(source.width.toUInt(), source.height.toUInt())
    return IntSize(size.width.toInt(), size.height.toInt())
}

internal fun postedClipMs(bytes: Long, durationUs: Long): Int {
    if (bytes > limits.maxVideoBytes.toLong()) throw ClipException(R.string.clip_too_large)
    if (durationUs !in 1..limits.maxVideoDurationMs.toLong() * 1000) {
        throw ClipException(R.string.clip_failed)
    }
    return ((durationUs + 999) / 1000).toInt()
}

internal fun clipTime(ms: Long): String {
    val seconds = clipSeconds(ms)
    return "${seconds / 60}:${"${seconds % 60}".padStart(2, '0')}"
}

internal fun clipSeconds(ms: Long): Int = max(1, (ms + 500) / 1000).toInt()
