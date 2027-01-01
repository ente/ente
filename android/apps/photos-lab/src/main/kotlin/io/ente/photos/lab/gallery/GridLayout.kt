package io.ente.photos.lab.gallery

import androidx.compose.ui.geometry.Rect
import java.time.DayOfWeek
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

internal enum class TimelineGrouping {
    Day,
    Week,
    Month,
    Year,
}

internal data class Section(
    val date: LocalDate,
    val firstPhoto: Int,
    val count: Int,
    val key: String,
)

internal fun interface TakenAt {
    operator fun get(index: Int): Long
}

internal class SectionIndex(
    val photoCount: Int,
    takenAtMillis: TakenAt,
    zone: ZoneId,
    val grouping: TimelineGrouping,
) {
    val sections: List<Section>

    init {
        val starts = ArrayList<LocalDate>()
        val firstIndices = ArrayList<Int>()
        var bucketStartMs = Long.MAX_VALUE
        for (index in 0 until photoCount) {
            val takenAt = takenAtMillis[index]
            if (takenAt < bucketStartMs) {
                val date = Instant.ofEpochMilli(takenAt).atZone(zone).toLocalDate()
                val bucketDate =
                    when (grouping) {
                        TimelineGrouping.Day -> date
                        TimelineGrouping.Week -> date.with(DayOfWeek.MONDAY)
                        TimelineGrouping.Month -> date.withDayOfMonth(1)
                        TimelineGrouping.Year -> date.withDayOfYear(1)
                    }
                bucketStartMs = bucketDate.atStartOfDay(zone).toInstant().toEpochMilli()
                starts.add(bucketDate)
                firstIndices.add(index)
            }
        }
        sections =
            List(starts.size) { i ->
                val first = firstIndices[i]
                val next = if (i + 1 < starts.size) firstIndices[i + 1] else photoCount
                val date = starts[i]
                Section(
                    date = date,
                    firstPhoto = first,
                    count = next - first,
                    key = "${grouping.name}:$date",
                )
            }
    }

    fun sectionOfPhoto(photoIndex: Int): Int {
        var low = 0
        var high = sections.size - 1
        while (low <= high) {
            val mid = (low + high) ushr 1
            val section = sections[mid]
            when {
                photoIndex < section.firstPhoto -> high = mid - 1
                photoIndex >= section.firstPhoto + section.count -> low = mid + 1
                else -> return mid
            }
        }
        return sections.lastIndex.coerceAtLeast(0)
    }
}

internal class GalleryArrangement(
    val sectionIndex: SectionIndex,
    ratios: FloatArray,
    val style: GridStyle,
    val effectiveColumns: Int,
    val widthPx: Float,
    val gapPx: Float,
    val marginPx: Float,
    val radiusPx: Float,
    val titleHeightPx: Float,
    sectionGapPx: Float,
) {
    val sections: List<Section>
        get() = sectionIndex.sections

    val innerWidthPx: Float = max(1f, widthPx - 2f * marginPx)
    val unitPx: Float = (innerWidthPx - gapPx * (effectiveColumns - 1)) / effectiveColumns
    val tileRequestSide: Int = unitPx.roundToInt().coerceAtLeast(1)
    val spannedRequestSide: Int =
        min(widthPx, unitPx * 1.5f).roundToInt().coerceAtLeast(tileRequestSide)

    val sectionTops = FloatArray(sections.size)
    val tileAreaTops = FloatArray(sections.size)
    val sectionBottoms = FloatArray(sections.size)
    val height: Float

    private val mosaicSections: Array<MosaicTiles?>? =
        if (style.isMosaic) arrayOfNulls(sections.size) else null

    init {
        var y = 0f
        for (s in sections.indices) {
            val section = sections[s]
            sectionTops[s] = y
            y += titleHeightPx
            tileAreaTops[s] = y
            val sectionHeight =
                if (mosaicSections != null) {
                    val placed =
                        MosaicLayout.place(
                            ratios = ratios,
                            start = section.firstPhoto,
                            count = section.count,
                            columns = effectiveColumns,
                            width = innerWidthPx,
                            gap = gapPx,
                        )
                    mosaicSections[s] = placed
                    placed.height
                } else {
                    val rows = (section.count + effectiveColumns - 1) / effectiveColumns
                    if (rows <= 0) 0f else rows * unitPx + (rows - 1) * gapPx
                }
            y += sectionHeight
            sectionBottoms[s] = y
            y += sectionGapPx
        }
        height = if (sections.isEmpty()) 0f else max(0f, y - sectionGapPx)
    }

    fun titleMiddle(section: Int): Float = sectionTops[section] + titleHeightPx * 0.5f

    fun tileRect(photoIndex: Int): Rect {
        val s = sectionIndex.sectionOfPhoto(photoIndex)
        val local = photoIndex - sections[s].firstPhoto
        val tiles = mosaicSections?.get(s)
        if (tiles != null) {
            val left = marginPx + tiles.lefts[local]
            val top = tileAreaTops[s] + tiles.tops[local]
            return Rect(left, top, left + tiles.widths[local], top + tiles.heights[local])
        }
        val col = local % effectiveColumns
        val row = local / effectiveColumns
        val left = marginPx + col * (unitPx + gapPx)
        val top = tileAreaTops[s] + row * (unitPx + gapPx)
        return Rect(left, top, left + unitPx, top + unitPx)
    }

    fun tileRequestSide(photoIndex: Int): Int {
        if (!style.isMosaic) return tileRequestSide
        val s = sectionIndex.sectionOfPhoto(photoIndex)
        val local = photoIndex - sections[s].firstPhoto
        val tiles = mosaicSections?.get(s) ?: return tileRequestSide
        val w = tiles.widths[local]
        val h = tiles.heights[local]
        return if (w > unitPx * 1.25f || h > unitPx * 1.25f) spannedRequestSide else tileRequestSide
    }

    fun sectionAtY(y: Float): Int {
        if (sections.isEmpty()) return 0
        var low = 0
        var high = sections.size
        while (low < high) {
            val mid = (low + high) ushr 1
            if (sectionTops[mid] > y) high = mid else low = mid + 1
        }
        return (low - 1).coerceIn(0, sections.lastIndex)
    }

    fun visibleSections(topY: Float, bottomY: Float): IntRange {
        if (sections.isEmpty()) return IntRange.EMPTY
        var low = 0
        var high = sections.size
        while (low < high) {
            val mid = (low + high) ushr 1
            if (sectionBottoms[mid] > topY) high = mid else low = mid + 1
        }
        val first = low
        if (first >= sections.size) return IntRange.EMPTY

        low = first
        high = sections.size
        while (low < high) {
            val mid = (low + high) ushr 1
            if (sectionTops[mid] >= bottomY) high = mid else low = mid + 1
        }
        val last = low - 1
        return if (last < first) IntRange.EMPTY else first..last
    }

    fun collectVisiblePhotos(topY: Float, bottomY: Float, out: MutableList<Int>) {
        out.clear()
        val range = visibleSections(topY, bottomY)
        if (range.isEmpty()) return
        for (s in range) {
            val section = sections[s]
            val areaTop = tileAreaTops[s]
            val tiles = mosaicSections?.get(s)
            if (tiles != null) {
                val relTop = topY - areaTop
                val relBottom = bottomY - areaTop
                val tops = tiles.tops
                val heights = tiles.heights
                for (i in 0 until section.count) {
                    val t = tops[i]
                    if (t < relBottom && t + heights[i] > relTop) {
                        out.add(section.firstPhoto + i)
                    }
                }
            } else {
                val stride = unitPx + gapPx
                val firstRow = ((topY - areaTop) / stride).toInt().coerceAtLeast(0)
                val lastRow = ((bottomY - areaTop) / stride).toInt().coerceAtLeast(0)
                val startLocal = (firstRow * effectiveColumns).coerceIn(0, section.count)
                val endLocal = ((lastRow + 1) * effectiveColumns).coerceIn(0, section.count)
                for (i in startLocal until endLocal) {
                    out.add(section.firstPhoto + i)
                }
            }
        }
    }

    fun photoAt(x: Float, y: Float): Int? {
        if (sections.isEmpty()) return null
        val s = sectionAtY(y)
        val section = sections[s]
        val areaTop = tileAreaTops[s]
        if (y < areaTop || y > sectionBottoms[s]) return null
        val tiles = mosaicSections?.get(s)
        if (tiles != null) {
            val relX = x - marginPx
            val relY = y - areaTop
            for (i in 0 until section.count) {
                val l = tiles.lefts[i]
                val t = tiles.tops[i]
                if (
                    relX >= l &&
                        relX <= l + tiles.widths[i] &&
                        relY >= t &&
                        relY <= t + tiles.heights[i]
                ) {
                    return section.firstPhoto + i
                }
            }
            return null
        }
        val stride = unitPx + gapPx
        val col = ((x - marginPx) / stride).toInt().coerceIn(0, effectiveColumns - 1)
        val row = ((y - areaTop) / stride).toInt().coerceAtLeast(0)
        val local = row * effectiveColumns + col
        return if (local in 0 until section.count) section.firstPhoto + local else null
    }

    fun nearestPhoto(x: Float, y: Float, topY: Float, bottomY: Float): Int? {
        val visible = ArrayList<Int>(64)
        collectVisiblePhotos(topY, bottomY, visible)
        if (visible.isEmpty()) return if (sectionIndex.photoCount > 0) 0 else null
        var best = visible[0]
        var bestDist = Float.POSITIVE_INFINITY
        for (photo in visible) {
            val rect = tileRect(photo)
            val dist = hypot(rect.center.x - x, rect.center.y - y)
            if (dist < bestDist) {
                bestDist = dist
                best = photo
            }
        }
        return best
    }
}
