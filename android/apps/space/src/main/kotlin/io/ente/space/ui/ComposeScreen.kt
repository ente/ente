package io.ente.space.ui

import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts.PickMultipleVisualMedia
import androidx.activity.result.contract.ActivityResultContracts.PickVisualMedia.ImageAndVideo
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.SizeTransform
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.FastOutLinearInEasing
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.LocalIndication
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.PagerState
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowLeft
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Delete
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.inset
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.min
import io.ente.space.ClipEdit
import io.ente.space.ClipSource
import io.ente.space.DraftClip
import io.ente.space.DraftPost
import io.ente.space.Load
import io.ente.space.MediaClips
import io.ente.space.Posting
import io.ente.space.R
import io.ente.space.SpaceModel
import io.ente.space.clipSeconds
import io.ente.space.clipTime
import io.ente.space.limits
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

private val SendOff = tween<Float>(250, easing = FastOutLinearInEasing)
private const val EmptyAspect = 1.25f
private val PickedLabels =
    listOf(
        R.string.compose_picked_first,
        R.string.compose_picked_second,
        R.string.compose_picked_third,
        R.string.compose_picked_fourth,
        R.string.compose_picked_fifth,
        R.string.compose_picked_sixth,
        R.string.compose_picked_seventh,
        R.string.compose_picked_eighth,
        R.string.compose_picked_ninth,
        R.string.compose_picked_tenth,
    )

private class ClipSession(val source: ClipSource, val edit: ClipEdit) {
    val result = CompletableDeferred<ClipEdit?>()
}

private val maxPhotos
    get() = limits.maxPostPhotos.toInt()

@Composable
internal fun ComposeScreen(model: SpaceModel, draft: DraftPost) {
    val nav = LocalSpaceNav.current
    val haptics = LocalHaptics.current
    val focus = LocalFocusManager.current
    val scope = rememberCoroutineScope()
    val density = LocalDensity.current
    val ime = WindowInsets.ime

    val context = LocalContext.current
    val media = remember { MediaClips(context.applicationContext) }
    val chosen = draft.photos
    var editing by remember { mutableStateOf<ClipSession?>(null) }
    var asking by remember { mutableStateOf(false) }
    val sending = draft.posting != Posting.No
    var preparing by remember { mutableStateOf(false) }
    var refusals by remember { mutableIntStateOf(0) }
    var limitShown by remember { mutableStateOf(false) }
    val pager = rememberPagerState { chosen.size }
    val sendOff = remember { Animatable(0f) }
    val bump = remember { Animatable(1f) }
    val typing by remember(ime, density) { derivedStateOf { ime.getBottom(density) > 0 } }

    val dirty = chosen.isNotEmpty() || draft.caption.isNotBlank()
    val postable = chosen.size in 1..maxPhotos && !preparing && draft.isPrepared
    val showing = pager.currentPage.coerceIn(0, (chosen.size - 1).coerceAtLeast(0))

    fun toggle(photo: String) {
        if (sending) return
        val at = chosen.indexOf(photo)
        when {
            at >= 0 -> {
                chosen.removeAt(at)
                haptics.tick()
            }
            chosen.size >= maxPhotos -> {
                haptics.warning()
                refusals += 1
            }
            else -> {
                chosen.add(photo)
                haptics.tick()
                scope.launch {
                    bump.snapTo(0.94f)
                    bump.animateTo(1f, SpaceMotion.lively())
                }
                scope.launch { pager.animateScrollToPage(chosen.size - 1) }
            }
        }
    }

    // Null when they would rather not.
    suspend fun edited(source: ClipSource, edit: ClipEdit): ClipEdit? {
        val session = ClipSession(source, edit)
        editing = session
        return session.result.await().also { editing = null }
    }

    suspend fun addClip(uri: Uri) {
        val source = media.open(uri)
        if (source == null) {
            nav.say(R.string.clip_unreadable, Ink.ember)
            return
        }
        val edit = edited(source, ClipEdit(source.durationMs)) ?: return
        val cover = media.frame(source, edit.coverMs)
        if (cover == null) nav.say(R.string.clip_unreadable, Ink.ember)
        else draft.add(cover, source, edit)
    }

    fun add(photos: List<Uri>) {
        val room = maxPhotos - chosen.size
        if (photos.size > room) {
            haptics.warning()
            refusals += 1
        }
        preparing = true
        scope.launch {
            for (uri in photos.take(room)) {
                if (context.contentResolver.getType(uri).orEmpty().startsWith("video/")) {
                    addClip(uri)
                } else {
                    val photo = withContext(Dispatchers.IO) { postedPhoto(context, uri) }
                    if (photo == null) nav.say(R.string.profile_picture_unreadable, Ink.ember)
                    else draft.add(photo)
                }
            }
            preparing = false
        }
    }

    fun editAgain(id: String) {
        val clip = draft.clip(id) ?: return
        scope.launch {
            val edit = edited(clip.source, clip.edit)
            if (edit == null || edit == clip.edit) return@launch
            val cover = media.frame(clip.source, edit.coverMs)
            if (cover == null) nav.say(R.string.clip_unreadable, Ink.ember)
            else draft.edit(id, cover, edit)
        }
    }

    fun move(step: Int) {
        val from = pager.currentPage
        val to = from + step
        if (sending || from !in chosen.indices || to !in chosen.indices) return
        val moving = chosen[from]
        chosen[from] = chosen[to]
        chosen[to] = moving
        haptics.tick()
        scope.launch { pager.scrollToPage(to) }
    }

    fun removeShowing() {
        val at = pager.currentPage
        if (sending || at !in chosen.indices) return
        draft.remove(chosen[at])
        haptics.tick()
    }

    fun publish() {
        if (sending || !postable) return
        haptics.tap()
        focus.clearFocus()
        draft.send()
    }

    fun close() {
        when {
            dirty && !sending -> asking = true
            else -> nav.closeComposer()
        }
    }

    val pickSeveral = remember { PickMultipleVisualMedia(maxPhotos) }
    val picker = rememberLauncherForActivityResult(pickSeveral) { add(it) }

    LaunchedEffect(refusals) {
        if (refusals > 0) {
            limitShown = true
            delay(2600)
            limitShown = false
        }
    }

    LaunchedEffect(draft.posting) {
        if (draft.posting == Posting.Done) {
            sendOff.animateTo(1f, SendOff)
            nav.posted(draft, model.posts.firstOrNull(model::isMine)?.id)
        }
    }

    BackHandler(enabled = dirty && !sending && !asking) { close() }
    DisposableEffect(Unit) { onDispose { nav.leave(draft) } }

    val session = editing
    if (session != null) {
        key(session) {
            ClipEditor(
                session.source,
                session.edit,
                onDone = { session.result.complete(it) },
                onCancel = { session.result.complete(null) },
            )
        }
        return
    }

    Box(Modifier.screenSurface().statusBarsPadding().navigationBarsPadding().imePadding()) {
        Column(Modifier.fillMaxSize()) {
            TopBar(
                Icons.Rounded.Close,
                stringResource(R.string.compose_close),
                onLeave = { close() },
                middle = { BarTitle(stringResource(R.string.common_new_post)) },
            ) {
                SpaceButton(
                    stringResource(
                        if (sending) R.string.compose_posting else R.string.compose_post
                    ),
                    onClick = { publish() },
                    modifier = Modifier.height(48.dp),
                    enabled = postable,
                    container = Ink.accent,
                    ink = Ink.onAccent,
                    busy = sending,
                )
            }

            DraftPreview(
                draft = draft,
                enabled = !sending && !preparing,
                pager = pager,
                onEdit = { editAgain(it) },
                lift = { sendOff.value },
                bump = { bump.value },
                modifier =
                    Modifier.weight(1f)
                        .fillMaxWidth()
                        .padding(horizontal = SpaceMetrics.margin, vertical = Gap.xs),
            )

            OrderRow(
                waitsFor = draft.unprepared,
                draft = draft,
                onShow = { scope.launch { pager.animateScrollToPage(it) } },
                count = chosen.size,
                isVideo = chosen.getOrNull(showing)?.let(draft::clip) != null,
                showing = showing,
                enabled = !sending,
                onEarlier = { move(-1) },
                onLater = { move(1) },
                onRemove = { removeShowing() },
            )

            Box(
                Modifier.fillMaxWidth().padding(horizontal = SpaceMetrics.margin, vertical = Gap.md)
            ) {
                val captionHint = stringResource(R.string.compose_caption_hint)
                if (draft.caption.isEmpty()) {
                    Hint(captionHint, SpaceType.proseLarge, Ink.faint)
                }
                BasicTextField(
                    value = draft.caption,
                    onValueChange = { draft.caption = capped(it) },
                    modifier =
                        Modifier.fillMaxWidth().semantics { contentDescription = captionHint },
                    enabled = !sending,
                    textStyle = SpaceType.proseLarge.copy(color = Ink.paper),
                    keyboardOptions =
                        KeyboardOptions(
                            capitalization = KeyboardCapitalization.Sentences,
                            imeAction = ImeAction.Done,
                        ),
                    keyboardActions = KeyboardActions(onDone = { focus.clearFocus() }),
                    maxLines = 3,
                    cursorBrush = SolidColor(Ink.accent),
                )
            }

            AnimatedVisibility(visible = !typing) {
                PickPhotos(
                    count = chosen.size,
                    limitShown = limitShown,
                    enabled = !sending && !preparing && chosen.size < maxPhotos,
                    onPick = { picker.launch(PickVisualMediaRequest(ImageAndVideo)) },
                )
            }
        }
    }

    if (asking) {
        AlertDialog(
            onDismissRequest = { asking = false },
            confirmButton = {
                TextButton(
                    onClick = {
                        asking = false
                        nav.closeComposer()
                    }
                ) {
                    Text(
                        stringResource(R.string.compose_discard),
                        style = SpaceType.label,
                        color = Ink.ember,
                    )
                }
            },
            dismissButton = {
                TextButton(onClick = { asking = false }) {
                    Text(
                        stringResource(R.string.compose_keep_editing),
                        style = SpaceType.label,
                        color = Ink.paper,
                    )
                }
            },
            title = {
                Text(stringResource(R.string.compose_discard_title), style = SpaceType.title)
            },
            text = { Text(stringResource(R.string.compose_discard_body), style = SpaceType.prose) },
            containerColor = Ink.lifted,
            titleContentColor = Ink.paper,
            textContentColor = Ink.dust,
        )
    }
}

@Composable
private fun DraftPreview(
    draft: DraftPost,
    enabled: Boolean,
    pager: PagerState,
    onEdit: (String) -> Unit,
    lift: () -> Float,
    bump: () -> Float,
    modifier: Modifier = Modifier,
) {
    val chosen = draft.photos
    val first = chosen.firstOrNull()
    val aspect by
        animateFloatAsState(
            if (first == null) EmptyAspect else printAspect(photoAspect(first)),
            SpaceMotion.settle(),
            label = "draftAspect",
        )
    BoxWithConstraints(modifier, contentAlignment = Alignment.Center) {
        val width = min(maxWidth, maxHeight * aspect)
        Box(
            Modifier.size(width, width / aspect)
                .graphicsLayer {
                    val t = lift()
                    val scale = bump() * (1f - 0.5f * t)
                    scaleX = scale
                    scaleY = scale
                    translationY = -260.dp.toPx() * t
                    rotationZ = -5f * t
                    alpha = 1f - 0.7f * t
                }
                .clip(SpaceShape.xl)
        ) {
            if (chosen.isEmpty()) {
                EmptyPrint(Modifier.fillMaxSize())
            } else {
                HorizontalPager(
                    state = pager,
                    modifier = Modifier.fillMaxSize().background(Ink.raised),
                    key = { page -> chosen.getOrNull(page) ?: "page $page" },
                ) { page ->
                    val photo = chosen.getOrNull(page)
                    val clip = photo?.let(draft::clip)
                    if (clip != null) {
                        ClipPrint(
                            photo,
                            clip,
                            place = page + 1,
                            count = chosen.size,
                            enabled = enabled,
                            onEdit = { onEdit(photo) },
                            onRetry = { draft.prepare(photo) },
                        )
                    } else if (photo != null) {
                        SpacePhoto(
                            photo,
                            Modifier.fillMaxSize(),
                            description =
                                stringResource(
                                    R.string.compose_photo_in_post,
                                    page + 1,
                                    chosen.size,
                                ),
                        )
                    }
                }
                if (chosen.size > 1) {
                    CarouselDots(
                        chosen.size,
                        pager.currentPage.coerceIn(0, chosen.size - 1),
                        Modifier.align(Alignment.BottomCenter).padding(bottom = Gap.md),
                    )
                }
            }
        }
    }
}

@Composable
private fun ClipPrint(
    photo: String,
    clip: DraftClip,
    place: Int,
    count: Int,
    enabled: Boolean,
    onEdit: () -> Unit,
    onRetry: () -> Unit,
) {
    val seconds = clipSeconds(clip.edit.lengthMs)
    Box(
        Modifier.fillMaxSize()
            .clickable(
                enabled = enabled,
                onClickLabel = stringResource(R.string.clip_edit),
                role = Role.Button,
                onClick = onEdit,
            ),
        contentAlignment = Alignment.Center,
    ) {
        SpacePhoto(
            photo,
            Modifier.fillMaxSize(),
            description =
                pluralStringResource(R.plurals.clip_in_post, seconds, place, count, seconds),
        )
        Row(
            Modifier.align(Alignment.TopStart).padding(Gap.md).clearAndSetSemantics {},
            horizontalArrangement = Arrangement.spacedBy(Gap.xs),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            VideoBadge()
            Text(
                clipTime(clip.edit.lengthMs),
                modifier =
                    Modifier.clip(CircleShape)
                        .background(Ink.scrim)
                        .padding(horizontal = Gap.sm, vertical = Gap.xs),
                style = SpaceType.small,
                color = Ink.onPhoto,
            )
        }
        if (clip.load != Load.Ready) {
            Column(
                Modifier.padding(Gap.lg).clip(SpaceShape.md).background(Ink.shade).padding(Gap.lg),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(Gap.md),
            ) {
                if (clip.load == Load.Loading) {
                    Squiggle(
                        Modifier.size(120.dp, 14.dp),
                        color = Ink.accent,
                        progress = clip.progress,
                    )
                    Text(
                        stringResource(R.string.clip_preparing),
                        style = SpaceType.small,
                        color = Ink.onPhoto,
                    )
                } else {
                    Text(
                        stringResource(clip.problem),
                        style = SpaceType.label,
                        color = Ink.ember,
                        textAlign = TextAlign.Center,
                    )
                    if (clip.problem == R.string.clip_failed)
                        TextAction(stringResource(R.string.common_try_again), onRetry)
                }
            }
        }
    }
}

@Composable
private fun EmptyPrint(modifier: Modifier = Modifier) {
    Column(
        modifier
            .drawBehind {
                val line = 2.dp.toPx()
                val corner = Corner.xl.toPx() - line / 2f
                inset(line / 2f) {
                    drawRoundRect(
                        color = Ink.faint,
                        cornerRadius = CornerRadius(corner, corner),
                        style =
                            Stroke(
                                width = line,
                                pathEffect =
                                    PathEffect.dashPathEffect(
                                        floatArrayOf(10.dp.toPx(), 8.dp.toPx())
                                    ),
                            ),
                    )
                }
            }
            .padding(Gap.xl),
        verticalArrangement = Arrangement.spacedBy(Gap.sm, Alignment.CenterVertically),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Text(
            stringResource(R.string.compose_empty),
            style = SpaceType.title,
            textAlign = TextAlign.Center,
        )
        Text(
            stringResource(R.string.compose_empty_hint),
            style = SpaceType.prose,
            color = Ink.dust,
            textAlign = TextAlign.Center,
        )
    }
}

@Composable
private fun OrderRow(
    draft: DraftPost,
    waitsFor: String?,
    onShow: (Int) -> Unit,
    count: Int,
    isVideo: Boolean,
    showing: Int,
    enabled: Boolean,
    onEarlier: () -> Unit,
    onLater: () -> Unit,
    onRemove: () -> Unit,
    modifier: Modifier = Modifier,
) {
    // Why Post is off, when that is about a clip on another page.
    val other = draft.photos.indexOf(waitsFor).takeIf { it >= 0 && it != showing }
    val failed = waitsFor?.let(draft::clip)?.load == Load.Failed
    val line =
        when {
            other != null ->
                stringResource(
                    if (failed) R.string.compose_clip_failed else R.string.compose_clip_preparing,
                    other + 1,
                )
            count == 0 -> stringResource(R.string.compose_pick)
            count == 1 ->
                stringResource(
                    if (isVideo) R.string.compose_one_video else R.string.compose_one_photo
                )
            else ->
                stringResource(
                    if (isVideo) R.string.compose_video_position
                    else R.string.common_photo_position,
                    showing + 1,
                    count,
                )
        }
    Row(
        modifier.fillMaxWidth().heightIn(min = 56.dp).padding(horizontal = Gap.md),
        horizontalArrangement = Arrangement.spacedBy(Gap.sm),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        OrderButton(
            Icons.AutoMirrored.Rounded.KeyboardArrowLeft,
            stringResource(R.string.compose_move_earlier),
            enabled && showing > 0,
            onEarlier,
        )
        Text(
            line,
            modifier =
                Modifier.weight(1f)
                    .then(
                        if (other == null) Modifier
                        else Modifier.clip(CircleShape).clickable { onShow(other) }
                    )
                    .padding(vertical = Gap.sm),
            style = SpaceType.label,
            color = if (other != null && failed) Ink.ember else Ink.dust,
            textAlign = TextAlign.Center,
            maxLines = 2,
        )
        OrderButton(
            Icons.AutoMirrored.Rounded.KeyboardArrowRight,
            stringResource(R.string.compose_move_later),
            enabled && showing < count - 1,
            onLater,
        )
        OrderButton(
            Icons.Rounded.Delete,
            stringResource(R.string.compose_take_out),
            enabled && count > 0,
            onRemove,
        )
    }
}

@Composable
private fun OrderButton(
    icon: ImageVector,
    description: String,
    enabled: Boolean,
    onClick: () -> Unit,
) {
    val source = remember { MutableInteractionSource() }
    val tint by animateColorAsState(if (enabled) Ink.paper else Ink.faint, label = "orderTint")
    val fill by animateColorAsState(if (enabled) Ink.lifted else Ink.raised, label = "orderFill")
    Box(
        Modifier.size(48.dp)
            .pressScale(source, 0.88f)
            .clip(CircleShape)
            .background(fill)
            .clickable(
                interactionSource = source,
                indication = LocalIndication.current,
                enabled = enabled,
                role = Role.Button,
                onClick = onClick,
            ),
        contentAlignment = Alignment.Center,
    ) {
        Icon(icon, contentDescription = description, modifier = Modifier.size(24.dp), tint = tint)
    }
}

@Composable
private fun PickPhotos(count: Int, limitShown: Boolean, enabled: Boolean, onPick: () -> Unit) {
    Column(
        Modifier.fillMaxWidth()
            .padding(
                start = SpaceMetrics.margin,
                top = Gap.sm,
                end = SpaceMetrics.margin,
                bottom = Gap.md,
            ),
        horizontalAlignment = Alignment.End,
        verticalArrangement = Arrangement.spacedBy(Gap.sm),
    ) {
        PhotoCount(count, limitShown)
        SpaceButton(
            stringResource(if (count == 0) R.string.compose_choose else R.string.compose_add_more),
            onPick,
            Modifier.fillMaxWidth(),
            enabled = enabled,
            container = Ink.lifted,
            ink = Ink.paper,
            icon = Icons.Rounded.Add,
        )
    }
}

@Composable
private fun PhotoCount(count: Int, limitShown: Boolean) {
    AnimatedContent(
        targetState = limitShown,
        transitionSpec = { (fadeIn() togetherWith fadeOut()).using(SizeTransform(clip = false)) },
        contentAlignment = Alignment.CenterEnd,
        label = "limit",
    ) { refused ->
        Text(
            if (refused) stringResource(R.string.compose_limit)
            else stringResource(R.string.compose_count, count, maxPhotos),
            style = SpaceType.small,
            color = if (refused) Ink.ember else Ink.dust,
        )
    }
}
