package io.ente.space

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.util.LruCache
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.unit.IntSize
import io.ente.space.bindings.SpaceException
import java.io.IOException
import kotlin.math.min
import kotlin.math.roundToInt
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelChildren
import kotlinx.coroutines.withContext

private const val UnknownAspect = 1.5f

private class Picture(val image: ImageBitmap, val box: IntSize, val whole: Boolean) {
    fun covers(wanted: IntSize) =
        whole || (box.width >= wanted.width && box.height >= wanted.height)
}

// Every photo and face by its id, decoded for the size it is drawn at. Only memory: Rust keeps the
// encrypted copy on disk.
class Pictures internal constructor(private val model: SpaceModel) {
    private val scope = MainScope()
    private val fetches = mutableMapOf<String, Deferred<ByteArray>>()
    private val aspects = mutableStateMapOf<String, Float>()
    private val gone = mutableSetOf<String>()
    private val placeholders = mutableMapOf<String, ImageBitmap?>()
    private val cache =
        object : LruCache<String, Picture>((Runtime.getRuntime().maxMemory() / 8).toInt()) {
            override fun sizeOf(id: String, picture: Picture) =
                picture.image.width * picture.image.height * 4
        }

    fun cached(id: String): ImageBitmap? = cache[id]?.image

    fun covers(id: String, box: IntSize): Boolean = cache[id]?.covers(box) == true

    // What to show in its place until it has loaded.
    fun placeholder(id: String): ImageBitmap? =
        placeholders.getOrPut(id) {
            model.placeholder(id)?.let {
                Bitmap.createBitmap(
                        argb(it.rgba),
                        it.width.toInt(),
                        it.height.toInt(),
                        Bitmap.Config.ARGB_8888,
                    )
                    .asImageBitmap()
            }
        }

    // Goes up whenever the server has answered again, which is when to retry what did not load.
    val round
        get() = model.refreshes

    // The server no longer has it, which is not the same as being offline.
    fun isGone(id: String): Boolean = id in gone

    // A photo's own shape once it has been decoded, before that a common one.
    fun aspect(id: String): Float = aspects[id] ?: UnknownAspect

    suspend fun load(id: String, box: IntSize): ImageBitmap? {
        if (!covers(id, box)) {
            gone -= id
            val picture =
                arrived(onGone = { gone += id }) {
                    val bytes = fetch(id)
                    withContext(Dispatchers.Default) { decode(bytes, box) }
                }
            if (picture != null) {
                cache.put(id, picture)
                aspects[id] = picture.image.width.toFloat() / picture.image.height
            }
        }
        return cached(id)
    }

    fun clear() {
        scope.coroutineContext.cancelChildren()
        fetches.clear()
        cache.evictAll()
        aspects.clear()
        placeholders.clear()
        gone.clear()
    }

    // One face can be on screen many times over and still only needs fetching once.
    private suspend fun fetch(id: String): ByteArray =
        fetches
            .getOrPut(id) {
                scope.async {
                    try {
                        model.picture(id)
                    } finally {
                        fetches.remove(id)
                    }
                }
            }
            .await()
}

// Null when it did not come. Only what the server no longer has counts as gone.
internal suspend fun <T> arrived(onGone: () -> Unit, get: suspend () -> T): T? =
    try {
        get()
    } catch (_: SpaceException.NotFound) {
        onGone()
        null
    } catch (_: SpaceException) {
        null
    } catch (_: IOException) {
        null
    }

internal fun argb(rgba: ByteArray) =
    IntArray(rgba.size / 4) { pixel ->
        fun part(at: Int) = rgba[pixel * 4 + at].toInt() and 0xFF
        (part(3) shl 24) or (part(0) shl 16) or (part(1) shl 8) or part(2)
    }

private fun decode(bytes: ByteArray, box: IntSize): Picture? {
    val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
    val shrink =
        min(options.outWidth.toFloat() / box.width, options.outHeight.toFloat() / box.height)
    options.inJustDecodeBounds = false
    if (shrink > 1f) {
        // Sampling only halves. The two densities make up the rest of the way to the box.
        options.inSampleSize = Integer.highestOneBit(shrink.toInt())
        options.inDensity = (shrink / options.inSampleSize * 1000).roundToInt()
        options.inTargetDensity = 1000
    }
    val bitmap = BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options) ?: return null
    return Picture(bitmap.asImageBitmap(), box, whole = shrink <= 1f)
}
