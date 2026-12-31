package io.ente.photos.lab.gallery

import android.content.Context
import android.content.SharedPreferences
import android.provider.Settings
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.spring
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.ScrollableState
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculateCentroid
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.foundation.gestures.scrollable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.calculateEndPadding
import androidx.compose.foundation.layout.calculateStartPadding
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.wrapContentHeight
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.RectangleShape
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.ScrollAxisRange
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.scrollBy
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.verticalScrollAxisRange
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.zIndex
import io.ente.components.EnteSpacing
import io.ente.components.EnteTypography
import io.ente.components.LocalEntePalette
import java.time.LocalDate
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

private const val PrefsName = "gallery_preferences"
private const val KeyColumns = "grid_columns"
private const val KeyOriginal = "grid_original"
private const val KeyGrouping = "grid_grouping"

private val MosaicTileShape = RoundedCornerShape(8.dp)
private val SectionGap = 12.dp
private const val SettleStiffness = 438.6f

@Stable
internal class GallerySettings(private val preferences: SharedPreferences) {
    var style by mutableStateOf(loadStyle(preferences))
        private set

    var grouping by mutableStateOf(loadGrouping(preferences))
        private set

    fun updateStyle(next: GridStyle) {
        val normalized = GridStyle(GridStyle.normalizeColumns(next.columns), next.original)
        if (normalized == style) return
        style = normalized
        preferences
            .edit()
            .putInt(KeyColumns, normalized.columns)
            .putBoolean(KeyOriginal, normalized.original)
            .apply()
    }

    fun updateGrouping(next: TimelineGrouping) {
        if (next == grouping) return
        grouping = next
        preferences.edit().putString(KeyGrouping, next.name).apply()
    }

    companion object {
        private fun loadStyle(preferences: SharedPreferences): GridStyle {
            val cols =
                GridStyle.normalizeColumns(
                    preferences.getInt(KeyColumns, GridStyle.Default.columns)
                )
            val original = preferences.getBoolean(KeyOriginal, GridStyle.Default.original)
            return GridStyle(columns = cols, original = original)
        }

        private fun loadGrouping(preferences: SharedPreferences): TimelineGrouping {
            val saved = preferences.getString(KeyGrouping, null)
            return TimelineGrouping.entries.firstOrNull { it.name == saved }
                ?: TimelineGrouping.Month
        }
    }
}

@Composable
internal fun rememberGallerySettings(): GallerySettings {
    val context = LocalContext.current.applicationContext
    return remember(context) {
        GallerySettings(context.getSharedPreferences(PrefsName, Context.MODE_PRIVATE))
    }
}

internal class GhostTile(
    val photo: Photo,
    val left: Float,
    val relTop: Float,
    val width: Float,
    val height: Float,
    val tile: GlideTiles.Tile?,
)

@Stable
internal class ActiveMorph(
    val from: GalleryArrangement,
    val target: GalleryArrangement,
    val shift: Float,
    val fromCenterX: Float,
    val fromCenterY: Float,
    val toCenterX: Float,
    val toCenterY: Float,
    val goal: Float,
    val widthPx: Float,
    val ghostTiles: List<GhostTile>,
    val ghostTop: Float,
    val ghostHeight: Float,
    val ghostRadiusPx: Float,
    initialProgress: Float = 0f,
) {
    val oldAboveCells: Boolean = goal <= 1f

    var progress by mutableFloatStateOf(initialProgress)

    fun blend(): ZoomMorph.Blend = ZoomMorph.blend(goal, progress)

    fun leavingTransform(): MorphTransform =
        ZoomMorph.leavingTransform(
            fromX = fromCenterX,
            fromY = fromCenterY,
            toX = toCenterX,
            toY = toCenterY,
            shift = shift,
            goal = goal,
            width = widthPx,
            progress = progress,
        )

    fun arrivingTransform(): MorphTransform =
        ZoomMorph.arrivingTransform(
            fromX = fromCenterX,
            fromY = fromCenterY,
            toX = toCenterX,
            toY = toCenterY,
            shift = shift,
            goal = goal,
            width = widthPx,
            progress = progress,
        )

    fun titleMiddle(section: Int): Float {
        val early = progress < 0.5f
        val arr = if (early) from else target
        val middle = arr.titleMiddle(section)
        val transform = if (early) leavingTransform() else arrivingTransform()
        return middle * transform.scale + transform.ty
    }

    fun titleAlpha(): Float = (abs(progress - 0.5f) * 3.2f - 0.6f).coerceIn(0f, 1f)
}

@Stable
internal class PhotoGridState(
    viewing: MutableState<Long?>,
    savedAnchorPhoto: MutableState<Long?>,
    savedAnchorOffset: MutableState<Float>,
) {
    var viewing by viewing

    var tileSide = 0

    var scrollOffset by mutableFloatStateOf(0f)
        private set

    var maxScroll by mutableFloatStateOf(0f)
        private set

    var morph by mutableStateOf<ActiveMorph?>(null)
        private set

    var strain by mutableFloatStateOf(1f)
        internal set

    var padStartPx by mutableFloatStateOf(0f)
        internal set

    var padTopPx by mutableFloatStateOf(0f)
        internal set

    var padBottomPx by mutableFloatStateOf(0f)
        internal set

    var viewportHeightPx by mutableFloatStateOf(0f)
        internal set

    var viewportWidthPx by mutableFloatStateOf(0f)
        internal set

    var arrangement by mutableStateOf<GalleryArrangement?>(null)
        internal set

    internal var currentTimeline: Timeline? = null
    private var bufferPx = 0f
    internal val activeTiles = HashMap<Long, GlideTiles.Tile>()
    internal var pendingStyleChange by mutableStateOf<GridStyle?>(null)
    internal var settlingJob: Job? = null
    internal var settlingToCommit = false

    private var savedAnchorPhoto by savedAnchorPhoto
    private var savedAnchorOffset by savedAnchorOffset
    private var lastWidthPx = 0f
    private var lastGrouping: TimelineGrouping? = null
    private var lastStyle: GridStyle? = null

    val isMorphing: Boolean
        get() = morph != null

    val scrollableState = ScrollableState { delta ->
        if (isMorphing) return@ScrollableState 0f
        val previous = scrollOffset
        val next = (previous + delta).coerceIn(0f, maxScroll)
        scrollOffset = next
        next - previous
    }

    val isScrollInProgress: Boolean
        get() = scrollableState.isScrollInProgress || scrubFraction != null

    var scrubFraction by mutableStateOf<Float?>(null)

    fun scrollTo(offset: Float) {
        scrollOffset = offset.coerceIn(0f, maxScroll)
    }

    fun updateLayoutMetrics(
        timeline: Timeline,
        newArrangement: GalleryArrangement,
        grouping: TimelineGrouping,
        padStart: Float,
        padTop: Float,
        padBottom: Float,
        viewportWidth: Float,
        viewportHeight: Float,
        buffer: Float,
        onCommitStyle: (GridStyle) -> Unit,
    ) {
        val oldArrangement = arrangement
        val oldTimeline = currentTimeline
        val widthChanged = lastWidthPx > 0f && abs(lastWidthPx - newArrangement.widthPx) > 0.5f
        val groupingChanged = lastGrouping != null && lastGrouping != grouping
        val styleChanged = lastStyle != null && lastStyle != newArrangement.style

        if ((widthChanged || groupingChanged || oldTimeline !== timeline) && isMorphing) {
            settleImmediately(
                commit = if (widthChanged) settlingToCommit else false,
                onCommitStyle = onCommitStyle,
            )
        }

        if (
            savedAnchorPhoto == null &&
                oldArrangement != null &&
                oldTimeline != null &&
                (oldTimeline !== timeline ||
                    widthChanged ||
                    groupingChanged ||
                    (styleChanged && !isMorphing)) &&
                scrollOffset > 1f
        ) {
            captureTopAnchor(oldTimeline, oldArrangement)
        }

        padStartPx = padStart
        padTopPx = padTop
        padBottomPx = padBottom
        viewportWidthPx = viewportWidth
        viewportHeightPx = viewportHeight
        bufferPx = buffer
        currentTimeline = timeline
        arrangement = newArrangement
        lastWidthPx = newArrangement.widthPx
        lastGrouping = grouping
        lastStyle = newArrangement.style
        tileSide = newArrangement.tileRequestSide
        maxScroll = (padTop + newArrangement.height + padBottom - viewportHeight).coerceAtLeast(0f)

        val anchorId = savedAnchorPhoto
        if (anchorId != null) {
            val idx = timeline.indexOf(anchorId)
            if (idx >= 0) {
                val rect = newArrangement.tileRect(idx)
                scrollOffset = (rect.top - savedAnchorOffset).coerceIn(0f, maxScroll)
                savedAnchorPhoto = null
                savedAnchorOffset = 0f
            } else {
                savedAnchorPhoto = null
                scrollOffset = scrollOffset.coerceIn(0f, maxScroll)
            }
        } else {
            scrollOffset = scrollOffset.coerceIn(0f, maxScroll)
        }
        if (oldTimeline !== timeline) viewing?.let(::reveal)
    }

    fun boundsOf(id: Long): Rect? {
        val timeline = currentTimeline ?: return null
        val arr = arrangement ?: return null
        val index = timeline.indexOf(id)
        if (index < 0) return null
        val rect = arr.tileRect(index)
        return Rect(
            left = padStartPx + rect.left,
            top = padTopPx + rect.top - scrollOffset,
            right = padStartPx + rect.right,
            bottom = padTopPx + rect.bottom - scrollOffset,
        )
    }

    fun reveal(id: Long) {
        val timeline = currentTimeline ?: return
        val arr = arrangement ?: return
        val index = timeline.indexOf(id)
        if (index < 0) return
        val rect = arr.tileRect(index)
        val screenTop = padTopPx + rect.top - scrollOffset
        val screenBottom = padTopPx + rect.bottom - scrollOffset
        val visibleTop = padTopPx + arr.titleHeightPx
        val visibleBottom = viewportHeightPx - padBottomPx
        val isInView = screenTop >= visibleTop && screenBottom <= visibleBottom
        if (!isInView) {
            val target = rect.top - ((visibleBottom - visibleTop) / 3f).coerceAtLeast(0f)
            scrollTo(target)
        }
    }

    fun canRestore(timeline: Timeline): Boolean =
        savedAnchorPhoto?.let { timeline.indexOf(it) >= 0 } != false

    fun captureAnchorForChange() {
        val timeline = currentTimeline ?: return
        val arr = arrangement ?: return
        if (scrollOffset <= 1f) {
            savedAnchorPhoto = null
            savedAnchorOffset = 0f
            return
        }
        captureTopAnchor(timeline, arr)
    }

    private fun captureTopAnchor(timeline: Timeline, arr: GalleryArrangement) {
        val visible = ArrayList<Int>(32)
        val viewTop = scrollOffset
        val viewBottom = scrollOffset + (viewportHeightPx - padTopPx).coerceAtLeast(1f)
        arr.collectVisiblePhotos(viewTop, viewBottom, visible)
        val topIndex =
            visible.firstOrNull { arr.tileRect(it).bottom > viewTop + 1f } ?: visible.firstOrNull()
        if (topIndex != null && topIndex in timeline.photos.indices) {
            val rect = arr.tileRect(topIndex)
            savedAnchorPhoto = timeline.photos[topIndex].id
            savedAnchorOffset = rect.top - scrollOffset
        }
    }

    fun detach(onCommitStyle: (GridStyle) -> Unit = {}) {
        settleImmediately(commit = settlingToCommit, onCommitStyle = onCommitStyle)
        captureAnchorForChange()
        scrubFraction = null
    }

    fun requestStyleChange(target: GridStyle) {
        pendingStyleChange = target
    }

    internal fun beginMorph(
        timeline: Timeline,
        target: GalleryArrangement,
        anchorIndex: Int,
        canDisplay: (Photo) -> Boolean,
    ): Boolean {
        val from = arrangement ?: return false
        if (currentTimeline !== timeline || anchorIndex !in timeline.photos.indices) return false
        val fromRect = from.tileRect(anchorIndex)
        val toRect = target.tileRect(anchorIndex)
        val targetMax =
            (padTopPx + target.height + padBottomPx - viewportHeightPx).coerceAtLeast(0f)
        val landing =
            if (scrollOffset <= 0f) 0f
            else (scrollOffset + toRect.center.y - fromRect.center.y).coerceIn(0f, targetMax)
        val shift = landing - scrollOffset

        val goal = from.effectiveColumns.toFloat() / target.effectiveColumns.toFloat()
        val ghostBuffer = if (goal < 1f) bufferPx else 0f
        val viewTop = (scrollOffset - padTopPx - ghostBuffer).coerceAtLeast(0f)
        val viewBottom =
            (scrollOffset + viewportHeightPx - padTopPx + ghostBuffer).coerceAtMost(from.height)
        val visibleIndices = ArrayList<Int>(64)
        from.collectVisiblePhotos(viewTop, viewBottom, visibleIndices)

        var minTop = viewTop
        var maxBottom = viewBottom
        for (idx in visibleIndices) {
            val r = from.tileRect(idx)
            if (r.top < minTop) minTop = r.top
            if (r.bottom > maxBottom) maxBottom = r.bottom
        }
        val ghostTop = minTop.coerceAtLeast(0f)
        val ghostHeight = (maxBottom - ghostTop).coerceAtLeast(1f)
        val ghosts = ArrayList<GhostTile>(visibleIndices.size)
        for (idx in visibleIndices) {
            val photo = timeline.photos[idx]
            if (!canDisplay(photo)) continue
            val r = from.tileRect(idx)
            val holder = activeTiles[photo.id]?.also { it.pin() }
            ghosts.add(
                GhostTile(
                    photo = photo,
                    left = r.left,
                    relTop = r.top - ghostTop,
                    width = r.width,
                    height = r.height,
                    tile = holder,
                )
            )
        }

        morph =
            ActiveMorph(
                from = from,
                target = target,
                shift = shift,
                fromCenterX = fromRect.center.x,
                fromCenterY = fromRect.center.y,
                toCenterX = toRect.center.x,
                toCenterY = toRect.center.y,
                goal = goal,
                widthPx = from.widthPx,
                ghostTiles = ghosts,
                ghostTop = ghostTop,
                ghostHeight = ghostHeight,
                ghostRadiusPx = from.radiusPx,
                initialProgress = 0f,
            )
        strain = 1f
        return true
    }

    internal fun finishMorph(commit: Boolean, onCommitStyle: (GridStyle) -> Unit = {}) {
        settlingJob?.cancel()
        settlingJob = null
        settlingToCommit = false
        val active = morph ?: return
        morph = null
        strain = 1f
        for (ghost in active.ghostTiles) {
            ghost.tile?.unpin()
        }
        if (commit) {
            val targetMax =
                (padTopPx + active.target.height + padBottomPx - viewportHeightPx).coerceAtLeast(0f)
            arrangement = active.target
            maxScroll = targetMax
            scrollOffset = (scrollOffset + active.shift).coerceIn(0f, targetMax)
            lastStyle = active.target.style
            tileSide = active.target.tileRequestSide
            onCommitStyle(active.target.style)
        }
    }

    internal fun settleImmediately(
        commit: Boolean = settlingToCommit,
        onCommitStyle: (GridStyle) -> Unit = {},
    ) {
        settlingJob?.cancel()
        settlingJob = null
        if (morph != null) {
            finishMorph(commit, onCommitStyle)
        }
        strain = 1f
    }

    internal fun animateSettle(
        scope: CoroutineScope,
        commit: Boolean,
        velocity: Float,
        onCommitStyle: (GridStyle) -> Unit,
    ) {
        settlingJob?.cancel()
        val active = morph ?: return
        settlingToCommit = commit
        val targetValue = if (commit) 1f else 0f
        settlingJob = scope.launch {
            val anim = Animatable(active.progress)
            anim.animateTo(
                targetValue = targetValue,
                animationSpec =
                    spring(
                        dampingRatio = Spring.DampingRatioNoBouncy,
                        stiffness = SettleStiffness,
                    ),
                initialVelocity = velocity,
            ) {
                active.progress = value
            }
            finishMorph(commit, onCommitStyle)
        }
    }
}

@Composable
internal fun rememberPhotoGridState(): PhotoGridState {
    val viewing = rememberSaveable { mutableStateOf<Long?>(null) }
    val savedAnchorPhoto = rememberSaveable { mutableStateOf<Long?>(null) }
    val savedAnchorOffset = rememberSaveable { mutableFloatStateOf(0f) }
    return remember { PhotoGridState(viewing, savedAnchorPhoto, savedAnchorOffset) }
}

private fun buildArrangement(
    timeline: Timeline,
    grouping: TimelineGrouping,
    style: GridStyle,
    contentWidthPx: Float,
    viewportHeightPx: Float,
    density: Density,
): GalleryArrangement {
    val widthDp = with(density) { contentWidthPx.toDp().value }
    val heightDp = with(density) { viewportHeightPx.toDp().value }
    val effectiveCols = style.effectiveColumns(widthDp, heightDp)
    val gapPx = with(density) { style.gapDp.dp.toPx() }
    val marginPx = with(density) { style.marginDp.dp.toPx() }
    val radiusPx = with(density) { style.radiusDp.dp.toPx() }
    val titleHeightPx = with(density) { (20.sp.toPx() + 24.dp.toPx()).roundToInt().toFloat() }
    val sectionGapPx = with(density) { SectionGap.toPx() }
    return GalleryArrangement(
        sectionIndex = timeline.sections(grouping),
        ratios = timeline.ratios,
        style = style,
        effectiveColumns = effectiveCols,
        widthPx = contentWidthPx,
        gapPx = gapPx,
        marginPx = marginPx,
        radiusPx = radiusPx,
        titleHeightPx = titleHeightPx,
        sectionGapPx = sectionGapPx,
    )
}

private data class VisibleSnapshot(
    val sections: IntRange,
    val photos: List<Int>,
)

@Composable
internal fun PhotoGrid(
    gallery: LocalGalleryModel,
    timeline: Timeline,
    state: PhotoGridState,
    settings: GallerySettings,
    padding: PaddingValues,
    pinnedTop: () -> Float,
) {
    if (gallery.refreshing && !state.canRestore(timeline)) return
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val density = LocalDensity.current
        val direction = LocalLayoutDirection.current
        val context = LocalContext.current
        val scope = rememberCoroutineScope()
        val haptics = LocalHapticFeedback.current

        val padStartPx = with(density) { padding.calculateStartPadding(direction).toPx() }
        val padEndPx = with(density) { padding.calculateEndPadding(direction).toPx() }
        val padTopPx = with(density) { padding.calculateTopPadding().toPx() }
        val padBottomPx =
            with(density) { (padding.calculateBottomPadding() + EnteSpacing.lg).toPx() }
        val viewportWidthPx = constraints.maxWidth.toFloat()
        val viewportHeightPx = constraints.maxHeight.toFloat()
        val contentWidthPx = (viewportWidthPx - padStartPx - padEndPx).coerceAtLeast(1f)

        val bufferPx = with(density) { 120.dp.toPx() }
        val style = settings.style
        val grouping = settings.grouping

        val arrangementCache =
            remember(timeline, grouping, contentWidthPx, viewportHeightPx, density) {
                HashMap<GridStyle, GalleryArrangement>(4)
            }
        val targetBuilder =
            remember(
                arrangementCache,
                timeline,
                grouping,
                contentWidthPx,
                viewportHeightPx,
                density,
            ) {
                { targetStyle: GridStyle ->
                    arrangementCache.getOrPut(targetStyle) {
                        buildArrangement(
                            timeline = timeline,
                            grouping = grouping,
                            style = targetStyle,
                            contentWidthPx = contentWidthPx,
                            viewportHeightPx = viewportHeightPx,
                            density = density,
                        )
                    }
                }
            }
        val arrangement = remember(targetBuilder, style) { targetBuilder(style) }

        SideEffect {
            state.updateLayoutMetrics(
                timeline = timeline,
                newArrangement = arrangement,
                grouping = grouping,
                padStart = padStartPx,
                padTop = padTopPx,
                padBottom = padBottomPx,
                viewportWidth = viewportWidthPx,
                viewportHeight = viewportHeightPx,
                buffer = bufferPx,
                onCommitStyle = settings::updateStyle,
            )
        }

        val pendingTarget = state.pendingStyleChange
        LaunchedEffect(pendingTarget, timeline, grouping, arrangement) {
            val targetStyle = pendingTarget ?: return@LaunchedEffect
            state.pendingStyleChange = null
            if (targetStyle == settings.style || timeline.photos.isEmpty()) return@LaunchedEffect
            state.settleImmediately(onCommitStyle = settings::updateStyle)
            val reducedMotion =
                Settings.Global.getFloat(
                    context.contentResolver,
                    Settings.Global.ANIMATOR_DURATION_SCALE,
                    1f,
                ) == 0f
            if (reducedMotion) {
                state.captureAnchorForChange()
                settings.updateStyle(targetStyle)
                return@LaunchedEffect
            }
            val midY = state.scrollOffset + (viewportHeightPx - padTopPx - padBottomPx) * 0.5f
            val viewTop = (state.scrollOffset - padTopPx).coerceAtLeast(0f)
            val viewBottom = state.scrollOffset + viewportHeightPx - padTopPx
            val anchor =
                arrangement.photoAt(contentWidthPx * 0.5f, midY)
                    ?: arrangement.nearestPhoto(contentWidthPx * 0.5f, midY, viewTop, viewBottom)
                    ?: 0
            val targetArr = targetBuilder(targetStyle)
            if (state.beginMorph(timeline, targetArr, anchor, gallery::canDisplayThumbnail)) {
                state.animateSettle(
                    scope,
                    commit = true,
                    velocity = 0f,
                    onCommitStyle = settings::updateStyle,
                )
            } else {
                state.captureAnchorForChange()
                settings.updateStyle(targetStyle)
            }
        }

        DisposableEffect(state, settings) {
            onDispose { state.detach(onCommitStyle = settings::updateStyle) }
        }
        DisposableEffect(gallery) { onDispose { gallery.stopPreloading() } }

        val gridMorph = state.morph?.takeIf { it.from === arrangement }
        val visibleSnapshot by
            remember(arrangement, state, viewportHeightPx, padTopPx, bufferPx, gridMorph) {
                derivedStateOf {
                    val m = gridMorph
                    val scroll = state.scrollOffset
                    val shown = m?.target ?: arrangement
                    val topY: Float
                    val bottomY: Float
                    if (m != null) {
                        val t = m.arrivingTransform()
                        val invScale = 1f / t.scale.coerceAtLeast(0.05f)
                        topY = (scroll - padTopPx - bufferPx - t.ty) * invScale
                        bottomY =
                            (scroll - padTopPx + viewportHeightPx + bufferPx - t.ty) * invScale
                    } else {
                        topY = scroll - padTopPx - bufferPx
                        bottomY = scroll - padTopPx + viewportHeightPx + bufferPx
                    }
                    val photos = ArrayList<Int>(64)
                    shown.collectVisiblePhotos(topY, bottomY, photos)
                    val sections =
                        if (m != null) {
                            val early = m.progress < 0.5f
                            val headerArr = if (early) m.from else m.target
                            val ht = if (early) m.leavingTransform() else m.arrivingTransform()
                            val inv = 1f / ht.scale.coerceAtLeast(0.05f)
                            val hTop = (scroll - padTopPx - bufferPx - ht.ty) * inv
                            val hBottom =
                                (scroll - padTopPx + viewportHeightPx + bufferPx - ht.ty) * inv
                            headerArr.visibleSections(hTop, hBottom)
                        } else {
                            shown.visibleSections(topY, bottomY)
                        }
                    VisibleSnapshot(sections, photos)
                }
            }

        LaunchedEffect(gallery, timeline, state, arrangement) {
            var previousScroll = state.scrollOffset
            var lastDirection = 0
            var lastFirstPhoto = -1
            var lastLastPhoto = -1
            var lastPlannedDirection = Int.MIN_VALUE
            snapshotFlow {
                if (state.isMorphing) return@snapshotFlow null
                val photos = visibleSnapshot.photos
                val first = photos.firstOrNull() ?: -1
                val last = photos.lastOrNull() ?: -1
                Triple(state.scrollOffset, first, last)
            }
                .collect { sample ->
                    if (sample == null) return@collect
                    val (scroll, first, last) = sample
                    if (first < 0 || last < 0) return@collect
                    val dir =
                        when {
                            scroll > previousScroll + 0.5f -> 1
                            scroll < previousScroll - 0.5f -> -1
                            else -> 0
                        }
                    if (dir != 0) lastDirection = dir
                    previousScroll = scroll
                    if (
                        first != lastFirstPhoto ||
                            last != lastLastPhoto ||
                            lastDirection != lastPlannedDirection
                    ) {
                        lastFirstPhoto = first
                        lastLastPhoto = last
                        lastPlannedDirection = lastDirection
                        val indices =
                            LookAhead.plan(
                                visibleFirst = first,
                                visibleLast = last,
                                total = timeline.photos.size,
                                direction = lastDirection,
                            )
                        gallery.preload(indices.map { timeline.photos[it] })
                    }
                }
        }

        val painters = rememberTilePainters()
        val activeArrangement = gridMorph?.target ?: arrangement
        val activeTileShape =
            if (activeArrangement.style.isMosaic) MosaicTileShape else RectangleShape
        val activeCompact = activeArrangement.style.columns == 5
        val activeHideBadges = activeArrangement.style.columns >= 8
        val allowSharp = !state.isMorphing && !state.isScrollInProgress
        val titleHeightDp = with(density) { activeArrangement.titleHeightPx.toDp() }

        val pinchModifier =
            Modifier.pinchToMorph(
                state = state,
                timeline = timeline,
                settings = settings,
                targetBuilder = targetBuilder,
                canDisplay = gallery::canDisplayThumbnail,
                onHaptic = { haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove) },
                scope = scope,
            )

        Box(
            Modifier.fillMaxSize()
                .clipToBounds()
                .then(pinchModifier)
                .scrollable(
                    state = state.scrollableState,
                    orientation = Orientation.Vertical,
                    reverseDirection = true,
                    enabled = !state.isMorphing,
                )
                .semantics {
                    verticalScrollAxisRange =
                        ScrollAxisRange(
                            value = { state.scrollOffset },
                            maxValue = { state.maxScroll },
                            reverseScrolling = false,
                        )
                    scrollBy { _, y ->
                        if (state.isMorphing) false
                        else {
                            state.scrollTo(state.scrollOffset + y)
                            true
                        }
                    }
                }
                .graphicsLayer {
                    val s = state.strain
                    if (s != 1f) {
                        scaleX = s
                        scaleY = s
                    }
                }
        ) {
            val activeMorph = gridMorph
            if (activeMorph != null) {
                MorphGhostLayer(
                    gallery = gallery,
                    morph = activeMorph,
                    state = state,
                    contentWidthPx = contentWidthPx,
                    padStartPx = padStartPx,
                    padTopPx = padTopPx,
                    modifier = Modifier.zIndex(if (activeMorph.oldAboveCells) 1f else -1f),
                )
            }

            val visiblePhotos = visibleSnapshot.photos
            val visibleSections = visibleSnapshot.sections
            val sectionCount =
                if (visibleSections.isEmpty()) 0
                else visibleSections.last - visibleSections.first + 1

            Layout(
                modifier =
                    Modifier.fillMaxSize().graphicsLayer {
                        val m = gridMorph ?: return@graphicsLayer
                        val t = m.arrivingTransform()
                        val base = state.scrollOffset + m.shift
                        transformOrigin = TransformOrigin(0f, 0f)
                        scaleX = t.scale
                        scaleY = t.scale
                        translationX = t.tx + padStartPx
                        translationY = padTopPx + base * t.scale + t.ty - state.scrollOffset
                        compositingStrategy = CompositingStrategy.ModulateAlpha
                        alpha = m.blend().cellAlpha
                    },
                content = {
                    for (photoIndex in visiblePhotos) {
                        val photo = timeline.photos[photoIndex]
                        val side = activeArrangement.tileRequestSide(photoIndex)
                        key(photo.id) {
                            PhotoTile(
                                gallery = gallery,
                                photo = photo,
                                side = side,
                                compact = activeCompact,
                                shape = activeTileShape,
                                painters = painters,
                                isLifted = { state.viewing == photo.id },
                                hideBadges = activeHideBadges,
                                allowSharp = allowSharp,
                                tileRegistry = state.activeTiles,
                            ) {
                                state.settleImmediately(onCommitStyle = settings::updateStyle)
                                state.tileSide = side
                                state.viewing = photo.id
                            }
                        }
                    }
                },
            ) { measurables, constraints ->
                val photoCount = visiblePhotos.size
                val tilePlaceables =
                    Array(photoCount) { i ->
                        val rect = activeArrangement.tileRect(visiblePhotos[i])
                        val w = rect.width.roundToInt().coerceAtLeast(1)
                        val h = rect.height.roundToInt().coerceAtLeast(1)
                        measurables[i].measure(Constraints.fixed(w, h))
                    }
                layout(constraints.maxWidth, constraints.maxHeight) {
                    val baseX = if (activeMorph == null) padStartPx else 0f
                    val baseY =
                        if (activeMorph == null) padTopPx - state.scrollOffset
                        else -state.scrollOffset - activeMorph.shift
                    for (i in 0 until photoCount) {
                        val rect = activeArrangement.tileRect(visiblePhotos[i])
                        tilePlaceables[i].place(
                            (baseX + rect.left).roundToInt(),
                            (baseY + rect.top).roundToInt(),
                        )
                    }
                }
            }

            Layout(
                modifier = Modifier.fillMaxSize().zIndex(1.5f),
                content = {
                    if (!visibleSections.isEmpty()) {
                        for (s in visibleSections) {
                            val section = activeArrangement.sections[s]
                            key(section.key) {
                                SectionTitle(
                                    date = section.date,
                                    grouping = grouping,
                                    today = gallery.today,
                                    height = titleHeightDp,
                                    modifier = Modifier.semantics { heading() },
                                )
                            }
                        }
                    }
                },
            ) { measurables, constraints ->
                val headerWidth = contentWidthPx.roundToInt().coerceAtLeast(1)
                val headerHeight = activeArrangement.titleHeightPx.roundToInt().coerceAtLeast(1)
                val headerPlaceables =
                    Array(sectionCount) { i ->
                        measurables[i].measure(Constraints.fixed(headerWidth, headerHeight))
                    }
                layout(constraints.maxWidth, constraints.maxHeight) {
                    if (sectionCount > 0) {
                        val firstSection = visibleSections.first
                        val m = activeMorph
                        if (m != null) {
                            val x = padStartPx.roundToInt()
                            val halfHeight = headerHeight * 0.5f
                            for (i in 0 until sectionCount) {
                                val secIdx = firstSection + i
                                headerPlaceables[i].placeWithLayer(x, 0) {
                                    translationY =
                                        padTopPx + m.titleMiddle(secIdx) -
                                            halfHeight -
                                            state.scrollOffset
                                    alpha = m.titleAlpha()
                                }
                            }
                        } else {
                            val baseX = padStartPx.roundToInt()
                            val baseY = padTopPx - state.scrollOffset
                            for (i in 0 until sectionCount) {
                                val secIdx = firstSection + i
                                headerPlaceables[i].place(
                                    baseX,
                                    (baseY + activeArrangement.sectionTops[secIdx]).roundToInt(),
                                )
                            }
                        }
                    }
                }
            }

            PinnedSectionHeader(
                state = state,
                arrangement = arrangement,
                grouping = grouping,
                today = gallery.today,
                top = pinnedTop,
                padStart = padding.calculateStartPadding(direction),
                padEnd = padding.calculateEndPadding(direction),
                modifier = Modifier.zIndex(2f),
            )
            this@BoxWithConstraints.FastScroller(
                state = state,
                arrangement = arrangement,
                grouping = grouping,
                top = pinnedTop,
                bottomInsetPx = padBottomPx,
                modifier = Modifier.zIndex(3f),
            )
        }
    }
}

@Composable
private fun MorphGhostLayer(
    gallery: LocalGalleryModel,
    morph: ActiveMorph,
    state: PhotoGridState,
    contentWidthPx: Float,
    padStartPx: Float,
    padTopPx: Float,
    modifier: Modifier = Modifier,
) {
    val density = LocalDensity.current
    val background = LocalEntePalette.current.background
    val placeholder = MaterialTheme.colorScheme.surfaceContainerHighest
    val clipPath = remember { Path() }
    val widthDp = with(density) { contentWidthPx.toDp() }
    val heightDp = with(density) { morph.ghostHeight.toDp() }

    Box(
        modifier
            .wrapContentHeight(align = Alignment.Top, unbounded = true)
            .size(width = widthDp, height = heightDp)
            .graphicsLayer {
                val t = morph.leavingTransform()
                val b = morph.blend()
                scaleX = t.scale
                scaleY = t.scale
                transformOrigin = TransformOrigin(0f, 0f)
                translationX = padStartPx + t.tx
                translationY = padTopPx + morph.ghostTop * t.scale + t.ty - state.scrollOffset
                alpha = b.ghostAlpha
                compositingStrategy =
                    if (b.ghostAlpha < 0.999f) CompositingStrategy.Offscreen
                    else CompositingStrategy.Auto
            }
            .drawBehind {
                drawRect(color = background)
                val radius = morph.ghostRadiusPx
                val corner = CornerRadius(radius, radius)
                for (tile in morph.ghostTiles) {
                    if (state.viewing == tile.photo.id) continue
                    if (!gallery.canDisplayThumbnail(tile.photo)) continue
                    val bmp = tile.tile?.image ?: state.activeTiles[tile.photo.id]?.image
                    if (radius > 0f) {
                        clipPath.reset()
                        clipPath.addRoundRect(
                            RoundRect(
                                left = tile.left,
                                top = tile.relTop,
                                right = tile.left + tile.width,
                                bottom = tile.relTop + tile.height,
                                cornerRadius = corner,
                            )
                        )
                        clipPath(clipPath) {
                            if (bmp == null) {
                                drawRect(
                                    color = placeholder,
                                    topLeft = Offset(tile.left, tile.relTop),
                                    size = Size(tile.width, tile.height),
                                )
                            } else {
                                drawCropped(
                                    image = bmp,
                                    alpha = 1f,
                                    dstOffset =
                                        IntOffset(tile.left.roundToInt(), tile.relTop.roundToInt()),
                                    dstWidth = tile.width,
                                    dstHeight = tile.height,
                                )
                            }
                        }
                    } else {
                        if (bmp == null) {
                            drawRect(
                                color = placeholder,
                                topLeft = Offset(tile.left, tile.relTop),
                                size = Size(tile.width, tile.height),
                            )
                        } else {
                            drawCropped(
                                image = bmp,
                                alpha = 1f,
                                dstOffset =
                                    IntOffset(tile.left.roundToInt(), tile.relTop.roundToInt()),
                                dstWidth = tile.width,
                                dstHeight = tile.height,
                            )
                        }
                    }
                }
            }
    )
}

@Composable
private fun SectionTitle(
    date: LocalDate,
    grouping: TimelineGrouping,
    today: LocalDate,
    height: Dp,
    modifier: Modifier = Modifier,
) {
    Box(
        modifier.fillMaxWidth().height(height).padding(horizontal = EnteSpacing.lg),
        contentAlignment = Alignment.CenterStart,
    ) {
        Text(
            remember(date, grouping, today) { sectionLabel(date, grouping, today) },
            style = EnteTypography.bodyBold,
            color = LocalEntePalette.current.text,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

@Composable
private fun PinnedSectionHeader(
    state: PhotoGridState,
    arrangement: GalleryArrangement,
    grouping: TimelineGrouping,
    today: LocalDate,
    top: () -> Float,
    padStart: Dp,
    padEnd: Dp,
    modifier: Modifier = Modifier,
) {
    if (arrangement.sections.isEmpty()) return
    val currentDate by
        remember(arrangement, state) {
            derivedStateOf {
                val m = state.morph
                val dockContentY = state.scrollOffset + top() - state.padTopPx
                if (m != null) {
                    val early = m.progress < 0.5f
                    val arr = if (early) m.from else m.target
                    val sections = arr.sections
                    var docked = 0
                    for (s in sections.indices) {
                        if (m.titleMiddle(s) - arr.titleHeightPx * 0.5f <= dockContentY) {
                            docked = s
                        } else {
                            break
                        }
                    }
                    sections[docked].date
                } else {
                    val idx = arrangement.sectionAtY(dockContentY)
                    arrangement.sections[idx].date
                }
            }
        }
    Box(
        modifier
            .fillMaxWidth()
            .graphicsLayer {
                val dockContentY = state.scrollOffset + top() - state.padTopPx
                val m = state.morph
                if (m != null) {
                    val early = m.progress < 0.5f
                    val arr = if (early) m.from else m.target
                    val sections = arr.sections
                    val half = arr.titleHeightPx * 0.5f
                    var nextTop = Float.POSITIVE_INFINITY
                    for (s in sections.indices) {
                        val tTop = m.titleMiddle(s) - half
                        if (tTop > dockContentY) {
                            nextTop = tTop
                            break
                        }
                    }
                    val room =
                        if (nextTop.isFinite()) nextTop - dockContentY - arr.titleHeightPx else 0f
                    translationY = top() + min(0f, room)
                    alpha = m.titleAlpha()
                } else {
                    val current = arrangement.sectionAtY(dockContentY)
                    val next = current + 1
                    val room =
                        if (next < arrangement.sections.size) {
                            arrangement.sectionTops[next] - dockContentY - arrangement.titleHeightPx
                        } else {
                            0f
                        }
                    translationY = top() + min(0f, room)
                    alpha = 1f
                }
            }
            .background(LocalEntePalette.current.background)
            .clearAndSetSemantics {}
    ) {
        SectionTitle(
            date = currentDate,
            grouping = grouping,
            today = today,
            height = with(LocalDensity.current) { arrangement.titleHeightPx.toDp() },
            modifier = Modifier.padding(start = padStart, end = padEnd),
        )
    }
}

@Composable
private fun Modifier.pinchToMorph(
    state: PhotoGridState,
    timeline: Timeline,
    settings: GallerySettings,
    targetBuilder: (GridStyle) -> GalleryArrangement,
    canDisplay: (Photo) -> Boolean,
    onHaptic: () -> Unit,
    scope: CoroutineScope,
): Modifier {
    val latestTimeline by rememberUpdatedState(timeline)
    val latestTargetBuilder by rememberUpdatedState(targetBuilder)
    val latestCanDisplay by rememberUpdatedState(canDisplay)
    val latestOnHaptic by rememberUpdatedState(onHaptic)

    return pointerInput(state, settings) {
        var strainJob: Job? = null
        awaitEachGesture {
            awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial)
            var isPinching = false
            var settled = false
            var accumulatedScale = 1f
            var prevScale = 1f
            var prevTimeMs = 0L
            var scaleVelocity = 0f

            fun finishPinchGesture() {
                if (settled) return
                settled = true
                if (state.strain != 1f) {
                    val fromStrain = state.strain
                    strainJob?.cancel()
                    strainJob = scope.launch {
                        val anim = Animatable(fromStrain)
                        anim.animateTo(
                            1f,
                            spring(
                                dampingRatio = Spring.DampingRatioNoBouncy,
                                stiffness = SettleStiffness,
                            ),
                        ) {
                            state.strain = value
                        }
                    }
                }
                val active = state.morph ?: return
                val progressVel =
                    ZoomMorph.progressVelocity(scaleVelocity, accumulatedScale, active.goal)
                val commit = ZoomMorph.shouldCommit(active.progress, progressVel)
                if (commit) latestOnHaptic()
                state.animateSettle(
                    scope = scope,
                    commit = commit,
                    velocity = progressVel,
                    onCommitStyle = settings::updateStyle,
                )
            }

            do {
                val event = awaitPointerEvent(PointerEventPass.Initial)
                val pressedCount = event.changes.count { it.pressed }
                if (pressedCount >= 2 && !settled) {
                    if (!isPinching) {
                        isPinching = true
                        strainJob?.cancel()
                        state.settlingJob?.cancel()
                        state.settlingJob = null
                        if (state.isMorphing) {
                            val active = state.morph
                            val commitExisting = active != null && active.progress > 0.5f
                            state.finishMorph(commitExisting, settings::updateStyle)
                        }
                        state.strain = 1f
                        accumulatedScale = 1f
                        prevScale = 1f
                        prevTimeMs = event.changes.first().uptimeMillis
                        scaleVelocity = 0f
                    }
                    val zoom = event.calculateZoom()
                    if (zoom.isFinite() && zoom > 0f && zoom != 1f) {
                        accumulatedScale *= zoom
                        val nowMs = event.changes.first().uptimeMillis
                        val dt = (nowMs - prevTimeMs) / 1000f
                        if (dt > 0.004f) {
                            val instant = (accumulatedScale - prevScale) / dt
                            scaleVelocity = scaleVelocity * 0.5f + instant * 0.5f
                            prevScale = accumulatedScale
                            prevTimeMs = nowMs
                        }

                        val moreColumns = accumulatedScale < 1f
                        val existing = state.morph
                        if (existing != null && (existing.goal < 1f) != moreColumns) {
                            state.finishMorph(commit = false)
                        }

                        if (!state.isMorphing) {
                            val nextStyle = settings.style.next(moreColumns)
                            if (nextStyle == null) {
                                state.strain =
                                    1f + (accumulatedScale - 1f).coerceIn(-0.5f, 1f) * 0.08f
                            } else {
                                state.strain = 1f
                                if (abs(accumulatedScale - 1f) > 0.02f) {
                                    val arr = state.arrangement
                                    val centroid = event.calculateCentroid()
                                    if (arr != null && centroid != Offset.Unspecified) {
                                        val contentX =
                                            (centroid.x - state.padStartPx).coerceIn(
                                                0f,
                                                arr.widthPx,
                                            )
                                        val contentY =
                                            (centroid.y - state.padTopPx + state.scrollOffset)
                                                .coerceIn(0f, arr.height)
                                        val viewTop =
                                            (state.scrollOffset - state.padTopPx).coerceAtLeast(0f)
                                        val viewBottom =
                                            state.scrollOffset + state.viewportHeightPx -
                                                state.padTopPx
                                        val anchor =
                                            arr.photoAt(contentX, contentY)
                                                ?: arr.nearestPhoto(
                                                    contentX,
                                                    contentY,
                                                    viewTop,
                                                    viewBottom,
                                                )
                                        if (anchor != null) {
                                            val targetArr = latestTargetBuilder(nextStyle)
                                            state.beginMorph(
                                                timeline = latestTimeline,
                                                target = targetArr,
                                                anchorIndex = anchor,
                                                canDisplay = latestCanDisplay,
                                            )
                                        }
                                    }
                                }
                            }
                        }

                        val active = state.morph
                        if (active != null) {
                            val progress = ZoomMorph.progress(accumulatedScale, active.goal)
                            if (progress >= 1f) {
                                state.finishMorph(
                                    commit = true,
                                    onCommitStyle = settings::updateStyle,
                                )
                                latestOnHaptic()
                                accumulatedScale = 1f
                                prevScale = 1f
                                scaleVelocity = 0f
                            } else {
                                active.progress = max(0f, progress)
                            }
                        }
                    }
                } else if (isPinching && !settled) {
                    finishPinchGesture()
                }
                if (isPinching) {
                    event.changes.forEach { it.consume() }
                }
            } while (event.changes.any { it.pressed })

            if (isPinching && !settled) {
                finishPinchGesture()
            }
        }
    }
}
