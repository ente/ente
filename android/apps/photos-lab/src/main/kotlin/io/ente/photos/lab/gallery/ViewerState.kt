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
    val index: Int,
    val isCleared: Boolean,
    val contentVersion: Int,
    private val anchor: Photo?,
    private val anchorId: Long?,
    private val anchorIndex: Int,
    private val pendingTrashedIds: Set<Long> = emptySet(),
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
        get() = if (isCleared) null else items.getOrNull(index)

    fun turn(newIndex: Int): Pair<ViewerState, Long?> {
        if (isCleared || newIndex == index || newIndex !in items.indices) {
            return this to null
        }
        val nextItem = items[newIndex]
        val next =
            copy(
                index = newIndex,
                contentVersion = contentVersion + 1,
                anchor = nextItem,
                anchorId = nextItem.id,
                anchorIndex = newIndex,
            )
        return next to nextItem.id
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
        if (visibleItems.isNullOrEmpty()) {
            val cleared =
                copy(
                    items = emptyList(),
                    index = -1,
                    isCleared = true,
                    contentVersion = contentVersion + 1,
                    pendingTrashedIds = remainingTrashed,
                )
            val outcome = if (isRefreshing) RefreshOutcome.None else RefreshOutcome.Leave
            return cleared to outcome
        }
        val place = anchorId?.let { id -> visibleItems.indexOfFirst { it.id == id } } ?: -1
        if (place >= 0) {
            val newCurrent = visibleItems[place]
            val changed = isCleared || anchor == null || hasContentChanged(anchor, newCurrent)
            val indexChanged = isCleared || place != index
            val nextVersion = if (changed) contentVersion + 1 else contentVersion
            val next =
                ViewerState(
                    items = visibleItems,
                    index = place,
                    isCleared = false,
                    contentVersion = nextVersion,
                    anchor = newCurrent,
                    anchorId = newCurrent.id,
                    anchorIndex = place,
                    pendingTrashedIds = remainingTrashed,
                )
            return next to RefreshOutcome.Stay(indexChanged = indexChanged)
        }
        if (isRefreshing && isCleared) {
            return copy(pendingTrashedIds = remainingTrashed) to RefreshOutcome.None
        }
        val nextIndex = anchorIndex.coerceIn(0, visibleItems.lastIndex)
        val nextItem = visibleItems[nextIndex]
        val next =
            ViewerState(
                items = visibleItems,
                index = nextIndex,
                isCleared = false,
                contentVersion = contentVersion + 1,
                anchor = nextItem,
                anchorId = nextItem.id,
                anchorIndex = nextIndex,
                pendingTrashedIds = remainingTrashed,
            )
        return next to RefreshOutcome.MoveOn(nextId = nextItem.id)
    }

    fun finishTrash(deletedId: Long): Pair<ViewerState, TrashOutcome> {
        if (isCleared) return this to TrashOutcome.Ignore
        val shown = current ?: return this to TrashOutcome.Ignore
        if (shown.id != deletedId) return this to TrashOutcome.Ignore
        val updatedTrashed = pendingTrashedIds + deletedId
        val remaining = items.filter { it.id != deletedId }
        if (remaining.isEmpty()) {
            val empty =
                ViewerState(
                    items = emptyList(),
                    index = -1,
                    isCleared = true,
                    contentVersion = contentVersion + 1,
                    anchor = null,
                    anchorId = null,
                    anchorIndex = 0,
                    pendingTrashedIds = updatedTrashed,
                )
            return empty to TrashOutcome.Leave
        }
        val nextIndex = index.coerceIn(0, remaining.lastIndex)
        val nextItem = remaining[nextIndex]
        val next =
            ViewerState(
                items = remaining,
                index = nextIndex,
                isCleared = false,
                contentVersion = contentVersion + 1,
                anchor = nextItem,
                anchorId = nextItem.id,
                anchorIndex = nextIndex,
                pendingTrashedIds = updatedTrashed,
            )
        return next to TrashOutcome.MoveOn(nextId = nextItem.id)
    }

    companion object {
        fun open(initialItems: List<Photo>, startId: Long): ViewerState {
            if (initialItems.isEmpty()) {
                return ViewerState(
                    items = emptyList(),
                    index = -1,
                    isCleared = true,
                    contentVersion = 0,
                    anchor = null,
                    anchorId = startId,
                    anchorIndex = 0,
                )
            }
            val found = initialItems.indexOfFirst { it.id == startId }
            val place = if (found >= 0) found else 0
            val item = initialItems[place]
            return ViewerState(
                items = initialItems,
                index = place,
                isCleared = false,
                contentVersion = 0,
                anchor = item,
                anchorId = item.id,
                anchorIndex = place,
            )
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
