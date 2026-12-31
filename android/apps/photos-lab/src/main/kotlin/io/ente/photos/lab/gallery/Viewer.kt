package io.ente.photos.lab.gallery

import android.app.Activity
import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.graphics.drawable.AnimatedImageDrawable
import android.graphics.drawable.Drawable
import android.widget.ImageView
import androidx.activity.compose.PredictiveBackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.IntentSenderRequest
import androidx.activity.result.contract.ActivityResultContracts.StartIntentSenderForResult
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.animate
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.filled.Favorite
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.FavoriteBorder
import androidx.compose.material.icons.outlined.Info
import androidx.compose.material.icons.outlined.Share
import androidx.compose.material3.Icon
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.geometry.center
import androidx.compose.ui.geometry.lerp
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.GraphicsLayerScope
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.Outline
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.paneTitle
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.toSize
import androidx.compose.ui.util.lerp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import io.ente.components.EnteDivider
import io.ente.components.EnteSpacing
import io.ente.components.EnteTypography
import io.ente.components.IconAction
import io.ente.components.IconActionKind
import io.ente.components.LocalEntePalette
import io.ente.components.MenuGroup
import io.ente.components.MessageDialog
import io.ente.components.ModalSheet
import io.ente.components.PropertyRow
import io.ente.devicemedia.MediaMutationAction
import io.ente.photos.lab.Strings
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import kotlin.math.roundToInt
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

private const val SharpPauseMs = 150L

/** Where the open photo is between its tile in the grid (0) and the whole screen (1). */
@Stable
private class ViewerMotion(opened: Boolean) {
    val progress = Animatable(if (opened) 1f else 0f, visibilityThreshold = .001f)
    var pull by mutableStateOf(Offset.Zero)
    var back by mutableFloatStateOf(0f)

    val isResting
        get() = progress.targetValue == 1f && pull == Offset.Zero && back == 0f

    fun isAt(end: Float) = progress.value == end && pull == Offset.Zero && back == 0f

    fun pulled(screen: Size) = (pull.y / screen.height).coerceIn(0f, 1f)

    suspend fun moveTo(end: Float) = progress.animateTo(end, spring(stiffness = 900f))

    fun GraphicsLayerScope.place(tile: Rect, fitted: Size, zoom: Float) {
        val end = (1f - pulled(size) * .5f) * (1f - back * .15f)
        val at = progress.value
        val scale = lerp(maxOf(tile.width / fitted.width, tile.height / fitted.height), end, at)
        val shown =
            Size(minOf(fitted.width * zoom, size.width), minOf(fitted.height * zoom, size.height))
        val middle = lerp(tile.center, size.center + pull, at)
        scaleX = scale
        scaleY = scale
        translationX = middle.x - size.center.x
        translationY = middle.y - size.center.y
        clip = true
        shape = CenterCut(lerp(tile.size, shown * end, at) / scale)
    }
}

private class CenterCut(private val cut: Size) : Shape {
    override fun createOutline(size: Size, layoutDirection: LayoutDirection, density: Density) =
        Outline.Rectangle(Rect(size.center - cut.center, cut))
}

private fun fit(photo: Photo, thumbnail: PixelSize?, screen: Size): Size {
    val pictureWidth = thumbnail?.width?.toFloat() ?: (photo.width ?: 1).toFloat()
    val pictureHeight = thumbnail?.height?.toFloat() ?: (photo.height ?: 1).toFloat()
    val box = PageZoom.fitted(pictureWidth, pictureHeight, BoxSize(screen.width, screen.height))
    return Size(box.width, box.height)
}

@Composable
internal fun Viewer(gallery: LocalGalleryModel, timeline: Timeline?, grid: PhotoGridState) {
    val scope = rememberCoroutineScope()
    var opened by rememberSaveable { mutableStateOf(false) }
    var controls by rememberSaveable { mutableStateOf(true) }
    val motion = remember { ViewerMotion(opened) }
    val bars = systemBars(controls)
    val startId = remember { checkNotNull(grid.viewing) }
    var state by remember { mutableStateOf(ViewerState.open(timeline?.photos.orEmpty(), startId)) }
    var appliedTimeline by remember { mutableStateOf(timeline) }
    var appliedRefreshing by remember { mutableStateOf(gallery.refreshing) }

    val transition =
        if (timeline !== appliedTimeline || gallery.refreshing != appliedRefreshing) {
            state.refresh(timeline?.photos, gallery.refreshing)
        } else {
            null
        }
    val active = transition?.first ?: state
    val photo = active.current
    val latestPhoto by rememberUpdatedState(photo)

    val tileSide = grid.tileSide
    var pictureSize by
        remember(photo?.id, photo?.visibilityEpoch, active.contentVersion) {
            mutableStateOf(photo?.let { gallery.cachedThumbnailSize(it, tileSide) })
        }
    val zoom =
        remember(photo?.id, photo?.visibilityEpoch, active.contentVersion) {
            Zoom { screen -> latestPhoto?.let { fit(it, pictureSize, screen) } ?: screen }
        }
    LaunchedEffect(motion) {
        opened = true
        motion.moveTo(1f)
    }
    fun close() {
        bars.show(WindowInsetsCompat.Type.systemBars())
        scope.launch { zoom.reset() }
        scope.launch {
            motion.moveTo(0f)
            grid.viewing = null
        }
    }
    LaunchedEffect(timeline, gallery.refreshing) {
        val (next, outcome) = state.refresh(timeline?.photos, gallery.refreshing)
        state = next
        appliedTimeline = timeline
        appliedRefreshing = gallery.refreshing
        when (outcome) {
            ViewerState.RefreshOutcome.None -> Unit
            ViewerState.RefreshOutcome.Leave -> close()
            is ViewerState.RefreshOutcome.MoveOn -> {
                grid.viewing = outcome.nextId
                grid.reveal(outcome.nextId)
            }
            is ViewerState.RefreshOutcome.Stay -> {
                next.current?.let { shown ->
                    grid.viewing = shown.id
                    if (outcome.indexChanged) grid.reveal(shown.id)
                }
            }
        }
    }
    PredictiveBackHandler { events ->
        try {
            events.collect { motion.back = it.progress }
            close()
        } catch (_: CancellationException) {
            scope.launch { animate(motion.back, 0f) { value, _ -> motion.back = value } }
        }
    }
    Surface(
        Modifier.fillMaxSize()
            .semantics { paneTitle = Strings.viewer }
            .drawBehind {
                drawRect(
                    Color.Black,
                    alpha =
                        motion.progress.value *
                            (1f - motion.pulled(size)) *
                            (1f - motion.back * .4f),
                )
            },
        color = Color.Transparent,
        contentColor = Color.White,
    ) {
        if (active.isCleared || photo == null) return@Surface
        BoxWithConstraints(Modifier.fillMaxSize()) {
            val screenSize = Size(constraints.maxWidth.toFloat(), constraints.maxHeight.toFloat())
            val screenLongEdge = maxOf(constraints.maxWidth, constraints.maxHeight)
            SideEffect { zoom.resize(screenSize) }

            val showsControls by remember { derivedStateOf { controls && motion.isResting } }
            Pages(
                gallery = gallery,
                active = active,
                photo = photo,
                grid = grid,
                tileSide = tileSide,
                zoom = zoom,
                motion = motion,
                screenLongEdge = screenLongEdge,
                showsControls = showsControls,
                onPosterSize = { if (pictureSize == null) pictureSize = it },
                onTurn = { newIndex ->
                    val (next, photoId) = state.turn(newIndex)
                    if (photoId != null) {
                        state = next
                        grid.viewing = photoId
                        grid.reveal(photoId)
                    }
                },
                toggleControls = { controls = !controls },
                close = ::close,
            )
            AnimatedVisibility(showsControls, enter = fadeIn(), exit = fadeOut(tween(100))) {
                ViewerControls(
                    gallery = gallery,
                    photo = photo,
                    pictureSize = pictureSize,
                    onTrashConfirmed = { deletedId ->
                        val (next, outcome) = state.finishTrash(deletedId)
                        state = next
                        when (outcome) {
                            ViewerState.TrashOutcome.Ignore -> Unit
                            ViewerState.TrashOutcome.Leave -> close()
                            is ViewerState.TrashOutcome.MoveOn -> {
                                grid.viewing = outcome.nextId
                                grid.reveal(outcome.nextId)
                            }
                        }
                    },
                    close = ::close,
                )
            }
        }
    }
}

@Composable
private fun systemBars(shown: Boolean): WindowInsetsControllerCompat {
    val window = (LocalContext.current as Activity).window
    val isDark = LocalEntePalette.current.isDark
    val bars = remember(window) { WindowCompat.getInsetsController(window, window.decorView) }
    DisposableEffect(isDark) {
        bars.isAppearanceLightStatusBars = false
        bars.isAppearanceLightNavigationBars = false
        onDispose {
            bars.isAppearanceLightStatusBars = !isDark
            bars.isAppearanceLightNavigationBars = !isDark
        }
    }
    LaunchedEffect(shown) {
        if (shown) bars.show(WindowInsetsCompat.Type.systemBars())
        else bars.hide(WindowInsetsCompat.Type.systemBars())
    }
    DisposableEffect(bars) { onDispose { bars.show(WindowInsetsCompat.Type.systemBars()) } }
    return bars
}

@Composable
private fun Pages(
    gallery: LocalGalleryModel,
    active: ViewerState,
    photo: Photo,
    grid: PhotoGridState,
    tileSide: Int,
    zoom: Zoom,
    motion: ViewerMotion,
    screenLongEdge: Int,
    showsControls: Boolean,
    onPosterSize: (PixelSize) -> Unit,
    onTurn: (Int) -> Unit,
    toggleControls: () -> Unit,
    close: () -> Unit,
) {
    val photos = active.items
    val scope = rememberCoroutineScope()
    val pager = rememberPagerState(initialPage = active.index) { photos.size }
    val latestOnTurn by rememberUpdatedState(onTurn)
    LaunchedEffect(pager, photos, active.index) {
        // The pager only finds its photo in a new list once that has been laid out.
        withFrameNanos {}
        if (pager.currentPage != active.index) {
            pager.scrollToPage(active.index)
        }
        snapshotFlow { pager.settledPage }
            .collect { page ->
                if (!pager.isScrollInProgress && page != active.index) {
                    latestOnTurn(page)
                }
            }
    }
    var readyKey by remember { mutableStateOf<Pair<Long, Long>?>(null) }
    val currentKey = photo.id to photo.visibilityEpoch
    val currentReady = photo.isVideo || readyKey == currentKey
    val isSettled by
        remember(pager, motion) { derivedStateOf { !pager.isScrollInProgress && motion.isResting } }
    val isZoomed by remember(zoom) { derivedStateOf { zoom.scale > 1.01f } }

    HorizontalPager(
        pager,
        Modifier.fillMaxSize().graphicsLayer {
            if (motion.isAt(1f)) return@graphicsLayer
            val tile = grid.boundsOf(photo.id) ?: Rect(size.center, 1f)
            with(motion) { place(tile, zoom.fitted(size), zoom.scale) }
        },
        beyondViewportPageCount = 1,
        pageSpacing = EnteSpacing.lg,
        key = { photos[it].id },
    ) { page ->
        val shown = photos[page]
        val isCurrent = shown.id == photo.id
        Box(
            Modifier.fillMaxSize()
                .pointerInput(zoom, isCurrent) {
                    detectTapGestures(
                        onDoubleTap = { tap -> scope.launch { zoom.toggle(tap, size.toSize()) } },
                        onTap = { toggleControls() },
                    )
                }
                .pointerInput(zoom, isCurrent) {
                    if (!isCurrent) return@pointerInput
                    detectZoomAndPull(
                        zoom,
                        scope,
                        pull = { motion.pull += it },
                        release = { velocity ->
                            if (motion.pull.y > size.height * .12f || velocity.y > 1_000f) {
                                close()
                            } else {
                                scope.launch {
                                    val from = motion.pull
                                    animate(1f, 0f) { left, _ -> motion.pull = from * left }
                                }
                            }
                        },
                    )
                }
        ) {
            val layer =
                Modifier.fillMaxSize().graphicsLayer {
                    if (!isCurrent) return@graphicsLayer
                    scaleX = zoom.scale
                    scaleY = zoom.scale
                    translationX = zoom.offset.x
                    translationY = zoom.offset.y
                }
            if (shown.isVideo) {
                VideoPage(
                    gallery = gallery,
                    photo = shown,
                    tileSide = tileSide,
                    contentVersion = active.contentVersion,
                    isCurrent = isCurrent,
                    showsControls = showsControls,
                    onPosterSize = { if (isCurrent) onPosterSize(it) },
                    modifier = layer,
                )
            } else {
                PicturePage(
                    gallery = gallery,
                    photo = shown,
                    tileSide = tileSide,
                    screenLongEdge = screenLongEdge,
                    isCurrent = isCurrent,
                    isSettled = isSettled,
                    isZoomed = isZoomed,
                    canLoadNeighbour = currentReady,
                    onScreenReady = { readyKey = shown.id to shown.visibilityEpoch },
                    onPosterSize = { if (isCurrent) onPosterSize(it) },
                    modifier = layer,
                )
            }
        }
    }
}

@Composable
private fun PicturePage(
    gallery: LocalGalleryModel,
    photo: Photo,
    tileSide: Int,
    screenLongEdge: Int,
    isCurrent: Boolean,
    isSettled: Boolean,
    isZoomed: Boolean,
    canLoadNeighbour: Boolean,
    onScreenReady: () -> Unit,
    onPosterSize: (PixelSize) -> Unit,
    modifier: Modifier,
) {
    var loadedFor by remember(photo.id, photo.visibilityEpoch) { mutableStateOf<Photo?>(null) }
    var screenPicture by
        remember(photo.id, photo.visibilityEpoch) { mutableStateOf<DecodedPicture?>(null) }
    var sharpPicture by
        remember(photo.id, photo.visibilityEpoch) { mutableStateOf<Drawable?>(null) }
    var failed by remember(photo.id, photo.visibilityEpoch) { mutableStateOf(false) }

    val latestOnReady by rememberUpdatedState(onScreenReady)
    LaunchedEffect(photo, screenLongEdge, isCurrent, canLoadNeighbour) {
        val previous = loadedFor
        val stale = previous != null && hasContentChanged(previous, photo)
        if (stale) {
            sharpPicture = null
            failed = false
        } else if (previous != null) {
            loadedFor = photo
        }
        val hasScreen = !stale && screenPicture != null
        val hasFailed = !stale && failed
        if (hasScreen || hasFailed) {
            if (isCurrent) latestOnReady()
            return@LaunchedEffect
        }
        if (!isCurrent && !canLoadNeighbour) return@LaunchedEffect
        when (
            val result =
                gallery.picture(
                    photo = photo,
                    screenLongEdge = screenLongEdge,
                    sharpest = false,
                    priority = isCurrent,
                )
        ) {
            is MediaLoad.Loaded -> {
                screenPicture = result.value
                loadedFor = photo
                failed = false
            }
            MediaLoad.Failed -> {
                if (stale) screenPicture = null
                loadedFor = photo
                failed = true
            }
            MediaLoad.Unavailable -> {
                screenPicture = null
                sharpPicture = null
                loadedFor = null
                failed = false
            }
        }
        if (isCurrent) latestOnReady()
    }

    val latestPhoto by rememberUpdatedState(photo)
    val currentLoaded = loadedFor?.let { !hasContentChanged(it, photo) } == true
    val shouldSharpen =
        isCurrent &&
            currentLoaded &&
            screenPicture?.canSharpen == true &&
            sharpPicture == null &&
            (isSettled || isZoomed)
    val sharpPauseMs = if (shouldSharpen && !isZoomed) SharpPauseMs else 0L
    LaunchedEffect(
        photo.id,
        photo.visibilityEpoch,
        isCurrent,
        shouldSharpen,
        sharpPauseMs,
        screenPicture,
    ) {
        if (!isCurrent) {
            sharpPicture = null
        } else if (shouldSharpen) {
            if (sharpPauseMs > 0L) delay(sharpPauseMs)
            when (
                val result =
                    gallery.picture(
                        photo = latestPhoto,
                        screenLongEdge = screenLongEdge,
                        sharpest = true,
                        priority = true,
                    )
            ) {
                is MediaLoad.Loaded -> sharpPicture = result.value.drawable
                MediaLoad.Unavailable -> {
                    screenPicture = null
                    sharpPicture = null
                    loadedFor = null
                }
                MediaLoad.Failed -> Unit
            }
        }
    }

    Box(modifier.clearAndSetSemantics { contentDescription = spokenLabel(photo) }) {
        val displayed = sharpPicture ?: screenPicture?.drawable
        if (displayed == null) {
            if (failed) {
                ViewerMessage(Strings.couldNotOpen, Modifier.align(Alignment.Center))
            } else {
                Poster(gallery, photo, tileSide, onPosterSize)
            }
        } else {
            AndroidView(::ImageView, Modifier.fillMaxSize()) { view ->
                if (view.drawable !== displayed) {
                    view.setImageDrawable(displayed)
                    (displayed as? AnimatedImageDrawable)?.start()
                }
            }
        }
    }
}

@Composable
internal fun ViewerMessage(text: String, modifier: Modifier) {
    Text(
        text,
        modifier
            .background(MediaShade, CircleShape)
            .padding(horizontal = EnteSpacing.lg, vertical = EnteSpacing.sm),
        style = EnteTypography.body,
    )
}

@Composable
internal fun Poster(
    gallery: LocalGalleryModel,
    photo: Photo,
    side: Int,
    onSize: (PixelSize) -> Unit,
) {
    val poster = remember(photo.id, photo.visibilityEpoch) { gallery.createPoster(photo, side) }
    SideEffect { poster.update(photo) }
    val latestOnSize by rememberUpdatedState(onSize)
    LaunchedEffect(poster.image) {
        poster.image?.let { latestOnSize(PixelSize(it.width, it.height)) }
    }
    Box(
        Modifier.fillMaxSize().drawBehind {
            val image = if (gallery.canDisplayThumbnail(photo)) poster.image else null
            image?.let(::drawFitted)
        }
    )
}

private fun DrawScope.drawFitted(image: ImageBitmap) {
    val scale = minOf(size.width / image.width, size.height / image.height)
    val width = (image.width * scale).roundToInt().coerceAtLeast(1)
    val height = (image.height * scale).roundToInt().coerceAtLeast(1)
    val left = ((size.width - width) / 2f).roundToInt()
    val top = ((size.height - height) / 2f).roundToInt()
    drawImage(image, dstOffset = IntOffset(left, top), dstSize = IntSize(width, height))
}

@Composable
private fun ViewerControls(
    gallery: LocalGalleryModel,
    photo: Photo,
    pictureSize: PixelSize?,
    onTrashConfirmed: (Long) -> Unit,
    close: () -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var details by rememberSaveable { mutableStateOf(false) }
    var failure by remember { mutableStateOf<String?>(null) }
    var pendingTrashId by remember { mutableStateOf<Long?>(null) }
    val confirm =
        rememberLauncherForActivityResult(StartIntentSenderForResult()) { result ->
            val deleted = pendingTrashId
            pendingTrashId = null
            if (result.resultCode == Activity.RESULT_OK && deleted != null) {
                onTrashConfirmed(deleted)
            }
        }
    fun change(action: MediaMutationAction, trashId: Long? = null) {
        scope.launch {
            val request = gallery.confirmation(action, photo)
            if (request == null) {
                failure = Strings.couldNotChange
            } else {
                pendingTrashId = trashId
                confirm.launch(IntentSenderRequest.Builder(request).build())
            }
        }
    }
    Box(Modifier.fillMaxSize()) {
        Row(
            Modifier.fillMaxWidth()
                .background(TopScrim)
                .windowInsetsPadding(
                    barInsets.only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal)
                )
                .padding(horizontal = EnteSpacing.xs)
                .padding(bottom = EnteSpacing.xxl * 2),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            ViewerAction(Icons.AutoMirrored.Outlined.ArrowBack, Strings.back, close)
            Column(Modifier.padding(start = EnteSpacing.xs)) {
                Text(
                    dayLabel(photo.takenAt().toLocalDate(), gallery.today),
                    style = EnteTypography.bodyBold,
                )
                Text(timeLabel(photo, context), style = EnteTypography.mini)
            }
        }
        Row(
            Modifier.align(Alignment.BottomCenter)
                .fillMaxWidth()
                .background(BottomScrim)
                .windowInsetsPadding(
                    barInsets.only(WindowInsetsSides.Bottom + WindowInsetsSides.Horizontal)
                )
                .padding(top = EnteSpacing.xxl * 2)
                .heightIn(min = ActionsHeight),
            horizontalArrangement = Arrangement.SpaceEvenly,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            ViewerAction(Icons.Outlined.Share, Strings.share) { context.share(photo) }
            if (photo.isFavorite) {
                ViewerAction(Icons.Filled.Favorite, Strings.removeFromFavorites) {
                    change(MediaMutationAction.UNMARK_FAVORITE)
                }
            } else {
                ViewerAction(Icons.Outlined.FavoriteBorder, Strings.addToFavorites) {
                    change(MediaMutationAction.MARK_FAVORITE)
                }
            }
            ViewerAction(Icons.Outlined.Info, Strings.details) { details = true }
            ViewerAction(Icons.Outlined.Delete, Strings.moveToTrash) {
                change(MediaMutationAction.MOVE_TO_TRASH, photo.id)
            }
        }
    }
    if (details) Details(photo, pictureSize) { details = false }
    failure?.let { MessageDialog(null, it) { failure = null } }
}

internal val ActionsHeight = 64.dp
private val TopScrim =
    Brush.verticalGradient(
        0f to Color.Black.copy(alpha = .75f),
        .65f to Color.Black.copy(alpha = .45f),
        1f to Color.Transparent,
    )
private val BottomScrim =
    Brush.verticalGradient(
        0f to Color.Transparent,
        .35f to Color.Black.copy(alpha = .45f),
        1f to Color.Black.copy(alpha = .75f),
    )

@Composable
private fun ViewerAction(icon: ImageVector, label: String, onClick: () -> Unit) {
    IconAction(onClick, kind = IconActionKind.OnMedia, size = 48.dp) { Icon(icon, label) }
}

private fun Context.share(photo: Photo) {
    val send =
        Intent(Intent.ACTION_SEND)
            .setType(photo.mimeType ?: if (photo.isVideo) "video/*" else "image/*")
            .putExtra(Intent.EXTRA_STREAM, photo.uri)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    send.clipData = ClipData.newRawUri(null, photo.uri)
    startActivity(Intent.createChooser(send, null))
}

@Composable
private fun Details(photo: Photo, thumbnail: PixelSize?, dismissed: () -> Unit) {
    val context = LocalContext.current
    ModalSheet(Strings.details, dismissed) {
        MenuGroup {
            Column {
                photo.details(timeLabel(photo, context), thumbnail).forEachIndexed {
                    index,
                    (label, value) ->
                    if (index > 0) EnteDivider()
                    PropertyRow(label, value)
                }
            }
        }
    }
}

private fun Photo.details(time: String, thumbnail: PixelSize?) = buildList {
    add(Strings.date to takenAt().format(DateTimeFormatter.ofLocalizedDate(FormatStyle.LONG)))
    add(Strings.time to time)
    name?.let { add(Strings.name to it) }
    if (width != null && height != null) {
        // MediaStore reports the stored pixels, before the photo's rotation is applied.
        val isRotated =
            thumbnail != null && (thumbnail.width > thumbnail.height) != (width > height)
        add(
            Strings.dimensions to
                if (isRotated) Strings.pixels(height, width) else Strings.pixels(width, height)
        )
    }
    durationMs?.let { add(Strings.duration to durationLabel(it)) }
    folder?.let { add(Strings.folder to it.trimEnd('/').ifEmpty { Strings.phoneStorage }) }
    mimeType?.let { add(Strings.type to it) }
}
