package io.ente.photos.lab.gallery

import androidx.activity.compose.PredictiveBackHandler
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.spring
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.calculateEndPadding
import androidx.compose.foundation.layout.calculateStartPadding
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyGridState
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.outlined.MoreVert
import androidx.compose.material3.Icon
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.paneTitle
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.ente.components.EnteDivider
import io.ente.components.EnteRadius
import io.ente.components.EnteSpacing
import io.ente.components.EnteTypography
import io.ente.components.IconAction
import io.ente.components.LocalEntePalette
import io.ente.components.MenuGroup
import io.ente.components.MenuRow
import io.ente.components.RowIcon
import io.ente.components.SectionHeader
import io.ente.components.ThumbnailTile
import io.ente.photos.lab.R
import io.ente.photos.lab.Strings
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.onCompletion
import kotlinx.coroutines.launch

@Composable
internal fun AlbumList(gallery: LocalGalleryModel, state: LazyGridState, padding: PaddingValues) {
    val direction = LocalLayoutDirection.current
    LazyVerticalGrid(
        GridCells.Adaptive(150.dp),
        Modifier.fillMaxSize(),
        state = state,
        contentPadding =
            PaddingValues(
                padding.calculateStartPadding(direction) + EnteSpacing.lg,
                padding.calculateTopPadding() + EnteSpacing.sm,
                padding.calculateEndPadding(direction) + EnteSpacing.lg,
                padding.calculateBottomPadding() + EnteSpacing.lg,
            ),
        horizontalArrangement = Arrangement.spacedBy(EnteSpacing.lg),
        verticalArrangement = Arrangement.spacedBy(EnteSpacing.xl),
    ) {
        items(gallery.albums, key = { it.filter.toString() }, contentType = { "album" }) { album ->
            ThumbnailTile(
                album.title,
                { gallery.open(album) },
                subtitle = Strings.items(album.count),
                titleLines = 1,
            ) {
                Thumbnail(gallery, album.cover, PhotoSize.Large, Modifier.fillMaxSize())
            }
        }
        if (gallery.kinds.isNotEmpty()) {
            item(span = { GridItemSpan(maxLineSpan) }) {
                Column {
                    SectionHeader(Strings.mediaTypes)
                    MenuGroup {
                        Column {
                            gallery.kinds.forEachIndexed { index, kind ->
                                if (index > 0) EnteDivider()
                                MenuRow(
                                    kind.title,
                                    { gallery.open(kind) },
                                    subtitle = Strings.items(kind.count),
                                    showsChevron = true,
                                ) {
                                    RowIcon(painterResource(kind.icon))
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

private val Album.icon
    get() =
        when ((filter as TimelineFilter.Kind).kind) {
            MediaKind.FAVORITE -> R.drawable.favorite
            MediaKind.VIDEO -> R.drawable.video
            MediaKind.SLOW_MOTION -> R.drawable.slow_motion
            MediaKind.SCREENSHOT -> R.drawable.screenshot
            MediaKind.ANIMATED -> R.drawable.gif
            MediaKind.RAW -> R.drawable.raw
        }

@Composable
internal fun AlbumTopBar(title: String?, onBack: () -> Unit, onOptions: (() -> Unit)? = null) {
    val palette = LocalEntePalette.current
    Surface(color = palette.background) {
        Row(
            Modifier.windowInsetsPadding(
                    barInsets.only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal)
                )
                .fillMaxWidth()
                .heightIn(min = 64.dp)
                .padding(horizontal = EnteSpacing.xs),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            IconAction(onBack, size = 48.dp) {
                Icon(Icons.AutoMirrored.Outlined.ArrowBack, Strings.back)
            }
            if (title != null) {
                Text(
                    title,
                    Modifier.weight(1f).padding(end = EnteSpacing.md).semantics { heading() },
                    style = EnteTypography.heading2,
                    color = palette.text,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            if (onOptions != null) {
                IconAction(onOptions, size = 48.dp) {
                    Icon(Icons.Outlined.MoreVert, Strings.viewOptions, tint = palette.text)
                }
            }
        }
    }
}

@Composable
internal fun AlbumContent(
    gallery: LocalGalleryModel,
    album: Album,
    grid: PhotoGridState,
    settings: GallerySettings,
    padding: PaddingValues,
    onClose: () -> Unit,
) {
    val scope = rememberCoroutineScope()
    val shown = remember(album.filter) { Animatable(0f) }
    val back = remember(album.filter) { Animatable(0f) }
    LaunchedEffect(shown) { shown.animateTo(1f, spring()) }
    // The title is a folder's name, which may not be shown once access narrows.
    val title = album.title.takeUnless { gallery.openTimeline?.photos.isNullOrEmpty() }
    PredictiveBackHandler(enabled = grid.viewing == null) { events ->
        events
            .onCompletion { cause ->
                if (cause is CancellationException) {
                    scope.launch { back.animateTo(0f, spring()) }
                }
            }
            .collect { back.snapTo(it.progress) }
        onClose()
    }
    val top = with(LocalDensity.current) { padding.calculateTopPadding().toPx() }
    Box(
        Modifier.fillMaxSize()
            .graphicsLayer {
                alpha = shown.value
                translationX = (1f - shown.value) * size.width / 4
                scaleX = 1f - back.value * .08f
                scaleY = scaleX
                shape = RoundedCornerShape(EnteRadius.extraLarge * back.value)
                clip = back.value > 0f
            }
            .semantics { title?.let { paneTitle = it } }
    ) {
        gallery.openTimeline
            ?.takeIf { it.photos.isNotEmpty() }
            ?.let { PhotoGrid(gallery, it, grid, settings, padding, { top }) }
    }
}
