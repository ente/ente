package io.ente.space.ui

import android.os.Build
import android.view.HapticFeedbackConstants
import android.view.View
import androidx.compose.runtime.staticCompositionLocalOf

class SpaceHaptics(private val view: View) {
    fun tick() = perform(HapticFeedbackConstants.CLOCK_TICK)

    fun tap() = perform(HapticFeedbackConstants.CONTEXT_CLICK)

    fun hold() = perform(HapticFeedbackConstants.LONG_PRESS)

    fun threshold() =
        perform(
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                HapticFeedbackConstants.GESTURE_THRESHOLD_ACTIVATE
            } else {
                HapticFeedbackConstants.CLOCK_TICK
            }
        )

    fun success() =
        perform(
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) HapticFeedbackConstants.CONFIRM
            else HapticFeedbackConstants.CONTEXT_CLICK
        )

    fun warning() =
        perform(
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) HapticFeedbackConstants.REJECT
            else HapticFeedbackConstants.LONG_PRESS
        )

    fun heart() {
        tap()
        view.postDelayed({ success() }, 90)
    }

    private fun perform(constant: Int) {
        view.performHapticFeedback(constant)
    }
}

val LocalHaptics = staticCompositionLocalOf<SpaceHaptics> { error("SpaceRoot provides haptics") }
