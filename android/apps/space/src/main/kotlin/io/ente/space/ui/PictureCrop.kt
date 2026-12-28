package io.ente.space.ui

import android.content.ContentResolver
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.ImageDecoder
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.RectF
import android.net.Uri
import android.os.Build
import androidx.annotation.RequiresApi
import androidx.compose.animation.core.animate
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.rememberTransformableState
import androidx.compose.foundation.gestures.transformable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.requiredSize
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.util.lerp
import androidx.exifinterface.media.ExifInterface
import io.ente.space.R
import io.ente.space.bindings.NewPhoto
import java.io.ByteArrayOutputStream
import java.io.IOException
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

private const val Side = 512
private const val LongestEdge = 2048
private const val LongestPosted = 1920f
private const val MinZoom = 1f
private const val MaxZoom = 3f
private const val Stretch = 0.2f

// The offset is measured in crop widths, so a frame means the same at any size on screen.
data class PictureFrame(val scale: Float = 1f, val offset: Offset = Offset.Zero) {
    fun settled(picture: Bitmap): PictureFrame {
        val zoom = scale.coerceIn(MinZoom, MaxZoom)
        val (wide, tall) = fill(picture)
        val reachX = (wide * zoom - 1f) / 2f
        val reachY = (tall * zoom - 1f) / 2f
        return PictureFrame(
            zoom,
            Offset(offset.x.coerceIn(-reachX, reachX), offset.y.coerceIn(-reachY, reachY)),
        )
    }

    fun render(picture: Bitmap): Bitmap {
        val (wide, tall) = fill(picture)
        val width = wide * scale * Side
        val height = tall * scale * Side
        val left = (Side - width) / 2f + offset.x * Side
        val top = (Side - height) / 2f + offset.y * Side
        val square = Bitmap.createBitmap(Side, Side, Bitmap.Config.ARGB_8888)
        Canvas(square)
            .drawBitmap(
                picture,
                null,
                RectF(left, top, left + width, top + height),
                Paint(Paint.FILTER_BITMAP_FLAG),
            )
        return square
    }
}

private fun fill(picture: Bitmap): Pair<Float, Float> {
    val aspect = picture.width.toFloat() / picture.height
    return if (aspect >= 1f) aspect to 1f else 1f to 1f / aspect
}

@Stable
class PictureCropState {
    var picture by mutableStateOf<Bitmap?>(null)
        private set

    var frame by mutableStateOf(PictureFrame())

    fun show(next: Bitmap?) {
        picture = next
        frame = PictureFrame()
    }

    fun jpeg(): ByteArray? = picture?.let {
        val bytes = ByteArrayOutputStream()
        frame.settled(it).render(it).compress(Bitmap.CompressFormat.JPEG, 82, bytes)
        bytes.toByteArray()
    }
}

@Composable
fun PictureCrop(
    state: PictureCropState,
    picture: Bitmap,
    size: Dp,
    modifier: Modifier = Modifier,
) {
    val side = with(LocalDensity.current) { size.toPx() }
    val (wide, tall) = fill(picture)
    val image = remember(picture) { picture.asImageBitmap() }
    val description = stringResource(R.string.profile_picture_crop)
    val gesture = rememberTransformableState { zoom, pan, _ ->
        val frame = state.frame
        state.frame =
            PictureFrame(
                (frame.scale * zoom).coerceIn(MinZoom - Stretch, MaxZoom + Stretch),
                frame.offset + pan / side,
            )
    }
    LaunchedEffect(gesture.isTransformInProgress) {
        if (gesture.isTransformInProgress) return@LaunchedEffect
        val from = state.frame
        val to = from.settled(picture)
        if (from == to) return@LaunchedEffect
        animate(0f, 1f, animationSpec = SpaceMotion.settle()) { t, _ ->
            state.frame =
                PictureFrame(
                    lerp(from.scale, to.scale, t),
                    Offset(
                        lerp(from.offset.x, to.offset.x, t),
                        lerp(from.offset.y, to.offset.y, t),
                    ),
                )
        }
    }
    Box(
        modifier
            .size(size)
            .clip(CircleShape)
            .background(Ink.lifted)
            .transformable(gesture)
            .semantics { contentDescription = description },
        contentAlignment = Alignment.Center,
    ) {
        Image(
            image,
            contentDescription = null,
            modifier =
                Modifier.requiredSize(size * wide, size * tall).graphicsLayer {
                    scaleX = state.frame.scale
                    scaleY = state.frame.scale
                    translationX = state.frame.offset.x * side
                    translationY = state.frame.offset.y * side
                },
            contentScale = ContentScale.FillBounds,
        )
    }
}

// A camera original can be 50 megapixels. The crop only needs enough to fill 512 at 3x zoom.
// Android 8 has no ImageDecoder, and its fallback leaves turning the photo upright to us.
internal fun loadPicture(context: Context, uri: Uri): Bitmap? =
    try {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) decoded(context.contentResolver, uri)
        else uprighted(context.contentResolver, uri)
    } catch (_: IOException) {
        null
    }

@RequiresApi(Build.VERSION_CODES.P)
private fun decoded(resolver: ContentResolver, uri: Uri): Bitmap =
    ImageDecoder.decodeBitmap(ImageDecoder.createSource(resolver, uri)) { decoder, info, _ ->
        decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
        decoder.setTargetSampleSize(sample(info.size.width, info.size.height))
    }

private fun uprighted(resolver: ContentResolver, uri: Uri): Bitmap? {
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    resolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, bounds) }
    val options =
        BitmapFactory.Options().apply { inSampleSize = sample(bounds.outWidth, bounds.outHeight) }
    val picture =
        resolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, options) }
            ?: return null
    val exif = resolver.openInputStream(uri)?.use { ExifInterface(it) } ?: return picture
    val turn =
        Matrix().apply {
            if (exif.isFlipped) postScale(-1f, 1f)
            postRotate(exif.rotationDegrees.toFloat())
        }
    return Bitmap.createBitmap(picture, 0, 0, picture.width, picture.height, turn, true)
}

private fun sample(width: Int, height: Int): Int =
    Integer.highestOneBit(max(1, max(width, height) / LongestEdge))

// The web app posts photos at the same size and quality.
internal fun postedPhoto(context: Context, uri: Uri): NewPhoto? =
    loadPicture(context, uri)?.let { postedPhoto(it, LongestPosted) }

internal fun postedPhoto(picture: Bitmap, longest: Float): NewPhoto {
    val scale = min(1f, longest / max(picture.width, picture.height))
    val width = (picture.width * scale).roundToInt().coerceAtLeast(1)
    val height = (picture.height * scale).roundToInt().coerceAtLeast(1)
    val bytes = ByteArrayOutputStream()
    Bitmap.createScaledBitmap(picture, width, height, true)
        .compress(Bitmap.CompressFormat.JPEG, 82, bytes)
    return NewPhoto(bytes.toByteArray(), width, height, null)
}
