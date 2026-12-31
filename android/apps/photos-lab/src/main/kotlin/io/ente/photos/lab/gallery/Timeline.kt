package io.ente.photos.lab.gallery

import io.ente.devicemedia.DeviceAssetIdentity
import io.ente.devicemedia.DeviceMediaType
import io.ente.localmedia.bindings.AssetLocator
import io.ente.localmedia.bindings.MediaType
import io.ente.localmedia.bindings.VisibleAsset
import java.time.ZoneId

internal enum class Badge {
    Video,
    SlowMotion,
    Gif,
    Raw,
}

internal enum class MediaKind {
    FAVORITE,
    VIDEO,
    SLOW_MOTION,
    SCREENSHOT,
    ANIMATED,
    RAW;

    fun matches(photo: Photo): Boolean =
        when (this) {
            FAVORITE -> photo.isFavorite
            VIDEO -> photo.isVideo
            SLOW_MOTION -> photo.badge == Badge.SlowMotion
            SCREENSHOT -> !photo.isVideo && photo.isScreenshot
            ANIMATED -> photo.badge == Badge.Gif
            RAW -> photo.badge == Badge.Raw
        }
}

internal sealed interface TimelineFilter {
    data class Album(val key: String) : TimelineFilter

    data class Kind(val kind: MediaKind) : TimelineFilter
}

internal data class Photo(
    val id: Long,
    val visibilityEpoch: Long,
    val identity: DeviceAssetIdentity,
    val revision: Long,
    val mediaType: DeviceMediaType,
    val takenAt: Long,
    val width: Int?,
    val height: Int?,
    val durationMs: Long?,
    val badge: Badge?,
    val isFavorite: Boolean,
    val name: String?,
    val folder: String?,
    val albumKey: String?,
    val mimeType: String?,
) {
    val isVideo
        get() = mediaType == DeviceMediaType.VIDEO

    val isScreenshot: Boolean
        get() =
            folder != null &&
                folder.trimEnd('/').substringAfterLast('/').equals("Screenshots", ignoreCase = true)

    val uri
        get() = identity.contentUri(mediaType)

    val aspectRatio: Float
        get() {
            val w = width ?: return 1f
            val h = height ?: return 1f
            if (w <= 0 || h <= 0) return 1f
            return w.toFloat() / h.toFloat()
        }
}

internal data class Album(
    val filter: TimelineFilter,
    val title: String,
    val count: Int,
    val cover: Photo,
)

internal class Timeline(val photos: List<Photo>) {
    val zone: ZoneId = ZoneId.systemDefault()
    val ratios: FloatArray by lazy { FloatArray(photos.size) { photos[it].aspectRatio } }

    private val sectionCache = arrayOfNulls<SectionIndex>(TimelineGrouping.entries.size)
    private val indexById: HashMap<Long, Int> by lazy {
        HashMap<Long, Int>(photos.size * 2).also { map ->
            for (i in photos.indices) {
                map.putIfAbsent(photos[i].id, i)
            }
        }
    }

    fun sections(grouping: TimelineGrouping): SectionIndex {
        val ordinal = grouping.ordinal
        return sectionCache[ordinal]
            ?: SectionIndex(photos.size, TakenAt { photos[it].takenAt }, zone, grouping).also {
                sectionCache[ordinal] = it
            }
    }

    fun indexOf(id: Long): Int = indexById[id] ?: -1
}

internal fun VisibleAsset.toPhoto(): Photo {
    val source = (locator as AssetLocator.MediaStore).identity
    val volume = source.volumeName.intern()
    val folder = relativePath?.intern()
    val isVideo = mediaType == MediaType.VIDEO
    return Photo(
        id = sourceId,
        visibilityEpoch = visibilityEpoch,
        identity =
            DeviceAssetIdentity(
                volume,
                source.mediaStoreId,
                source.generationAdded,
            ),
        revision = revisionStamp?.toLongOrNull() ?: 0L,
        mediaType = if (isVideo) DeviceMediaType.VIDEO else DeviceMediaType.IMAGE,
        takenAt = displayTimeUs / 1_000,
        width = pixelW,
        height = pixelH,
        durationMs = durationMs,
        badge =
            when {
                isVideo && (captureFpsMilli ?: 0) >= 100_000 -> Badge.SlowMotion
                isVideo -> Badge.Video
                mimeType == "image/gif" -> Badge.Gif
                mimeType in rawTypes -> Badge.Raw
                else -> null
            },
        isFavorite = isFavorite,
        name = displayName,
        folder = folder,
        albumKey = folder?.let { "$volume:$it".intern() },
        mimeType = mimeType?.intern(),
    )
}

private val rawTypes =
    setOf(
        "image/x-adobe-dng",
        "image/dng",
        "image/x-canon-cr2",
        "image/x-canon-cr3",
        "image/x-nikon-nef",
        "image/x-nikon-nrw",
        "image/x-sony-arw",
        "image/x-panasonic-rw2",
        "image/x-olympus-orf",
        "image/x-fuji-raf",
        "image/x-samsung-srw",
        "image/x-pentax-pef",
    )
