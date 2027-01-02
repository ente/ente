package io.ente.photos.lab.gallery

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.core.animate
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.systemBarsIgnoringVisibility
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.grid.LazyGridState
import androidx.compose.foundation.lazy.grid.rememberLazyGridState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.outlined.MoreVert
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.NavigationBarItemDefaults
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Velocity
import androidx.compose.ui.unit.dp
import io.ente.components.ActionButton
import io.ente.components.ActionSize
import io.ente.components.ActionVariant
import io.ente.components.EnteDivider
import io.ente.components.EnteRadius
import io.ente.components.EnteSpacing
import io.ente.components.EnteTypography
import io.ente.components.IconAction
import io.ente.components.LocalEntePalette
import io.ente.components.MenuGroup
import io.ente.components.MenuItem
import io.ente.components.ModalSheet
import io.ente.components.PopupMenu
import io.ente.components.SectionHeader
import io.ente.photos.lab.R
import io.ente.photos.lab.Strings
import io.ente.photos.lab.Wordmark

internal enum class Tab(val label: String, val icon: Int) {
    Photos(Strings.photosTab, R.drawable.photos),
    Albums(Strings.albumsTab, R.drawable.albums),
}

@Stable
internal class GalleryPosition(
    val photos: PhotoGridState,
    val albums: LazyGridState,
    val settings: GallerySettings,
    tab: MutableState<Tab>,
) {
    var tab by tab
}

@Composable
internal fun rememberGalleryPosition(): GalleryPosition {
    val photos = rememberPhotoGridState()
    val albums = rememberLazyGridState()
    val settings = rememberGallerySettings()
    val tab = rememberSaveable { mutableStateOf(Tab.Photos) }
    return remember { GalleryPosition(photos, albums, settings, tab) }
}

@Stable
private class SlidingBar(private val grid: PhotoGridState) : NestedScrollConnection {
    var height by mutableIntStateOf(0)
    private var offset by mutableFloatStateOf(0f)

    val shift: Float
        get() = maxOf(offset, -grid.scrollOffset)

    override fun onPostScroll(
        consumed: Offset,
        available: Offset,
        source: NestedScrollSource,
    ): Offset {
        offset = (offset + consumed.y).coerceIn(-height.toFloat(), 0f)
        return Offset.Zero
    }

    override suspend fun onPostFling(consumed: Velocity, available: Velocity): Velocity {
        val end = if (offset < -height / 2f) -height.toFloat() else 0f
        animate(offset, end) { value, _ -> offset = value }
        return Velocity.Zero
    }
}

@OptIn(ExperimentalLayoutApi::class)
internal val barInsets
    @Composable get() = WindowInsets.systemBarsIgnoringVisibility.union(WindowInsets.displayCutout)

@Composable
internal fun GalleryHome(
    gallery: LocalGalleryModel,
    access: PhotoAccess,
    position: GalleryPosition,
    account: @Composable () -> Unit,
) {
    val palette = LocalEntePalette.current
    val grid = position.photos
    val settings = position.settings
    val bar = remember(grid) { SlidingBar(grid) }
    val openAlbum = gallery.openAlbum
    val albumGrid = key(openAlbum?.filter) { rememberPhotoGridState() }
    val hasPhotos =
        gallery.permissions.hasAnyReadAccess && !gallery.timeline?.photos.isNullOrEmpty()
    val showsGrid = position.tab == Tab.Photos && hasPhotos
    val shownAlbum = openAlbum?.takeIf { position.tab == Tab.Albums && hasPhotos }
    val shownAlbumHasPhotos = shownAlbum != null && !gallery.openTimeline?.photos.isNullOrEmpty()
    var viewOptionsOpen by rememberSaveable { mutableStateOf(false) }

    Box(Modifier.fillMaxSize()) {
        Scaffold(
            containerColor = palette.background,
            contentWindowInsets = barInsets,
            topBar = {
                if (shownAlbum != null) {
                    AlbumTopBar(
                        title = shownAlbum.title.takeIf { shownAlbumHasPhotos },
                        onBack = gallery::closeAlbum,
                        onOptions =
                            if (shownAlbumHasPhotos) {
                                { viewOptionsOpen = true }
                            } else {
                                null
                            },
                    )
                } else {
                    TopBar(bar, slides = showsGrid) {
                        Row(
                            Modifier.fillMaxWidth()
                                .heightIn(min = 64.dp)
                                .padding(start = EnteSpacing.xl, end = EnteSpacing.md),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Wordmark()
                            Box(Modifier.weight(1f).padding(horizontal = EnteSpacing.md)) {
                                Indexing(gallery.scannedSoFar)
                            }
                            if (showsGrid) {
                                IconAction({ viewOptionsOpen = true }, size = 48.dp) {
                                    Icon(
                                        Icons.Outlined.MoreVert,
                                        Strings.viewOptions,
                                        tint = palette.text,
                                    )
                                }
                            }
                            account()
                        }
                        if (
                            gallery.permissions.isPartialAccess &&
                                gallery.timeline?.photos?.isEmpty() != true
                        ) {
                            SelectedPhotosBar(access)
                        }
                        if (gallery.failed) {
                            Notice(Strings.galleryFailed) {
                                NoticeAction(Strings.retry, gallery::retry)
                            }
                        }
                    }
                }
            },
            bottomBar = { Tabs(position, openAlbum != null, gallery::closeAlbum) },
        ) { padding ->
            val timeline = gallery.timeline
            when {
                !gallery.permissions.hasAnyReadAccess -> AskForAccess(access, padding)
                timeline == null || timeline.photos.isEmpty() && gallery.refreshing ->
                    if (gallery.refreshing) FindingPhotos(padding)
                timeline.photos.isEmpty() ->
                    if (gallery.permissions.isPartialAccess) NothingSelected(access, padding)
                    else NoPhotos(padding)
                position.tab == Tab.Photos -> {
                    val top = with(LocalDensity.current) { padding.calculateTopPadding().toPx() }
                    Box(Modifier.nestedScroll(bar)) {
                        PhotoGrid(gallery, timeline, grid, settings, padding, { top + bar.shift })
                    }
                }
                openAlbum != null ->
                    AlbumContent(
                        gallery = gallery,
                        album = openAlbum,
                        grid = albumGrid,
                        settings = settings,
                        padding = padding,
                        onClose = gallery::closeAlbum,
                    )
                else -> AlbumList(gallery, position.albums, padding)
            }
        }
        if (viewOptionsOpen && (showsGrid || shownAlbumHasPhotos)) {
            val activeGrid = if (shownAlbumHasPhotos) albumGrid else grid
            GalleryViewOptionsSheet(
                settings = settings,
                grid = activeGrid,
                onDismiss = { viewOptionsOpen = false },
            )
        }
        if (position.tab == Tab.Photos && grid.viewing != null) {
            Viewer(gallery, gallery.timeline, grid)
        } else if (position.tab == Tab.Albums && openAlbum != null && albumGrid.viewing != null) {
            Viewer(gallery, gallery.openTimeline, albumGrid)
        }
    }
}

@Composable
private fun GalleryViewOptionsSheet(
    settings: GallerySettings,
    grid: PhotoGridState,
    onDismiss: () -> Unit,
) {
    val style = settings.style
    val grouping = settings.grouping
    val zoomInStyle = style.next(moreColumns = false)
    val zoomOutStyle = style.next(moreColumns = true)

    ModalSheet(Strings.viewOptions, onDismiss) { leave ->
        Column(verticalArrangement = Arrangement.spacedBy(EnteSpacing.md)) {
            Column {
                SectionHeader(Strings.layout)
                MenuGroup {
                    Column {
                        OptionRow(
                            label = Strings.originalShapes,
                            selected = style.original,
                            onClick = {
                                val next =
                                    GridStyle(columns = minOf(style.columns, 3), original = true)
                                leave { if (next != style) grid.requestStyleChange(next) }
                            },
                        )
                        EnteDivider()
                        OptionRow(
                            label = Strings.squares,
                            selected = !style.original,
                            onClick = {
                                val next = GridStyle(columns = style.columns, original = false)
                                leave { if (next != style) grid.requestStyleChange(next) }
                            },
                        )
                    }
                }
            }
            Column {
                SectionHeader(Strings.groupBy)
                MenuGroup {
                    Column {
                        TimelineGrouping.entries.forEachIndexed { index, option ->
                            if (index > 0) EnteDivider()
                            OptionRow(
                                label = option.label(),
                                selected = option == grouping,
                                onClick = {
                                    leave {
                                        if (option != grouping) {
                                            grid.captureAnchorForChange()
                                            settings.updateGrouping(option)
                                        }
                                    }
                                },
                            )
                        }
                    }
                }
            }
            Column {
                SectionHeader(Strings.zoom)
                MenuGroup {
                    Column {
                        OptionRow(
                            label = Strings.zoomIn,
                            subtitle = zoomInStyle?.let { Strings.columnsCount(it.columns) },
                            enabled = zoomInStyle != null,
                            onClick = {
                                if (zoomInStyle != null) {
                                    leave { grid.requestStyleChange(zoomInStyle) }
                                }
                            },
                        )
                        EnteDivider()
                        OptionRow(
                            label = Strings.zoomOut,
                            subtitle = zoomOutStyle?.let { Strings.columnsCount(it.columns) },
                            enabled = zoomOutStyle != null,
                            onClick = {
                                if (zoomOutStyle != null) {
                                    leave { grid.requestStyleChange(zoomOutStyle) }
                                }
                            },
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun OptionRow(
    label: String,
    onClick: () -> Unit,
    subtitle: String? = null,
    selected: Boolean = false,
    enabled: Boolean = true,
) {
    val palette = LocalEntePalette.current
    Row(
        Modifier.fillMaxWidth()
            .heightIn(min = 48.dp)
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
            .semantics { this.selected = selected }
            .padding(horizontal = EnteSpacing.lg, vertical = EnteSpacing.md)
            .alpha(if (enabled) 1f else 0.4f),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(EnteSpacing.md),
    ) {
        Column(Modifier.weight(1f)) {
            Text(
                label,
                style = EnteTypography.body,
                color = if (selected) palette.primary else palette.text,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            if (subtitle != null) {
                Text(
                    subtitle,
                    style = EnteTypography.mini,
                    color = palette.mutedText,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
        if (selected) {
            Icon(Icons.Filled.Check, null, Modifier.size(20.dp), tint = palette.primary)
        }
    }
}

private fun TimelineGrouping.label(): String =
    when (this) {
        TimelineGrouping.Day -> Strings.groupDay
        TimelineGrouping.Week -> Strings.groupWeek
        TimelineGrouping.Month -> Strings.groupMonth
        TimelineGrouping.Year -> Strings.groupYear
    }

@Composable
private fun TopBar(bar: SlidingBar, slides: Boolean, content: @Composable () -> Unit) {
    val background = LocalEntePalette.current.background
    fun shift() = if (slides) bar.shift else 0f
    Box(
        Modifier.drawBehind {
                drawRect(background, size = size.copy(height = size.height + shift()))
            }
            .windowInsetsPadding(
                barInsets.only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal)
            )
            .clipToBounds()
    ) {
        Column(
            Modifier.onSizeChanged { bar.height = it.height }
                .graphicsLayer { translationY = shift() }
        ) {
            content()
        }
    }
}

@Composable
private fun Indexing(count: Int?) {
    AnimatedVisibility(
        count != null,
        enter = fadeIn(tween(300, delayMillis = 800)),
        exit = ExitTransition.None,
    ) {
        Text(
            Strings.indexing(count ?: 0),
            style = EnteTypography.mini,
            color = LocalEntePalette.current.mutedText,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

@Composable
private fun SelectedPhotosBar(access: PhotoAccess) {
    var choosing by remember { mutableStateOf(false) }
    Notice(Strings.showingSelected) {
        Box {
            NoticeAction(Strings.manage) { choosing = true }
            PopupMenu(choosing, { choosing = false }) {
                MenuItem(
                    Strings.selectMore,
                    {
                        choosing = false
                        access.request()
                    },
                )
                MenuItem(
                    Strings.allowAll,
                    {
                        choosing = false
                        access.openSettings()
                    },
                )
            }
        }
    }
}

@Composable
private fun Notice(text: String, action: @Composable RowScope.() -> Unit) {
    val palette = LocalEntePalette.current
    Row(
        Modifier.padding(horizontal = EnteSpacing.sm)
            .padding(bottom = EnteSpacing.sm)
            .fillMaxWidth()
            .background(palette.surface, RoundedCornerShape(EnteRadius.large))
            .heightIn(min = 48.dp)
            .padding(start = EnteSpacing.lg),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(text, Modifier.weight(1f), style = EnteTypography.mini, color = palette.text)
        action()
    }
}

@Composable
private fun NoticeAction(label: String, onClick: () -> Unit) {
    ActionButton(
        label,
        onClick,
        Modifier.padding(horizontal = EnteSpacing.lg).heightIn(min = 48.dp),
        variant = ActionVariant.Link,
        size = ActionSize.Small,
    )
}

@Composable
private fun Tabs(position: GalleryPosition, albumOpen: Boolean, closeAlbum: () -> Unit) {
    val palette = LocalEntePalette.current
    NavigationBar(
        containerColor = palette.background,
        windowInsets = barInsets.only(WindowInsetsSides.Bottom + WindowInsetsSides.Horizontal),
    ) {
        Tab.entries.forEach { tab ->
            NavigationBarItem(
                selected = position.tab == tab,
                onClick = {
                    if (tab == position.tab && tab == Tab.Albums && albumOpen) {
                        closeAlbum()
                    } else {
                        position.tab = tab
                    }
                },
                icon = { Icon(painterResource(tab.icon), null) },
                label = { Text(tab.label) },
                colors =
                    NavigationBarItemDefaults.colors(
                        selectedIconColor = palette.primary,
                        selectedTextColor = palette.text,
                        indicatorColor = MaterialTheme.colorScheme.surfaceContainerHighest,
                        unselectedIconColor = palette.mutedText,
                        unselectedTextColor = palette.mutedText,
                    ),
            )
        }
    }
}
