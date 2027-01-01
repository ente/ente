package io.ente.devicemedia

import android.content.ContentResolver
import android.content.Context
import android.graphics.Bitmap
import android.graphics.ImageDecoder
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.CancellationSignal
import android.os.OperationCanceledException
import android.util.LruCache
import android.util.Size
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext

public data class ThumbnailCacheKey(
    public val identity: DeviceAssetIdentity,
    public val generationModified: Long,
    public val relativePath: String?,
    public val visibilityRevision: Long,
    public val targetWidth: Int,
    public val targetHeight: Int,
)

public class ThumbnailLoader(
    context: Context,
    maxConcurrentDecodes: Int = 4,
    maxConcurrentAIDecodes: Int = 1,
    memoryCacheBytes: Int = 64 * 1024 * 1024,
    private val permissions: MediaPermissionManager,
    private val ioDispatcher: CoroutineDispatcher = Dispatchers.IO,
    private val reader: MediaLibraryReader,
) {
    private val appContext: Context = context.applicationContext
    private val contentResolver: ContentResolver = appContext.contentResolver
    private val interactiveGate = Semaphore(permits = maxConcurrentDecodes.coerceAtLeast(1))
    private val aiGate = Semaphore(permits = maxConcurrentAIDecodes.coerceAtLeast(1))
    private val maxCacheBytes: Int = memoryCacheBytes.coerceAtLeast(1024)
    private val maxCachedBitmapBytes: Int =
        minOf(MAX_CACHED_THUMBNAIL_BYTES, maxCacheBytes / 4).coerceAtLeast(1)

    private val cache: LruCache<ThumbnailCacheKey, Bitmap> =
        object : LruCache<ThumbnailCacheKey, Bitmap>(maxCacheBytes) {
            override fun sizeOf(key: ThumbnailCacheKey, value: Bitmap): Int =
                value.allocationByteCount.coerceAtLeast(1)
        }

    init {
        permissions.addVisibilityChangeListener { cache.evictAll() }
    }

    public fun clearMemoryCache() {
        cache.evictAll()
    }

    public fun evict(identity: DeviceAssetIdentity) {
        evictAll(listOf(identity))
    }

    public fun evictAll(identities: Collection<DeviceAssetIdentity>) {
        if (identities.isEmpty()) return
        val targets = identities as? Set<DeviceAssetIdentity> ?: identities.toSet()
        for (key in cache.snapshot().keys) {
            if (key.identity in targets) {
                cache.remove(key)
            }
        }
    }

    public fun cachedThumbnail(asset: DeviceAsset, targetSize: Size): Bitmap? {
        if (targetSize.width <= 0 || targetSize.height <= 0) return null
        val state = permissions.cachedState() ?: return null
        if (!state.permissions.canRead(asset.mediaType)) {
            return null
        }
        return cache.get(cacheKey(asset, state.visibilityRevision, targetSize))
    }

    // Trusts the caller's snapshot of the asset, so a scrolling grid never queries MediaStore.
    public suspend fun loadThumbnail(
        identity: DeviceAssetIdentity,
        mediaType: DeviceMediaType,
        generationModified: Long,
        targetSize: Size,
    ): Bitmap {
        requirePositive(targetSize)
        return interactiveGate.withPermit {
            withContext(ioDispatcher) {
                val revision = readableRevision(mediaType)
                val key = cacheKey(identity, generationModified, null, revision, targetSize)
                cache.get(key)?.let {
                    return@withContext it
                }
                val bitmap = decodeWithCancellation(identity, mediaType, targetSize)
                recycleOnFailure(bitmap) {
                    if (readableRevision(mediaType) != revision) {
                        throw DeviceMediaException.AssetModifiedDuringRead(identity)
                    }
                    cacheIfSmall(key, bitmap)
                }
            }
        }
    }

    public suspend fun loadThumbnail(
        asset: DeviceAsset,
        targetSize: Size,
        workload: MediaWorkload = MediaWorkload.INTERACTIVE,
    ): Bitmap {
        requirePositive(targetSize)
        val strict = workload != MediaWorkload.INTERACTIVE
        if (!strict) {
            // Grid cache hits trust the caller's snapshot.
            cachedThumbnail(asset, targetSize)?.let {
                return it
            }
        }

        val gate = if (workload == MediaWorkload.ON_DEVICE_AI) aiGate else interactiveGate
        return gate.withPermit {
            withContext(ioDispatcher) {
                val startState = permissions.currentReadState()
                if (!startState.permissions.canRead(asset.mediaType)) {
                    throw DeviceMediaException.PermissionDenied(startState.permissions)
                }
                if (strict) {
                    verifyStrictEligibleAsset(asset)
                    val preCacheState = permissions.currentReadState()
                    if (!preCacheState.permissions.canRead(asset.mediaType)) {
                        throw DeviceMediaException.PermissionDenied(preCacheState.permissions)
                    }
                    if (preCacheState.visibilityRevision == startState.visibilityRevision) {
                        cache
                            .get(cacheKey(asset, preCacheState.visibilityRevision, targetSize))
                            ?.let {
                                return@withContext it
                            }
                    }
                } else {
                    cache.get(cacheKey(asset, startState.visibilityRevision, targetSize))?.let {
                        return@withContext it
                    }
                }

                val bitmap = decodeWithCancellation(asset.identity, asset.mediaType, targetSize)
                recycleOnFailure(bitmap) {
                    val endState = permissions.currentReadState()
                    if (!endState.permissions.canRead(asset.mediaType)) {
                        throw DeviceMediaException.PermissionDenied(endState.permissions)
                    }
                    val postAsset =
                        reader.fetchAssetCancellable(
                            identity = asset.identity,
                            includeTrashed = true,
                            includePending = true,
                        ) ?: throw DeviceMediaException.NotVisible(asset.identity)

                    val postVerifyState = permissions.currentReadState()
                    if (!postVerifyState.permissions.canRead(asset.mediaType)) {
                        throw DeviceMediaException.PermissionDenied(postVerifyState.permissions)
                    }

                    val matchesAsset =
                        postAsset.generationModified == asset.generationModified &&
                            postAsset.relativePath == asset.relativePath
                    if (strict) {
                        verifyStrictAssetState(asset, postAsset)
                        if (
                            !matchesAsset ||
                                postVerifyState.visibilityRevision != startState.visibilityRevision
                        ) {
                            throw DeviceMediaException.AssetModifiedDuringRead(asset.identity)
                        }
                    } else if (postAsset.status != asset.status) {
                        throw DeviceMediaException.AssetModifiedDuringRead(asset.identity)
                    }

                    if (
                        matchesAsset &&
                            postVerifyState.visibilityRevision == endState.visibilityRevision
                    ) {
                        cacheIfSmall(
                            cacheKey(asset, postVerifyState.visibilityRevision, targetSize),
                            bitmap,
                        )
                    }
                }
            }
        }
    }

    private fun requirePositive(targetSize: Size) {
        if (targetSize.width <= 0 || targetSize.height <= 0) {
            throw DeviceMediaException.InvalidInput(
                "Thumbnail targetSize must be positive: ${targetSize.width}x${targetSize.height}"
            )
        }
    }

    private fun readableRevision(mediaType: DeviceMediaType): Long {
        val state = permissions.currentReadState()
        if (!state.permissions.canRead(mediaType)) {
            throw DeviceMediaException.PermissionDenied(state.permissions)
        }
        return state.visibilityRevision
    }

    private fun cacheIfSmall(key: ThumbnailCacheKey, bitmap: Bitmap) {
        if (bitmap.allocationByteCount <= maxCachedBitmapBytes) cache.put(key, bitmap)
    }

    private inline fun recycleOnFailure(bitmap: Bitmap, verify: () -> Unit): Bitmap {
        var delivered = false
        try {
            verify()
            delivered = true
            return bitmap
        } finally {
            if (!delivered) bitmap.recycle()
        }
    }

    private suspend fun verifyStrictEligibleAsset(asset: DeviceAsset) {
        val live =
            reader.fetchAssetCancellable(
                identity = asset.identity,
                includeTrashed = true,
                includePending = true,
            ) ?: throw DeviceMediaException.NotVisible(asset.identity)
        verifyStrictAssetState(asset, live)
        if (
            live.generationModified != asset.generationModified ||
                live.relativePath != asset.relativePath
        ) {
            throw DeviceMediaException.AssetModifiedDuringRead(asset.identity)
        }
    }

    private fun verifyStrictAssetState(expected: DeviceAsset, live: DeviceAsset) {
        when (live.status) {
            DeviceAssetStatus.UNKNOWN ->
                throw DeviceMediaException.UnknownAssetStatus(expected.identity)
            DeviceAssetStatus.PENDING -> throw DeviceMediaException.MediaPending(expected.identity)
            DeviceAssetStatus.TRASHED ->
                throw DeviceMediaException.TrashedOnDevice(expected.identity)
            DeviceAssetStatus.AVAILABLE -> Unit
        }
    }

    private suspend fun decodeWithCancellation(
        identity: DeviceAssetIdentity,
        mediaType: DeviceMediaType,
        targetSize: Size,
    ): Bitmap = withCancellationWatcher { signal, finishWatching ->
        try {
            val bitmap = decodeThumbnailSync(identity, mediaType, targetSize, signal)
            finishWatching()
            if (signal.isCanceled) {
                bitmap.recycle()
                throw CancellationException("Thumbnail decode cancelled")
            }
            bitmap
        } catch (error: CancellationException) {
            throw error
        } catch (error: Exception) {
            finishWatching()
            throw classifyDecodeFailure(identity, mediaType, error)
        }
    }

    private fun decodeThumbnailSync(
        identity: DeviceAssetIdentity,
        mediaType: DeviceMediaType,
        targetSize: Size,
        signal: CancellationSignal,
    ): Bitmap {
        val uri = identity.contentUri(mediaType)
        val primaryAttempt =
            try {
                contentResolver.loadThumbnail(uri, targetSize, signal)
            } catch (error: CancellationException) {
                throw error
            } catch (error: OperationCanceledException) {
                throw CancellationException("Thumbnail decode cancelled", error)
            } catch (error: SecurityException) {
                throw error
            } catch (_: Exception) {
                null
            }
        if (primaryAttempt != null) {
            if (signal.isCanceled) {
                primaryAttempt.recycle()
                throw CancellationException("Thumbnail decode cancelled")
            }
            return capDecodedBitmap(primaryAttempt, targetSize)
        }
        if (signal.isCanceled) {
            throw CancellationException("Thumbnail decode cancelled")
        }

        val fallback =
            when (mediaType) {
                DeviceMediaType.IMAGE -> decodeImageFallback(uri, targetSize, signal)
                DeviceMediaType.VIDEO -> decodeVideoFallback(uri, targetSize, signal)
            }
        return capDecodedBitmap(fallback, targetSize)
    }

    private fun decodeImageFallback(
        uri: Uri,
        targetSize: Size,
        signal: CancellationSignal,
    ): Bitmap {
        val source = ImageDecoder.createSource(contentResolver, uri)
        return ImageDecoder.decodeBitmap(source) { decoder, info, _ ->
            signal.throwIfCanceled()
            val srcWidth = info.size.width.coerceAtLeast(1)
            val srcHeight = info.size.height.coerceAtLeast(1)
            val scale =
                minOf(
                        targetSize.width.toFloat() / srcWidth.toFloat(),
                        targetSize.height.toFloat() / srcHeight.toFloat(),
                    )
                    .coerceAtMost(1.0f)
            val outWidth = (srcWidth * scale).toInt().coerceAtLeast(1)
            val outHeight = (srcHeight * scale).toInt().coerceAtLeast(1)
            decoder.setTargetSize(outWidth, outHeight)
            decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
        }
    }

    private fun decodeVideoFallback(
        uri: Uri,
        targetSize: Size,
        signal: CancellationSignal,
    ): Bitmap {
        if (signal.isCanceled) {
            throw CancellationException("Thumbnail decode cancelled")
        }
        MediaMetadataRetriever().use { retriever ->
            retriever.setDataSource(appContext, uri)
            if (signal.isCanceled) {
                throw CancellationException("Thumbnail decode cancelled")
            }
            val frame =
                retriever.getScaledFrameAtTime(
                    0L,
                    MediaMetadataRetriever.OPTION_CLOSEST_SYNC,
                    targetSize.width.coerceAtLeast(1),
                    targetSize.height.coerceAtLeast(1),
                )
                    ?: throw DeviceMediaException.OsError(
                        "Could not extract video thumbnail for $uri"
                    )
            return frame
        }
    }

    private fun capDecodedBitmap(bitmap: Bitmap, targetSize: Size): Bitmap {
        val maxWidth = targetSize.width.toLong() * 2L
        val maxHeight = targetSize.height.toLong() * 2L
        if (bitmap.width.toLong() <= maxWidth && bitmap.height.toLong() <= maxHeight) {
            return bitmap
        }
        val scale =
            minOf(
                    targetSize.width.toFloat() / bitmap.width.toFloat(),
                    targetSize.height.toFloat() / bitmap.height.toFloat(),
                )
                .coerceAtMost(1.0f)
        val outWidth = (bitmap.width * scale).toInt().coerceAtLeast(1)
        val outHeight = (bitmap.height * scale).toInt().coerceAtLeast(1)
        val scaled =
            try {
                Bitmap.createScaledBitmap(bitmap, outWidth, outHeight, true)
            } catch (error: Throwable) {
                bitmap.recycle()
                throw error
            }
        if (scaled !== bitmap) {
            bitmap.recycle()
        }
        return scaled
    }

    private suspend fun classifyDecodeFailure(
        identity: DeviceAssetIdentity,
        mediaType: DeviceMediaType,
        error: Exception,
    ): Throwable {
        if (error is DeviceMediaException) return error
        if (error is OperationCanceledException) {
            return CancellationException("Thumbnail decode cancelled", error)
        }
        val livePermissions = permissions.currentReadState().permissions
        if (error is SecurityException || !livePermissions.canRead(mediaType)) {
            return DeviceMediaException.PermissionDenied(livePermissions, error)
        }
        if (reader.isPhysicalVolumeConfirmedOffline(identity.volumeName)) {
            return DeviceMediaException.VolumeOffline(identity.volumeName)
        }
        val live =
            try {
                reader.fetchAssetCancellable(
                    identity = identity,
                    includeTrashed = true,
                    includePending = true,
                )
            } catch (fetchError: CancellationException) {
                throw fetchError
            } catch (fetchError: DeviceMediaException) {
                return fetchError
            } catch (_: Exception) {
                return mapDecodeError(identity, error)
            }
        if (live == null) {
            return DeviceMediaException.NotVisible(identity)
        }
        return mapDecodeError(identity, error)
    }

    private fun mapDecodeError(identity: DeviceAssetIdentity, error: Exception): Throwable {
        if (error is DeviceMediaException) return error
        if (error is OperationCanceledException) {
            return CancellationException("Thumbnail decode cancelled", error)
        }
        if (error is SecurityException) {
            return DeviceMediaException.PermissionDenied(
                permissions.currentReadState().permissions,
                error,
            )
        }
        return DeviceMediaException.OsError(
            "Failed to decode thumbnail for ${identity.stableKey}: ${error.message}",
            error,
        )
    }

    private fun cacheKey(
        asset: DeviceAsset,
        visibilityRevision: Long,
        targetSize: Size,
    ): ThumbnailCacheKey =
        cacheKey(
            identity = asset.identity,
            generationModified = asset.generationModified,
            relativePath = asset.relativePath,
            visibilityRevision = visibilityRevision,
            targetSize = targetSize,
        )

    private fun cacheKey(
        identity: DeviceAssetIdentity,
        generationModified: Long,
        relativePath: String?,
        visibilityRevision: Long,
        targetSize: Size,
    ): ThumbnailCacheKey =
        ThumbnailCacheKey(
            identity = identity,
            generationModified = generationModified,
            relativePath = relativePath,
            visibilityRevision = visibilityRevision,
            targetWidth = targetSize.width,
            targetHeight = targetSize.height,
        )

    private companion object {
        const val MAX_CACHED_THUMBNAIL_BYTES: Int = 8 * 1024 * 1024
    }
}
