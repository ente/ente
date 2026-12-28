package io.ente.space

import android.os.Build
import androidx.annotation.ChecksSdkIntAtLeast
import androidx.compose.ui.unit.IntSize
import kotlin.math.roundToInt
import kotlin.math.sqrt

private const val MostPictures = 5
internal const val AvatarPixels = 128 * 128

@get:ChecksSdkIntAtLeast(api = Build.VERSION_CODES.S)
internal val stacksWidgets: Boolean
    get() = Build.VERSION.SDK_INT >= Build.VERSION_CODES.S

internal fun widgetPictures(post: SpacePost, stacks: Boolean = stacksWidgets): List<String> =
    post.images.take(if (stacks) MostPictures else 1)

// Android refuses a widget whose bitmaps hold more than one and a half screens of pixels. Five at
// this size, on the screen they are for, come to well under half of that.
internal fun cardPixels(screen: IntSize): Int = screen.width * screen.height / 8

internal fun photoPixels(screen: IntSize): Int = screen.width * screen.height / 2

// The same shape with no more than this many pixels.
internal fun IntSize.within(pixels: Int): IntSize {
    val scale = sqrt(pixels / (width.toFloat() * height)).coerceAtMost(1f)
    return IntSize(
        (width * scale).toInt().coerceAtLeast(1),
        (height * scale).toInt().coerceAtLeast(1),
    )
}

internal fun coverBox(pixels: Int): IntSize =
    sqrt(pixels.toFloat()).roundToInt().let { IntSize(it, it) }
