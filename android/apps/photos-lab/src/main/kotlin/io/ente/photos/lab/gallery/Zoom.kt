package io.ente.photos.lab.gallery

import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animate
import androidx.compose.animation.core.spring
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculateCentroid
import androidx.compose.foundation.gestures.calculatePan
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.geometry.center
import androidx.compose.ui.geometry.lerp
import androidx.compose.ui.input.pointer.PointerInputScope
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.unit.Velocity
import androidx.compose.ui.unit.toSize
import androidx.compose.ui.util.lerp
import kotlin.math.abs
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

@Stable
internal class Zoom(val fitted: (screen: Size) -> Size) {
    var scale by mutableFloatStateOf(1f)
        private set

    var offset by mutableStateOf(Offset.Zero)
        private set

    private var lastScreen: Size? = null

    private fun boxOf(size: Size) = BoxSize(size.width, size.height)

    private fun currentState() = ZoomState(scale, offset.x, offset.y)

    private fun apply(state: ZoomState) {
        scale = state.scale
        offset = Offset(state.offsetX, state.offsetY)
    }

    private fun moveTo(scale: Float, offset: Offset, screen: Size) {
        lastScreen = screen
        apply(PageZoom.clamp(scale, offset.x, offset.y, boxOf(fitted(screen)), boxOf(screen)))
    }

    fun resize(screen: Size) {
        val previous = lastScreen
        lastScreen = screen
        if (previous == null || previous == screen) return
        apply(
            PageZoom.resize(
                current = currentState(),
                oldFitted = boxOf(fitted(previous)),
                newFitted = boxOf(fitted(screen)),
                newScreen = boxOf(screen),
            )
        )
    }

    fun canPan(move: Offset, screen: Size): Boolean =
        PageZoom.canPan(currentState(), move.x, move.y, boxOf(fitted(screen)), boxOf(screen))

    fun change(zoom: Float, at: Offset, pan: Offset, screen: Size) {
        val next = (scale * zoom).coerceIn(1f, PageZoom.MaximumScale)
        val point = at - screen.center
        moveTo(next, point - (point - offset) * (next / scale) + pan, screen)
    }

    suspend fun toggle(tap: Offset, screen: Size) {
        val from = scale
        val start = offset
        val to = if (from > 1f) 1f else PageZoom.DoubleTapScale
        val point = tap - screen.center
        val end = point - (point - start) * (to / from)
        animate(0f, 1f, animationSpec = spring(stiffness = Spring.StiffnessMediumLow)) { at, _ ->
            moveTo(lerp(from, to, at), lerp(start, end, at), screen)
        }
    }

    suspend fun glide(velocity: Velocity, screen: Size) {
        val start = offset
        val end = start + Offset(velocity.x, velocity.y) * .2f
        animate(0f, 1f, animationSpec = spring(stiffness = Spring.StiffnessLow)) { at, _ ->
            moveTo(scale, lerp(start, end, at), screen)
        }
    }

    suspend fun reset() {
        val from = scale
        val start = offset
        animate(0f, 1f) { at, _ ->
            scale = lerp(from, 1f, at)
            offset = start * (1f - at)
        }
    }
}

private enum class Hold {
    Undecided,
    Picture,
    Pull,
}

internal suspend fun PointerInputScope.detectZoomAndPull(
    zoom: Zoom,
    scope: CoroutineScope,
    pull: (Offset) -> Unit,
    release: (Velocity) -> Unit,
) {
    var gliding: Job? = null
    awaitEachGesture {
        awaitFirstDown(requireUnconsumed = false)
        gliding?.cancel()
        val screen = size.toSize()
        val tracker = VelocityTracker()
        var moved = Offset.Zero
        var hold = Hold.Undecided
        do {
            val event = awaitPointerEvent()
            val pan = event.calculatePan()
            if (event.changes.count { it.pressed } > 1) {
                if (hold == Hold.Undecided) hold = Hold.Picture
            } else if (hold == Hold.Undecided) {
                if (event.changes.any { it.isConsumed }) return@awaitEachGesture
                moved += pan
                if (moved.getDistance() > viewConfiguration.touchSlop) {
                    hold =
                        when {
                            zoom.canPan(moved, screen) -> Hold.Picture
                            moved.y > abs(moved.x) -> Hold.Pull
                            else -> return@awaitEachGesture
                        }
                }
            }
            when (hold) {
                Hold.Undecided -> Unit
                Hold.Picture ->
                    zoom.change(
                        event.calculateZoom(),
                        event.calculateCentroid().takeIf { it != Offset.Unspecified }
                            ?: screen.center,
                        pan,
                        screen,
                    )
                Hold.Pull -> pull(pan)
            }
            if (hold != Hold.Undecided) {
                tracker.addPosition(event.changes[0].uptimeMillis, event.changes[0].position)
                event.changes.forEach { it.consume() }
            }
        } while (event.changes.any { it.pressed })
        when (hold) {
            Hold.Undecided -> Unit
            Hold.Picture -> gliding = scope.launch {
                    zoom.glide(tracker.calculateVelocity(), screen)
                }
            Hold.Pull -> release(tracker.calculateVelocity())
        }
    }
}
