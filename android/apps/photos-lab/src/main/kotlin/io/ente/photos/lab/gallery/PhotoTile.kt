package io.ente.photos.lab.gallery

import androidx.compose.animation.core.animate
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.RectangleShape
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.painter.Painter
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.ente.components.EnteMotion
import io.ente.components.EnteSpacing
import io.ente.components.EnteTypography
import io.ente.components.LocalEntePalette
import io.ente.photos.lab.R
import io.ente.photos.lab.Strings
import kotlin.math.roundToInt

@Composable
internal fun PhotoTile(
    gallery: LocalGalleryModel,
    photo: Photo,
    side: Int,
    compact: Boolean,
    shape: Shape,
    painters: TilePainters,
    isLifted: () -> Boolean,
    modifier: Modifier = Modifier,
    hideBadges: Boolean = false,
    allowSharp: Boolean = true,
    tileRegistry: MutableMap<Long, GlideTiles.Tile>? = null,
    open: () -> Unit,
) {
    val clipped = if (shape === RectangleShape) modifier else modifier.clip(shape)
    Box(
        clipped
            .drawWithContent { if (!isLifted()) drawContent() }
            .clickable(onClick = open)
            .clearAndSetSemantics {
                contentDescription = spokenLabel(photo)
                onClick {
                    open()
                    true
                }
            }
    ) {
        Thumbnail(
            gallery = gallery,
            photo = photo,
            side = side,
            modifier = Modifier.fillMaxSize(),
            allowSharp = allowSharp,
            tileRegistry = tileRegistry,
        )
        if (!hideBadges) {
            if (compact) {
                if (photo.isVideo) {
                    Badge(Modifier.align(Alignment.BottomEnd), painters.play)
                }
            } else {
                if (photo.isFavorite) {
                    Badge(Modifier.align(Alignment.BottomStart), painters.heart)
                }
                val duration = photo.durationMs?.let(::durationLabel)
                when (photo.badge) {
                    Badge.Video ->
                        Badge(
                            Modifier.align(Alignment.BottomEnd),
                            painters.play.takeIf { duration == null },
                            duration,
                        )
                    Badge.SlowMotion ->
                        Badge(
                            Modifier.align(Alignment.BottomEnd),
                            painters.slowMotion,
                            duration,
                        )
                    Badge.Gif -> Badge(Modifier.align(Alignment.BottomEnd), label = Strings.gif)
                    Badge.Raw -> Badge(Modifier.align(Alignment.BottomEnd), label = Strings.raw)
                    null -> Unit
                }
            }
        }
    }
}

internal val MediaShade = Color.Black.copy(alpha = .55f)

@Composable
private fun Badge(modifier: Modifier, icon: Painter? = null, label: String? = null) {
    Row(
        modifier
            .padding(EnteSpacing.xs)
            .background(MediaShade, CircleShape)
            .padding(horizontal = if (label == null) 3.dp else 6.dp, vertical = 2.dp),
        horizontalArrangement = Arrangement.spacedBy(3.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        icon?.let { Icon(it, null, Modifier.size(13.dp), tint = Color.White) }
        label?.let { Text(it, style = badgeStyle, color = Color.White, maxLines = 1) }
    }
}

private val badgeStyle =
    EnteTypography.mini.copy(
        fontSize = 11.sp,
        lineHeight = 14.sp,
        fontWeight = FontWeight.Medium,
    )

@Composable
internal fun Thumbnail(
    gallery: LocalGalleryModel,
    photo: Photo,
    side: Int,
    modifier: Modifier = Modifier,
    allowSharp: Boolean = true,
    tileRegistry: MutableMap<Long, GlideTiles.Tile>? = null,
) {
    val tile =
        remember(photo.id, photo.visibilityEpoch) { gallery.createTile(photo, side, allowSharp) }
    SideEffect { tile.update(photo, side, allowSharp) }

    if (tileRegistry != null) {
        DisposableEffect(tileRegistry, photo.id, tile) {
            tileRegistry[photo.id] = tile
            onDispose {
                if (tileRegistry[photo.id] === tile) {
                    tileRegistry.remove(photo.id)
                }
            }
        }
    }

    if (tile.fadeIn) {
        LaunchedEffect(tile) {
            animate(0f, 1f, animationSpec = tween(EnteMotion.quick)) { value, _ ->
                tile.alpha = value
            }
        }
    }

    if (tile.needsFallback) {
        LaunchedEffect(tile, photo.revision, side) {
            when (val result = gallery.thumbnail(photo, side)) {
                is MediaLoad.Loaded -> tile.showFallback(result.value)
                MediaLoad.Unavailable -> tile.clearFallback()
                MediaLoad.Failed -> tile.markFailed()
            }
        }
    }

    val palette = LocalEntePalette.current
    val placeholder = MaterialTheme.colorScheme.surfaceContainerHighest
    Box(
        modifier.drawBehind {
            val alpha = tile.alpha
            val image = if (gallery.canDisplayThumbnail(photo)) tile.image else null
            if (image == null || alpha < 1f) drawRect(placeholder)
            image?.let { drawCropped(it, alpha) }
        },
        contentAlignment = Alignment.Center,
    ) {
        if (tile.failed) {
            Icon(painterResource(R.drawable.broken_image), null, tint = palette.hintText)
        }
    }
}

internal fun DrawScope.drawCropped(
    image: ImageBitmap,
    alpha: Float,
    dstOffset: IntOffset = IntOffset.Zero,
    dstWidth: Float = size.width,
    dstHeight: Float = size.height,
) {
    if (dstWidth <= 0f || dstHeight <= 0f) return
    val scale = maxOf(dstWidth / image.width, dstHeight / image.height)
    val source =
        IntSize(
            (dstWidth / scale).roundToInt().coerceIn(1, image.width),
            (dstHeight / scale).roundToInt().coerceIn(1, image.height),
        )
    drawImage(
        image,
        srcOffset = IntOffset((image.width - source.width) / 2, (image.height - source.height) / 2),
        srcSize = source,
        dstOffset = dstOffset,
        dstSize =
            IntSize(
                dstWidth.roundToInt().coerceAtLeast(1),
                dstHeight.roundToInt().coerceAtLeast(1),
            ),
        alpha = alpha,
    )
}
