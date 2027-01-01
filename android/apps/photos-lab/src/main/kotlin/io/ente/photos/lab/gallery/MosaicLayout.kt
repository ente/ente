package io.ente.photos.lab.gallery

import kotlin.math.max
import kotlin.math.min

internal class MosaicTiles(
    val lefts: FloatArray,
    val tops: FloatArray,
    val widths: FloatArray,
    val heights: FloatArray,
    val height: Float,
)

internal object MosaicLayout {
    private const val Shortest = 0.72f
    private const val Tallest = 1.75f
    private const val Landscape = 1.25f
    private const val MinRatio = 0.45f
    private const val MaxRatio = 2.8f

    fun place(
        ratios: FloatArray,
        start: Int,
        count: Int,
        columns: Int,
        width: Float,
        gap: Float,
    ): MosaicTiles {
        if (count <= 0 || columns <= 0 || width <= 0f) {
            return MosaicTiles(FloatArray(0), FloatArray(0), FloatArray(0), FloatArray(0), 0f)
        }
        val clamped = FloatArray(count) { i -> clampRatio(ratios[start + i]) }
        if (count < columns * 2) {
            return rows(clamped, columns, width, gap)
        }
        val chunkSize = columns * 12
        if (count <= chunkSize + columns * 2) {
            return placeChunk(clamped, 0, count, columns, width, gap)
        }
        val lefts = FloatArray(count)
        val tops = FloatArray(count)
        val widths = FloatArray(count)
        val heights = FloatArray(count)

        val boundaries = ArrayList<Int>()
        var end = count
        while (end > 0) {
            val next = end - chunkSize
            val chunkStart = if (next < columns * 2) 0 else next
            boundaries.add(chunkStart)
            end = chunkStart
        }
        boundaries.reverse()

        var y = 0f
        for (i in boundaries.indices) {
            val chunkStart = boundaries[i]
            val chunkEnd = if (i + 1 < boundaries.size) boundaries[i + 1] else count
            val chunkCount = chunkEnd - chunkStart
            val placed = placeChunk(clamped, chunkStart, chunkCount, columns, width, gap)
            for (j in 0 until chunkCount) {
                val out = chunkStart + j
                lefts[out] = placed.lefts[j]
                tops[out] = placed.tops[j] + y
                widths[out] = placed.widths[j]
                heights[out] = placed.heights[j]
            }
            y += placed.height + gap
        }
        return MosaicTiles(lefts, tops, widths, heights, max(0f, y - gap))
    }

    private fun clampRatio(ratio: Float): Float =
        if (!ratio.isFinite() || ratio <= 0f) 1f else ratio.coerceIn(MinRatio, MaxRatio)

    private fun rows(ratios: FloatArray, columns: Int, width: Float, gap: Float): MosaicTiles {
        val count = ratios.size
        val rowCount = (count + columns - 1) / max(columns, 1)
        val unit = (width - gap * (columns - 1)) / columns
        val lefts = FloatArray(count)
        val tops = FloatArray(count)
        val widths = FloatArray(count)
        val heights = FloatArray(count)
        var y = 0f
        for (row in 0 until rowCount) {
            val rowStart = count * row / rowCount
            val rowEnd = count * (row + 1) / rowCount
            val n = rowEnd - rowStart
            val rowWidth =
                if (columns > 3 && n < columns) {
                    min(width, (n + 0.6f) * unit + n * gap)
                } else {
                    width
                }
            val space = max(1f, rowWidth - gap * (n - 1))
            var total = 0f
            for (i in rowStart until rowEnd) total += ratios[i]
            val minH = if (columns > 3) unit * 0.65f else width * 0.25f
            val maxH = if (columns > 3) min(width * 1.1f, unit * 2.1f) else width * 1.1f
            val h = (space / total).coerceIn(minH, maxH)
            var x = 0f
            for (i in rowStart until rowEnd) {
                val w = space * ratios[i] / total
                lefts[i] = x
                tops[i] = y
                widths[i] = w
                heights[i] = h
                x += w + gap
            }
            y += h + gap
        }
        return MosaicTiles(lefts, tops, widths, heights, max(0f, y - gap))
    }

    private fun placeChunk(
        ratios: FloatArray,
        offset: Int,
        count: Int,
        columns: Int,
        width: Float,
        gap: Float,
    ): MosaicTiles {
        val narrow = BooleanArray(count)
        val stack = Stack(columns, width, gap, count)
        while (true) {
            stack.reset()
            for (index in 0 until count) {
                val ratio = ratios[offset + count - 1 - index]
                stack.add(ratio, canSpan = !narrow[index])
            }
            val tiles = stack.leveled()
            val misfit = stack.misfit(tiles, ratios, offset) ?: return tiles
            if (narrow[misfit]) return tiles
            narrow[misfit] = true
        }
    }

    private class Stack(
        private val columns: Int,
        width: Float,
        private val gap: Float,
        private val capacity: Int,
    ) {
        private val unit = (width - gap * (columns - 1)) / columns
        private val frameX = FloatArray(capacity)
        private val frameY = FloatArray(capacity)
        private val frameW = FloatArray(capacity)
        private val frameH = FloatArray(capacity)
        private val tops = FloatArray(columns)
        private val last = IntArray(columns)
        private var size = 0
        private var sinceWide = 2

        fun reset() {
            size = 0
            sinceWide = 2
            tops.fill(0f)
            last.fill(-1)
        }

        fun add(ratio: Float, canSpan: Boolean) {
            if (ratio > Landscape) {
                sinceWide += 1
                if (canSpan && sinceWide > 2) {
                    val pair = levelPair()
                    if (pair >= 0) {
                        place(ratio, pair, pair + 1)
                        sinceWide = 0
                        return
                    }
                }
            }
            var column = 0
            for (c in 1 until columns) {
                if (tops[c] <= tops[column]) column = c
            }
            place(ratio, column, column)
        }

        private fun place(ratio: Float, startCol: Int, endCol: Int) {
            var top = 0f
            for (c in startCol..endCol) {
                if (tops[c] > top) top = tops[c]
            }
            for (c in startCol..endCol) {
                val above = last[c]
                if (above >= 0) {
                    frameH[above] += top - tops[c]
                }
            }
            val span = endCol - startCol + 1
            val wide = span * unit + (span - 1) * gap
            val height = (wide / ratio).coerceIn(unit * Shortest, unit * Tallest)
            val idx = size++
            frameX[idx] = startCol * (unit + gap)
            frameY[idx] = top
            frameW[idx] = wide
            frameH[idx] = height
            for (c in startCol..endCol) {
                tops[c] = top + height + gap
                last[c] = idx
            }
        }

        private fun levelPair(): Int {
            var hasEmpty = false
            for (c in 0 until columns) {
                if (last[c] < 0) {
                    hasEmpty = true
                    break
                }
            }
            var bestPair = -1
            var bestTop = Float.POSITIVE_INFINITY
            for (c in 0 until columns - 1) {
                val ok =
                    if (hasEmpty) {
                        last[c] < 0 && last[c + 1] < 0
                    } else {
                        val top = max(tops[c], tops[c + 1])
                        columnReady(c, top) && columnReady(c + 1, top)
                    }
                if (ok) {
                    val top = max(tops[c], tops[c + 1])
                    if (top < bestTop) {
                        bestTop = top
                        bestPair = c
                    }
                }
            }
            return bestPair
        }

        private fun columnReady(column: Int, top: Float): Boolean =
            tops[column] == top || (!overhangs(column) && top - tops[column] < unit * 0.45f)

        private fun overhangs(column: Int): Boolean {
            val index = last[column]
            if (index < 0 || frameW[index] <= unit * 1.5f) return false
            var count = 0
            for (c in 0 until columns) {
                if (last[c] == index) count++
            }
            return count == 1
        }

        fun misfit(tiles: MosaicTiles, ratios: FloatArray, offset: Int): Int? {
            for (c in 0 until columns) {
                if (overhangs(c)) return last[c]
            }
            var squeezed = false
            for (c in 0 until columns) {
                val index = last[c]
                if (index < 0) continue
                val out = size - 1 - index
                val shape = tiles.widths[out] / tiles.heights[out]
                val ratio = ratios[offset + out]
                if (min(shape / ratio, ratio / shape) < 0.55f) {
                    squeezed = true
                    break
                }
            }
            if (!squeezed) return null
            val floor = max(0, size - columns * 2)
            for (i in size - 1 downTo floor) {
                if (frameW[i] > unit * 1.5f) return i
            }
            return null
        }

        fun leveled(): MosaicTiles {
            var sumTops = 0f
            for (c in 0 until columns) sumTops += tops[c]
            var edge = sumTops / columns - gap
            for (c in 0 until columns) {
                val index = last[c]
                if (index >= 0) {
                    edge = max(edge, frameY[index] + unit * Shortest)
                }
            }
            val lefts = FloatArray(size)
            val topsOut = FloatArray(size)
            val widths = FloatArray(size)
            val heights = FloatArray(size)
            for (i in 0 until size) {
                val out = size - 1 - i
                val isEnd = isEndIndex(i)
                val h = if (isEnd) edge - frameY[i] else frameH[i]
                lefts[out] = frameX[i]
                topsOut[out] = edge - (frameY[i] + h)
                widths[out] = frameW[i]
                heights[out] = h
            }
            return MosaicTiles(lefts, topsOut, widths, heights, edge)
        }

        private fun isEndIndex(index: Int): Boolean {
            for (c in 0 until columns) {
                if (last[c] == index) return true
            }
            return false
        }
    }
}
