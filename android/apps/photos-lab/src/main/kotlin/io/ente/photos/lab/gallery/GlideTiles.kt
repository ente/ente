package io.ente.photos.lab.gallery

import android.app.Application
import android.content.ContentResolver
import android.graphics.Bitmap
import android.graphics.drawable.Drawable
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Size
import androidx.compose.runtime.RememberObserver
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import com.bumptech.glide.Glide
import com.bumptech.glide.Priority
import com.bumptech.glide.RequestManager
import com.bumptech.glide.load.DataSource
import com.bumptech.glide.load.Options
import com.bumptech.glide.load.data.DataFetcher
import com.bumptech.glide.load.engine.DiskCacheStrategy
import com.bumptech.glide.load.model.ModelLoader
import com.bumptech.glide.load.model.ModelLoaderFactory
import com.bumptech.glide.load.model.MultiModelLoaderFactory
import com.bumptech.glide.request.target.CustomTarget
import com.bumptech.glide.request.transition.Transition
import com.bumptech.glide.signature.ObjectKey
import java.io.IOException
import java.util.concurrent.ConcurrentHashMap

private const val InstantArrivalMs = 60L

internal class GlideTiles(
    private val app: Application,
    private val canDisplay: (Photo) -> Boolean,
    private val isAssetVisible: (Long, Long) -> Boolean,
) {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val activeHolders = LinkedHashSet<Holder>()
    private val activeSlots = LinkedHashSet<RequestSlot>()
    private val preloads = LinkedHashMap<TileSignature, RequestSlot>()
    private val requests: RequestManager

    init {
        TileLoaderRegistry.ensureRegistered(app, isAssetVisible)
        requests = Glide.with(app.applicationContext)
    }

    fun createTile(photo: Photo, side: Int, allowSharp: Boolean = true): Tile =
        Tile(photo, side, allowSharp)

    fun createPoster(photo: Photo, tileSide: Int): Poster = Poster(photo, tileSide)

    fun cachedThumbnailSize(photo: Photo, tileSide: Int): PixelSize? {
        if (!canDisplay(photo)) return null
        for (box in PhotoSize.posterSharpBoxes(tileSide) + smallBox()) {
            val hit = tryCacheSlot(photo, box)
            if (hit != null) {
                val size = PixelSize(hit.second.width, hit.second.height)
                hit.first.forceClear()
                return size
            }
        }
        return null
    }

    fun preload(photos: List<Photo>) {
        if (photos.isEmpty()) {
            stopPreloading()
            return
        }
        val box = smallBox()
        val desired = LinkedHashMap<TileSignature, Photo>(photos.size)
        for (photo in photos) {
            if (!canDisplay(photo)) continue
            desired[TileSignature(photo.id, photo.revision, photo.visibilityEpoch, box)] = photo
        }
        val iterator = preloads.entries.iterator()
        while (iterator.hasNext()) {
            val entry = iterator.next()
            if (entry.key !in desired) {
                entry.value.release()
                iterator.remove()
            }
        }
        for ((key, photo) in desired) {
            if (key !in preloads) {
                preloads[key] =
                    startSlot(
                        photo = photo,
                        box = box,
                        priority = Priority.NORMAL,
                        autoClear = true,
                    )
            }
        }
    }

    fun stopPreloading() {
        if (preloads.isEmpty()) return
        for (slot in preloads.values) slot.release()
        preloads.clear()
    }

    fun clearMemory() {
        clearAll()
        Glide.get(app).clearMemory()
    }

    fun detach() {
        clearAll()
        TileLoaderRegistry.detach(isAssetVisible)
    }

    private fun clearAll() {
        preloads.clear()
        for (holder in activeHolders.toList()) holder.forceClear()
        for (slot in activeSlots.toList()) slot.forceClear()
    }

    private fun smallBox(): Int = PhotoSize.smallBox(app.resources.displayMetrics.density)

    private fun startSlot(
        photo: Photo,
        box: Int,
        priority: Priority,
        onlyFromCache: Boolean = false,
        autoClear: Boolean = false,
        onCleared: (RequestSlot) -> Unit = {},
        onFailed: () -> Unit = {},
        onReady: (Bitmap, Boolean) -> Unit = { _, _ -> },
    ): RequestSlot {
        val signature = TileSignature(photo.id, photo.revision, photo.visibilityEpoch, box)
        var sync = true
        val slot =
            RequestSlot(signature, box, autoClear, { onReady(it, sync) }, onCleared, onFailed)
        activeSlots.add(slot)
        requests
            .asBitmap()
            .load(TileSource(photo.uri, signature))
            .override(box, box)
            .dontTransform()
            .diskCacheStrategy(DiskCacheStrategy.NONE)
            .onlyRetrieveFromCache(onlyFromCache)
            .priority(priority)
            .into(slot)
        sync = false
        return slot
    }

    private fun tryCacheSlot(
        photo: Photo,
        box: Int,
        onCleared: (RequestSlot) -> Unit = {},
    ): Pair<RequestSlot, Bitmap>? {
        var hit: Bitmap? = null
        val slot =
            startSlot(
                photo = photo,
                box = box,
                priority = Priority.IMMEDIATE,
                onlyFromCache = true,
                onCleared = onCleared,
            ) { bitmap, _ ->
                hit = bitmap
            }
        val bitmap = hit
        if (bitmap != null) return slot to bitmap
        slot.forceClear()
        return null
    }

    inner class RequestSlot(
        private val key: TileSignature,
        val box: Int,
        private val autoClear: Boolean,
        private val onReady: (Bitmap) -> Unit,
        private val onCleared: (RequestSlot) -> Unit,
        private val onFailed: () -> Unit,
    ) : CustomTarget<Bitmap>(box, box) {
        private var released = false
        private val pendingClear = Runnable { forceClear() }

        fun release() {
            if (released || this !in activeSlots) return
            released = true
            if (request?.isRunning != true || !TileLoaderRegistry.isStarted(key)) forceClear()
        }

        fun forceClear() {
            if (!activeSlots.remove(this)) return
            released = true
            mainHandler.removeCallbacks(pendingClear)
            requests.clear(this)
            onCleared(this)
        }

        override fun onResourceReady(resource: Bitmap, transition: Transition<in Bitmap>?) {
            if (this !in activeSlots) return
            if (released || autoClear) {
                // SingleRequest throws if clear runs synchronously inside a Target callback.
                mainHandler.post(pendingClear)
                return
            }
            onReady(resource)
        }

        override fun onLoadCleared(placeholder: Drawable?) = onCleared(this)

        override fun onLoadFailed(errorDrawable: Drawable?) {
            if (this !in activeSlots) return
            if (released || autoClear) {
                mainHandler.post(pendingClear)
                return
            }
            onFailed()
        }
    }

    abstract inner class Holder(protected var photo: Photo) : RememberObserver {
        protected var smallImage by mutableStateOf<ImageBitmap?>(null)
        protected var sharpImage by mutableStateOf<ImageBitmap?>(null)
        protected var retainedImage by mutableStateOf<ImageBitmap?>(null)
        protected var smallSlot: RequestSlot? = null
        protected var sharpSlot: RequestSlot? = null
        protected var retainedSlot: RequestSlot? = null
        protected var cleared = false
        private var generation = 0
        private var pinCount = 0
        private var pendingDispose = false

        open val image: ImageBitmap?
            get() = sharpImage ?: smallImage ?: retainedImage

        fun pin() {
            if (cleared) return
            pinCount += 1
        }

        fun unpin() {
            if (pinCount <= 0) return
            pinCount -= 1
            if (pinCount == 0 && pendingDispose && !cleared) {
                dispose(force = false)
            }
        }

        override fun onRemembered() {
            if (cleared || !canDisplay(photo)) return
            activeHolders.add(this)
            startLoad()
        }

        override fun onForgotten() {
            if (pinCount > 0) {
                pendingDispose = true
            } else {
                dispose(force = false)
            }
        }

        override fun onAbandoned() {
            if (pinCount > 0) {
                pendingDispose = true
            } else {
                dispose(force = false)
            }
        }

        fun forceClear() = dispose(force = true)

        protected open fun dispose(force: Boolean) {
            if (cleared) return
            cleared = true
            pinCount = 0
            pendingDispose = false
            generation += 1
            activeHolders.remove(this)
            if (force) {
                smallSlot?.forceClear()
                sharpSlot?.forceClear()
                retainedSlot?.forceClear()
            } else {
                smallSlot?.release()
                sharpSlot?.release()
                retainedSlot?.release()
            }
            smallSlot = null
            sharpSlot = null
            retainedSlot = null
            smallImage = null
            sharpImage = null
            retainedImage = null
        }

        protected fun reload(nextPhoto: Photo) {
            photo = nextPhoto
            generation += 1
            retainDisplayed()
            startLoad()
        }

        protected abstract fun startLoad()

        private fun retainDisplayed() {
            when {
                sharpImage != null && sharpSlot != null -> {
                    retainedSlot?.release()
                    retainedSlot = sharpSlot
                    retainedImage = sharpImage
                    smallSlot?.release()
                }
                smallImage != null && smallSlot != null -> {
                    retainedSlot?.release()
                    retainedSlot = smallSlot
                    retainedImage = smallImage
                    sharpSlot?.release()
                }
                else -> {
                    smallSlot?.release()
                    sharpSlot?.release()
                }
            }
            smallSlot = null
            sharpSlot = null
            smallImage = null
            sharpImage = null
        }

        protected fun clearSmall() {
            smallSlot?.release()
            smallSlot = null
            smallImage = null
        }

        protected fun clearRetained() {
            retainedSlot?.release()
            retainedSlot = null
            retainedImage = null
        }

        protected fun clearSlotImage(slot: RequestSlot) {
            if (sharpSlot === slot) sharpImage = null
            if (smallSlot === slot) smallImage = null
            if (retainedSlot === slot) retainedImage = null
        }

        protected fun post(action: () -> Unit) {
            val expected = generation
            mainHandler.post { if (generation == expected) action() }
        }

        protected fun runOrPost(immediate: Boolean, action: () -> Unit) {
            if (immediate) action() else post(action)
        }
    }

    inner class Tile(
        photo: Photo,
        private var side: Int,
        private var allowSharp: Boolean = true,
    ) : Holder(photo) {
        private var fallbackImage by mutableStateOf<ImageBitmap?>(null)

        override val image: ImageBitmap?
            get() = super.image ?: fallbackImage

        var alpha by mutableFloatStateOf(1f)

        var fadeIn by mutableStateOf(false)
            private set

        var needsFallback by mutableStateOf(false)
            private set

        var failed by mutableStateOf(false)
            private set

        private var appearedAtMs = 0L

        override fun onRemembered() {
            appearedAtMs = SystemClock.elapsedRealtime()
            super.onRemembered()
        }

        fun update(nextPhoto: Photo, nextSide: Int, nextAllowSharp: Boolean = true) {
            if (cleared) return
            val revisionChanged = nextPhoto.revision != photo.revision
            val sideChanged = nextSide != side
            val sharpChanged = nextAllowSharp != allowSharp
            if (!revisionChanged && !sideChanged && !sharpChanged) return
            photo = nextPhoto
            side = nextSide
            allowSharp = nextAllowSharp
            if (revisionChanged) {
                needsFallback = false
                failed = false
                reload(nextPhoto)
                return
            }
            ensureSharp()
        }

        override fun dispose(force: Boolean) {
            super.dispose(force)
            fallbackImage = null
            fadeIn = false
            needsFallback = false
            failed = false
        }

        fun showFallback(bitmap: ImageBitmap) {
            if (cleared || !canDisplay(photo)) return
            applyPicture(fromMemory = false) { fallbackImage = bitmap }
            clearSmall()
            clearRetained()
        }

        fun clearFallback() {
            fallbackImage = null
            needsFallback = false
            failed = false
        }

        fun markFailed() {
            needsFallback = false
            if (!cleared && image == null) failed = true
        }

        override fun startLoad() {
            if (cleared || !canDisplay(photo)) return
            var syncBitmap: Bitmap? = null
            smallSlot =
                startSlot(
                    photo = photo,
                    box = smallBox(),
                    priority = Priority.HIGH,
                    onCleared = ::clearSlotImage,
                    onFailed = ::onSlotFailed,
                ) { bitmap, fromMemory ->
                    if (fromMemory) syncBitmap = bitmap
                    else onSmallReady(bitmap, fromMemory = false)
                }
            syncBitmap?.let { onSmallReady(it, fromMemory = true) }
        }

        private fun ensureSharp() {
            if (cleared || !allowSharp || !canDisplay(photo)) return
            val currentSharp = sharpImage
            val displayed = currentSharp ?: smallImage
            val currentSharpSlot = sharpSlot
            if (displayed == null && currentSharpSlot == null) return
            if (
                displayed != null && !PhotoSize.needsSharp(side, displayed.width, displayed.height)
            ) {
                return
            }
            val desiredBox = PhotoSize.sharpBox(side)
            if (currentSharpSlot != null && currentSharpSlot.box >= desiredBox) return
            if (currentSharp != null && currentSharpSlot != null) {
                retainedSlot?.release()
                retainedSlot = currentSharpSlot
                retainedImage = currentSharp
                clearSmall()
            } else {
                currentSharpSlot?.release()
            }
            sharpSlot = null
            sharpImage = null
            needsFallback = false
            startSharp(desiredBox)
        }

        private fun startSharp(sharpSize: Int) {
            if (cleared || !canDisplay(photo)) return
            var syncBitmap: Bitmap? = null
            sharpSlot =
                startSlot(
                    photo = photo,
                    box = sharpSize,
                    priority = Priority.LOW,
                    onCleared = ::clearSlotImage,
                    onFailed = ::onSlotFailed,
                ) { bitmap, fromMemory ->
                    if (fromMemory) syncBitmap = bitmap
                    else onSharpReady(bitmap, fromMemory = false)
                }
            syncBitmap?.let { onSharpReady(it, fromMemory = true) }
        }

        private fun onSmallReady(bitmap: Bitmap, fromMemory: Boolean) {
            if (!fromMemory && !canDisplay(photo)) {
                post { forceClear() }
                return
            }
            applyPicture(fromMemory) {
                smallImage = bitmap.asImageBitmap()
                fallbackImage = null
            }
            val slot = smallSlot
            runOrPost(fromMemory) {
                if (smallSlot === slot) {
                    clearRetained()
                    ensureSharp()
                }
            }
        }

        private fun onSharpReady(bitmap: Bitmap, fromMemory: Boolean) {
            if (!fromMemory && !canDisplay(photo)) {
                post { forceClear() }
                return
            }
            applyPicture(fromMemory) {
                sharpImage = bitmap.asImageBitmap()
                fallbackImage = null
            }
            val slot = sharpSlot
            runOrPost(fromMemory) {
                if (sharpSlot === slot) {
                    clearSmall()
                    clearRetained()
                }
            }
        }

        private fun onSlotFailed() {
            if (canDisplay(photo)) needsFallback = true
        }

        private fun applyPicture(fromMemory: Boolean, set: () -> Unit) {
            if (image == null) {
                val elapsed = SystemClock.elapsedRealtime() - appearedAtMs
                if (!fromMemory && elapsed > InstantArrivalMs) {
                    alpha = 0f
                    fadeIn = true
                } else {
                    alpha = 1f
                    fadeIn = false
                }
            }
            set()
            failed = false
            needsFallback = false
        }
    }

    inner class Poster(photo: Photo, private val tileSide: Int) : Holder(photo) {
        fun update(nextPhoto: Photo) {
            if (cleared || nextPhoto.revision == photo.revision) return
            reload(nextPhoto)
        }

        override fun startLoad() {
            if (cleared || !canDisplay(photo)) return
            for (box in PhotoSize.posterSharpBoxes(tileSide)) {
                val hit = tryCacheSlot(photo, box, ::clearSlotImage)
                if (hit != null) {
                    sharpSlot = hit.first
                    sharpImage = hit.second.asImageBitmap()
                    clearRetained()
                    return
                }
            }
            tryCacheSlot(photo, smallBox(), ::clearSlotImage)?.let { (slot, bitmap) ->
                smallSlot = slot
                smallImage = bitmap.asImageBitmap()
                clearRetained()
            }
            sharpSlot =
                startSlot(
                    photo = photo,
                    box = PhotoSize.posterLoadBox(tileSide),
                    priority = Priority.IMMEDIATE,
                    onCleared = ::clearSlotImage,
                ) { bitmap, _ ->
                    if (!canDisplay(photo)) {
                        post { forceClear() }
                    } else {
                        sharpImage = bitmap.asImageBitmap()
                        post {
                            clearSmall()
                            clearRetained()
                        }
                    }
                }
        }
    }
}

private data class TileSource(val uri: Uri, val signature: TileSignature)

private object TileLoaderRegistry {
    @Volatile private var checkVisible: (Long, Long) -> Boolean = { _, _ -> false }
    private val running = ConcurrentHashMap<TileSignature, Int>()
    private var registered = false

    fun isStarted(signature: TileSignature): Boolean = running.containsKey(signature)

    fun isVisible(sourceId: Long, visibilityEpoch: Long): Boolean =
        checkVisible(sourceId, visibilityEpoch)

    fun onStart(signature: TileSignature) {
        running.compute(signature) { _, count -> (count ?: 0) + 1 }
    }

    fun onFinish(signature: TileSignature) {
        running.compute(signature) { _, count ->
            if (count == null || count <= 1) null else count - 1
        }
    }

    @Synchronized
    fun ensureRegistered(app: Application, checkVisible: (Long, Long) -> Boolean) {
        this.checkVisible = checkVisible
        if (registered) return
        val loader = TileModelLoader(app.contentResolver)
        Glide.get(app).registry.prepend(TileSource::class.java, Bitmap::class.java, loader)
        registered = true
    }

    @Synchronized
    fun detach(checkVisible: (Long, Long) -> Boolean) {
        if (this.checkVisible === checkVisible) {
            this.checkVisible = { _, _ -> false }
        }
    }
}

private class TileModelLoader(private val resolver: ContentResolver) :
    ModelLoader<TileSource, Bitmap>, ModelLoaderFactory<TileSource, Bitmap> {
    override fun build(multiFactory: MultiModelLoaderFactory): ModelLoader<TileSource, Bitmap> =
        this

    override fun teardown() = Unit

    override fun buildLoadData(
        model: TileSource,
        width: Int,
        height: Int,
        options: Options,
    ): ModelLoader.LoadData<Bitmap> =
        ModelLoader.LoadData(ObjectKey(model), TileDataFetcher(resolver, model, width, height))

    override fun handles(model: TileSource): Boolean = true
}

private class TileDataFetcher(
    private val resolver: ContentResolver,
    private val model: TileSource,
    private val width: Int,
    private val height: Int,
) : DataFetcher<Bitmap> {
    override fun loadData(priority: Priority, callback: DataFetcher.DataCallback<in Bitmap>) {
        val signature = model.signature
        if (!TileLoaderRegistry.isVisible(signature.sourceId, signature.visibilityEpoch)) {
            callback.onLoadFailed(SecurityException("Asset is no longer visible"))
            return
        }
        TileLoaderRegistry.onStart(signature)
        try {
            val bitmap =
                try {
                    resolver.loadThumbnail(model.uri, Size(width, height), null)
                } catch (error: IOException) {
                    callback.onLoadFailed(error)
                    return
                } catch (error: SecurityException) {
                    callback.onLoadFailed(error)
                    return
                }
            if (!TileLoaderRegistry.isVisible(signature.sourceId, signature.visibilityEpoch)) {
                bitmap.recycle()
                callback.onLoadFailed(SecurityException("Asset is no longer visible"))
                return
            }
            callback.onDataReady(bitmap)
        } finally {
            TileLoaderRegistry.onFinish(signature)
        }
    }

    override fun cleanup() = Unit

    override fun cancel() = Unit

    override fun getDataClass(): Class<Bitmap> = Bitmap::class.java

    override fun getDataSource(): DataSource = DataSource.LOCAL
}
