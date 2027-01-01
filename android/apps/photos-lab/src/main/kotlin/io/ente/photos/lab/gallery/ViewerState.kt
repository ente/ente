package io.ente.photos.lab.gallery

import kotlin.math.abs

internal fun hasContentChanged(old: Photo, new: Photo): Boolean {
    if (old.id != new.id) return true
    if (old.visibilityEpoch != new.visibilityEpoch) return true
    if (old.isVideo != new.isVideo) return true
    if (old.width != new.width || old.height != new.height) return true
    if (old.durationMs != new.durationMs) return true
    if (old.mimeType != new.mimeType) return true
    if (old.revision != new.revision) {
        return old.isFavorite == new.isFavorite
    }
    return false
}

internal data class ViewerState(
    val items: List<Photo>,
    private val anchorIndex: Int,
    val contentVersion: Int = 0,
    private val pendingTrashedIds: Set<Long> = emptySet(),
    private val restoreId: Long? = null,
) {
    sealed interface RefreshOutcome {
        data object None : RefreshOutcome

        data class Stay(val indexChanged: Boolean) : RefreshOutcome

        data class MoveOn(val nextId: Long) : RefreshOutcome

        data object Leave : RefreshOutcome
    }

    sealed interface TrashOutcome {
        data object Ignore : TrashOutcome

        data class MoveOn(val nextId: Long) : TrashOutcome

        data object Leave : TrashOutcome
    }

    val current: Photo?
        get() = items.getOrNull(anchorIndex)

    val index: Int
        get() = if (items.isEmpty()) -1 else anchorIndex

    fun turn(newIndex: Int): Pair<ViewerState, Long?> {
        if (newIndex == index || newIndex !in items.indices) return this to null
        val next = copy(anchorIndex = newIndex, contentVersion = contentVersion + 1)
        return next to items[newIndex].id
    }

    fun refresh(newItems: List<Photo>?, isRefreshing: Boolean): Pair<ViewerState, RefreshOutcome> {
        val remainingTrashed =
            if (newItems.isNullOrEmpty() || pendingTrashedIds.isEmpty()) {
                emptySet()
            } else {
                pendingTrashedIds.filterTo(HashSet()) { id -> newItems.any { it.id == id } }
            }
        val visibleItems =
            if (newItems == null || remainingTrashed.isEmpty()) {
                newItems
            } else {
                newItems.filter { it.id !in remainingTrashed }
            }
        val previous = current
        val anchorId = previous?.id ?: restoreId
        if (visibleItems.isNullOrEmpty()) {
            val cleared =
                copy(
                    items = emptyList(),
                    contentVersion = contentVersion + 1,
                    pendingTrashedIds = remainingTrashed,
                    restoreId = anchorId,
                )
            val outcome = if (isRefreshing) RefreshOutcome.None else RefreshOutcome.Leave
            return cleared to outcome
        }
        val place = anchorId?.let { id -> visibleItems.indexOfFirst { it.id == id } } ?: -1
        if (place >= 0) {
            val changed = previous == null || hasContentChanged(previous, visibleItems[place])
            val version = if (changed) contentVersion + 1 else contentVersion
            val next = ViewerState(visibleItems, place, version, remainingTrashed)
            return next to RefreshOutcome.Stay(indexChanged = place != index)
        }
        if (isRefreshing && previous == null) {
            return copy(pendingTrashedIds = remainingTrashed) to RefreshOutcome.None
        }
        val next = afterRemoval(visibleItems, remainingTrashed)
        return next to RefreshOutcome.MoveOn(visibleItems[next.index].id)
    }

    fun finishTrash(deletedId: Long): Pair<ViewerState, TrashOutcome> {
        if (current?.id != deletedId) return this to TrashOutcome.Ignore
        val trashed = pendingTrashedIds + deletedId
        val remaining = items.filter { it.id != deletedId }
        if (remaining.isEmpty()) {
            val empty = ViewerState(emptyList(), 0, contentVersion + 1, trashed)
            return empty to TrashOutcome.Leave
        }
        val next = afterRemoval(remaining, trashed)
        return next to TrashOutcome.MoveOn(remaining[next.index].id)
    }

    private fun afterRemoval(remaining: List<Photo>, trashed: Set<Long>): ViewerState =
        ViewerState(
            items = remaining,
            anchorIndex = anchorIndex.coerceAtMost(remaining.lastIndex),
            contentVersion = contentVersion + 1,
            pendingTrashedIds = trashed,
        )

    companion object {
        fun open(initialItems: List<Photo>, startId: Long): ViewerState {
            if (initialItems.isEmpty()) return ViewerState(emptyList(), 0, restoreId = startId)
            val index = initialItems.indexOfFirst { it.id == startId }.coerceAtLeast(0)
            return ViewerState(initialItems, index)
        }
    }
}

internal data class BoxSize(val width: Float, val height: Float)

internal data class ZoomState(val scale: Float, val offsetX: Float, val offsetY: Float)

internal object PageZoom {
    const val DoubleTapScale = 2.5f
    const val MaximumScale = 6f

    fun fitted(photoWidth: Float, photoHeight: Float, screen: BoxSize): BoxSize {
        val factor = minOf(screen.width / photoWidth, screen.height / photoHeight)
        return BoxSize(photoWidth * factor, photoHeight * factor)
    }

    fun limit(scale: Float, fitted: BoxSize, screen: BoxSize): Pair<Float, Float> {
        val maxX = ((fitted.width * scale - screen.width) / 2f).coerceAtLeast(0f)
        val maxY = ((fitted.height * scale - screen.height) / 2f).coerceAtLeast(0f)
        return maxX to maxY
    }

    fun clamp(
        scale: Float,
        offsetX: Float,
        offsetY: Float,
        fitted: BoxSize,
        screen: BoxSize,
    ): ZoomState {
        val clampedScale = scale.coerceIn(1f, MaximumScale)
        val (maxX, maxY) = limit(clampedScale, fitted, screen)
        return ZoomState(
            scale = clampedScale,
            offsetX = offsetX.coerceIn(-maxX, maxX),
            offsetY = offsetY.coerceIn(-maxY, maxY),
        )
    }

    fun canPan(state: ZoomState, dx: Float, dy: Float, fitted: BoxSize, screen: BoxSize): Boolean {
        if (abs(dy) > abs(dx)) return state.scale > 1f
        val (maxX, _) = limit(state.scale, fitted, screen)
        return if (dx > 0f) state.offsetX < maxX else state.offsetX > -maxX
    }

    fun resize(
        current: ZoomState,
        oldFitted: BoxSize,
        newFitted: BoxSize,
        newScreen: BoxSize,
    ): ZoomState {
        if (current.scale <= 1f) {
            return ZoomState(scale = 1f, offsetX = 0f, offsetY = 0f)
        }
        val scaledX = current.offsetX * (newFitted.width / oldFitted.width)
        val scaledY = current.offsetY * (newFitted.height / oldFitted.height)
        return clamp(current.scale, scaledX, scaledY, newFitted, newScreen)
    }
}
