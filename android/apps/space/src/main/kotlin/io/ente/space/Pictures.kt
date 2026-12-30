package io.ente.space

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.util.LruCache
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.setValue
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

private class DecodedPicture(val image: ImageBitmap, val box: IntSize, val whole: Boolean) {
    fun covers(wanted: IntSize) =
        whole || (box.width >= wanted.width && box.height >= wanted.height)
}

class Pictures internal constructor(private val model: SpaceModel) {
    private val scope = MainScope()
    private val fetches = mutableMapOf<String, Deferred<ByteArray>>()
    private val aspects = mutableStateMapOf<String, Float>()
    private val gone = mutableSetOf<String>()
    private val placeholders = mutableMapOf<String, ImageBitmap?>()
    private var invalidations by mutableIntStateOf(0)
    private var generation = 0
    private val cache =
        object : LruCache<String, DecodedPicture>((Runtime.getRuntime().maxMemory() / 8).toInt()) {
            override fun sizeOf(id: String, picture: DecodedPicture) =
                picture.image.width * picture.image.height * 4
        }

    fun cached(id: String): ImageBitmap? = cache[id]?.image

    fun covers(id: String, box: IntSize): Boolean = cache[id]?.covers(box) == true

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

    val round
        get() = model.refreshes + invalidations

    fun isGone(id: String): Boolean = id in gone

    fun aspect(id: String): Float = aspects[id] ?: 1.5f

    suspend fun load(id: String, box: IntSize): ImageBitmap? {
        if (!covers(id, box)) {
            val gen = generation
            gone -= id
            val picture =
                try {
                    val bytes = fetch(id)
                    withContext(Dispatchers.Default) { decode(bytes, box) }
                } catch (_: SpaceException.NotFound) {
                    if (gen == generation) gone += id
                    null
                } catch (_: SpaceException) {
                    null
                } catch (_: IOException) {
                    null
                }
            if (picture != null && gen == generation) {
                cache.put(id, picture)
                aspects[id] = picture.image.width.toFloat() / picture.image.height
            }
        }
        return cached(id)
    }

    fun evict(id: String) {
        generation += 1
        invalidations += 1
        fetches.remove(id)?.cancel()
        cache.remove(id)
        placeholders.remove(id)
    }

    fun evictDecoded() {
        generation += 1
        invalidations += 1
        scope.coroutineContext.cancelChildren()
        fetches.clear()
        cache.evictAll()
        placeholders.clear()
    }

    fun clear() {
        evictDecoded()
        aspects.clear()
        gone.clear()
    }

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

private fun argb(rgba: ByteArray) =
    IntArray(rgba.size / 4) { pixel ->
        fun part(at: Int) = rgba[pixel * 4 + at].toInt() and 0xFF
        (part(3) shl 24) or (part(0) shl 16) or (part(1) shl 8) or part(2)
    }

private fun decode(bytes: ByteArray, box: IntSize): DecodedPicture? {
    val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
    val shrink =
        min(options.outWidth.toFloat() / box.width, options.outHeight.toFloat() / box.height)
    options.inJustDecodeBounds = false
    if (shrink > 1f) {
        options.inSampleSize = Integer.highestOneBit(shrink.toInt())
        options.inDensity = (shrink / options.inSampleSize * 1000).roundToInt()
        options.inTargetDensity = 1000
    }
    val bitmap = BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options) ?: return null
    return DecodedPicture(bitmap.asImageBitmap(), box, whole = shrink <= 1f)
}
