package io.ente.photos.lab.gallery

import kotlin.math.abs
import kotlin.math.ln
import kotlin.math.max
import kotlin.math.roundToInt

internal data class GridStyle(val columns: Int, val original: Boolean) {
    val isMosaic: Boolean
        get() = original && columns <= 3

    val gapDp: Float
        get() = if (isMosaic) 5f else 2f

    val marginDp: Float
        get() = if (isMosaic) 5f else 0f

    val radiusDp: Float
        get() = if (isMosaic) 8f else 0f

    fun next(moreColumns: Boolean): GridStyle? {
        val step = Ladder.indexOf(columns)
        if (step < 0) return null
        val target = step + if (moreColumns) 1 else -1
        if (target !in Ladder.indices) return null
        return GridStyle(columns = Ladder[target], original = original)
    }

    fun effectiveColumns(widthDp: Float, heightDp: Float): Int {
        if (widthDp <= heightDp || widthDp <= 560f) return columns
        val factor = (widthDp / 420f).coerceIn(1f, 2.2f)
        return (columns * factor).roundToInt().coerceAtLeast(columns + 1)
    }

    companion object {
        val Ladder = intArrayOf(2, 3, 5, 8)
        val Default = GridStyle(columns = 3, original = true)

        fun normalizeColumns(columns: Int): Int =
            if (columns in Ladder) columns else Default.columns
    }
}

internal data class MorphTransform(val scale: Float, val tx: Float, val ty: Float)

internal object ZoomMorph {
    data class Blend(val cellAlpha: Float, val ghostAlpha: Float)

    fun blend(goal: Float, progress: Float): Blend {
        val clamped = progress.coerceIn(0f, 1f)
        if (goal > 1f) {
            val tail = ((clamped - 0.85f) / 0.12f).coerceIn(0f, 1f)
            return Blend(
                cellAlpha = smoothstep(clamped),
                ghostAlpha = 1f - smoothstep(tail),
            )
        }
        return Blend(cellAlpha = 1f, ghostAlpha = 1f - smoothstep(clamped))
    }

    fun progress(scale: Float, goal: Float): Float {
        if (scale <= 0f || goal <= 0f) return 0f
        val logGoal = ln(goal)
        if (abs(logGoal) <= 0.0001f) return 0f
        return ln(scale) / logGoal
    }

    fun progressVelocity(pinchVelocity: Float, pinchScale: Float, goal: Float): Float {
        if (!pinchVelocity.isFinite() || goal <= 0f) return 0f
        val denominator = max(pinchScale, 0.1f) * ln(goal)
        if (abs(denominator) <= 0.0001f) return 0f
        return (pinchVelocity / denominator).coerceIn(-8f, 8f)
    }

    fun shouldCommit(progress: Float, velocity: Float): Boolean = progress + velocity * 0.15f > 0.5f

    private fun smoothstep(value: Float): Float = value * value * (3f - 2f * value)
}
