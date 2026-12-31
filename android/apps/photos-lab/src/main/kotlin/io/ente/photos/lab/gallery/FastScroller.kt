package io.ente.photos.lab.gallery

import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraintsScope
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.systemGestureExclusion
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.unit.dp
import io.ente.components.EnteSpacing
import io.ente.components.EnteTypography
import io.ente.components.LocalEntePalette

private val HandleHeight = 64.dp

@Composable
internal fun BoxWithConstraintsScope.FastScroller(
    state: PhotoGridState,
    arrangement: GalleryArrangement,
    grouping: TimelineGrouping,
    top: () -> Float,
    bottomInsetPx: Float,
    modifier: Modifier = Modifier,
) {
    val viewport = constraints.maxHeight.toFloat()
    if (state.isMorphing || arrangement.height < viewport * 3f || arrangement.sections.isEmpty()) {
        return
    }
    val palette = LocalEntePalette.current
    val haptics = LocalHapticFeedback.current
    val handle = with(LocalDensity.current) { HandleHeight.toPx() }
    val active = state.isScrollInProgress
    val alpha =
        animateFloatAsState(
            if (active) 1f else 0f,
            if (active) tween(120) else tween(300, delayMillis = 1_200),
            label = "scrollerAlpha",
        )
    val isShown by remember { derivedStateOf { alpha.value > 0f } }
    if (!isShown) return

    fun range(): Float = state.maxScroll.coerceAtLeast(1f)
    fun trackTop(): Float = top() + arrangement.titleHeightPx
    fun track(): Float = (viewport - bottomInsetPx - trackTop() - handle).coerceAtLeast(1f)
    fun fraction(): Float = state.scrubFraction ?: (state.scrollOffset / range()).coerceIn(0f, 1f)

    Box(
        modifier
            .align(Alignment.TopEnd)
            .graphicsLayer {
                translationY = trackTop() + track() * fraction()
                this.alpha = alpha.value
            }
            .clearAndSetSemantics {}
    ) {
        Box(
            Modifier.align(Alignment.CenterEnd)
                .size(48.dp, HandleHeight)
                .systemGestureExclusion()
                .pointerInput(arrangement) {
                    try {
                        detectVerticalDragGestures(
                            onDragStart = { state.scrubFraction = fraction() },
                            onDragEnd = { state.scrubFraction = null },
                            onDragCancel = { state.scrubFraction = null },
                        ) { change, amount ->
                            change.consume()
                            val target = (fraction() + amount / track()).coerceIn(0f, 1f)
                            state.scrubFraction = target
                            state.scrollTo(target * range())
                        }
                    } finally {
                        state.scrubFraction = null
                    }
                },
            contentAlignment = Alignment.CenterEnd,
        ) {
            val width by
                animateDpAsState(if (state.scrubFraction == null) 4.dp else 6.dp, label = "handle")
            Box(
                Modifier.padding(end = 2.dp)
                    .width(width)
                    .height(48.dp)
                    .background(
                        if (state.scrubFraction == null) palette.mutedText else palette.primary,
                        CircleShape,
                    )
            )
        }
        if (state.scrubFraction != null) {
            val label by
                remember(arrangement, grouping, state) {
                    derivedStateOf {
                        val contentY = state.scrollOffset + top() - state.padTopPx
                        val section = arrangement.sectionAtY(contentY)
                        scrubberLabel(arrangement.sections[section].date, grouping)
                    }
                }
            LaunchedEffect(label) {
                haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove)
            }
            Text(
                label,
                Modifier.align(Alignment.CenterEnd)
                    .padding(end = 56.dp)
                    .background(palette.inverseBackground, CircleShape)
                    .padding(horizontal = EnteSpacing.lg, vertical = EnteSpacing.sm),
                style = EnteTypography.bodyBold,
                color = palette.reverseText,
            )
        }
    }
}
