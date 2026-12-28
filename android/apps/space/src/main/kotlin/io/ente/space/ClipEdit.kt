package io.ente.space

import androidx.annotation.StringRes
import androidx.compose.ui.unit.IntSize
import io.ente.space.bindings.SpaceLimits
import io.ente.space.bindings.clipDimensions
import kotlin.math.max
import kotlin.math.min

// Leave room for the last video and audio frames, which can end after the cut.
private const val FrameMarginMs = 100L

internal class ClipException(@get:StringRes val line: Int) : Exception()

// The video someone picked, with its size the way it is watched.
internal data class ClipSource(
    val uri: String,
    val durationMs: Long,
    val width: Int,
    val height: Int,
    val hasSound: Boolean,
)

internal data class ClipEdit(
    val durationMs: Long,
    val rules: SpaceLimits = limits,
    val startMs: Long = 0,
    val endMs: Long = min(durationMs, rules.maxVideoDurationMs.toLong()),
    val coverMs: Long = 0,
    val sound: Boolean = true,
) {
    val lengthMs
        get() = endMs - startMs

    val cutEndMs
        get() = min(endMs, startMs + rules.maxVideoDurationMs.toLong() - FrameMarginMs)

    private val shortestMs
        get() = min(rules.minClipDurationMs.toLong(), durationMs)

    val starts
        get() = max(0, endMs - rules.maxVideoDurationMs.toLong())..endMs - shortestMs

    val ends
        get() = startMs + shortestMs..min(durationMs, startMs + rules.maxVideoDurationMs.toLong())

    val places
        get() = 0..durationMs - lengthMs

    val covers
        get() = startMs..endMs - 1

    fun startingAt(ms: Long) = copy(startMs = ms.coerceIn(starts)).covered()

    fun endingAt(ms: Long) = copy(endMs = ms.coerceIn(ends)).covered()

    fun movedTo(ms: Long): ClipEdit {
        val start = ms.coerceIn(places)
        return copy(
            startMs = start,
            endMs = start + lengthMs,
            coverMs = coverMs + start - startMs,
        )
    }

    fun coveredAt(ms: Long) = copy(coverMs = ms.coerceIn(covers))

    // Where the cover is in a clip that came out this long, which has no frame at its very end.
    fun coverIn(exportedMs: Int): Long =
        (coverMs - startMs).coerceAtMost(exportedMs - 100L).coerceAtLeast(0)

    // A cover is a frame of the exported clip, so changing only that needs no new export.
    fun cutsLike(other: ClipEdit) =
        startMs == other.startMs && endMs == other.endMs && sound == other.sound

    private fun covered() = coveredAt(coverMs)
}

internal fun clipSize(source: IntSize): IntSize {
    val size = clipDimensions(source.width.toUInt(), source.height.toUInt())
    return IntSize(size.width.toInt(), size.height.toInt())
}

// The length to post an exported file with, once it is known to be one that can be posted.
internal fun SpaceLimits.postedClipMs(bytes: Long, durationUs: Long): Int {
    if (bytes > maxVideoBytes.toLong()) throw ClipException(R.string.clip_too_large)
    if (durationUs !in 1..maxVideoDurationMs.toLong() * 1000)
        throw ClipException(R.string.clip_failed)
    return ((durationUs + 999) / 1000).toInt()
}

internal fun clipTime(ms: Long): String {
    val seconds = clipSeconds(ms)
    return "${seconds / 60}:${"${seconds % 60}".padStart(2, '0')}"
}

internal fun clipSeconds(ms: Long): Int = max(1, (ms + 500) / 1000).toInt()
