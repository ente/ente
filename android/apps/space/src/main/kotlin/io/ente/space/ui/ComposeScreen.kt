package io.ente.space.ui

import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts.PickMultipleVisualMedia
import androidx.activity.result.contract.ActivityResultContracts.PickVisualMedia.ImageAndVideo
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowLeft
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Delete
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.min
import io.ente.components.ActionButton
import io.ente.components.ActionDensity
import io.ente.components.ActionSize
import io.ente.components.ActionVariant
import io.ente.components.ConfirmDialog
import io.ente.components.IconAction
import io.ente.components.IconActionKind
import io.ente.space.ClipEdit
import io.ente.space.ClipSource
import io.ente.space.DraftClip
import io.ente.space.DraftPost
import io.ente.space.Load
import io.ente.space.MediaClips
import io.ente.space.Posting
import io.ente.space.SpaceModel
import io.ente.space.Strings
import io.ente.space.clipSeconds
import io.ente.space.clipTime
import io.ente.space.limits
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

private class ClipSession(val source: ClipSource, val edit: ClipEdit) {
    val result = CompletableDeferred<ClipEdit?>()
}

private val maxPhotos
    get() = limits.maxPostPhotos.toInt()

@Composable
internal fun ComposeScreen(model: SpaceModel, draft: DraftPost) {
    val nav = LocalSpaceNav.current
    val view = LocalView.current
    val focus = LocalFocusManager.current
    val scope = rememberCoroutineScope()
    val density = LocalDensity.current
    val ime = WindowInsets.ime
    val context = LocalContext.current
    val media = remember { MediaClips(context.applicationContext) }
    val chosen = draft.photos
    var editing by remember { mutableStateOf<ClipSession?>(null) }
    var asking by remember { mutableStateOf(false) }
    var preparing by remember { mutableStateOf(false) }
    val sending = draft.posting != Posting.No
    val pager = rememberPagerState { chosen.size }
    val typing by remember(ime, density) { derivedStateOf { ime.getBottom(density) > 0 } }
    val dirty = chosen.isNotEmpty() || draft.caption.isNotBlank()
    val postable = chosen.size in 1..maxPhotos && !preparing && draft.isPrepared
    val showing = pager.currentPage.coerceIn(0, (chosen.size - 1).coerceAtLeast(0))

    suspend fun edited(source: ClipSource, edit: ClipEdit): ClipEdit? {
        val session = ClipSession(source, edit)
        editing = session
        return session.result.await().also { editing = null }
    }

    suspend fun addClip(uri: Uri) {
        val source = media.open(uri)
        if (source == null) {
            nav.say(Strings.clipUnreadable, Ink.ember)
            return
        }
        val edit = edited(source, ClipEdit(source.durationMs)) ?: return
        val cover = media.frame(source, edit.coverMs)
        if (cover == null) nav.say(Strings.clipUnreadable, Ink.ember)
        else draft.add(cover, source, edit)
    }

    fun add(uris: List<Uri>) {
        val room = maxPhotos - chosen.size
        if (uris.size > room) {
            view.warning()
            nav.say(Strings.composeLimit, Ink.ember)
        }
        preparing = true
        scope.launch {
            for (uri in uris.take(room)) {
                if (context.contentResolver.getType(uri).orEmpty().startsWith("video/")) {
                    addClip(uri)
                } else {
                    val photo = withContext(Dispatchers.IO) { postedPhoto(context, uri) }
                    if (photo == null) nav.say(Strings.profilePictureUnreadable, Ink.ember)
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
            if (cover == null) nav.say(Strings.clipUnreadable, Ink.ember)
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
        view.tick()
        scope.launch { pager.scrollToPage(to) }
    }

    fun close() {
        if (dirty && !sending) asking = true else nav.closeComposer()
    }

    val pickSeveral = remember { PickMultipleVisualMedia(maxPhotos) }
    val picker = rememberLauncherForActivityResult(pickSeveral) { add(it) }

    LaunchedEffect(draft.posting) {
        if (draft.posting == Posting.Done) {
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

    Column(
        Modifier.fillMaxSize()
            .screenSurface()
            .statusBarsPadding()
            .navigationBarsPadding()
            .imePadding()
    ) {
        TopBar(
            Icons.Rounded.Close,
            Strings.composeClose,
            onLeave = ::close,
            middle = { BarTitle(Strings.commonNewPost) },
        ) {
            ActionButton(
                if (sending) Strings.composePosting else Strings.composePost,
                onClick = {
                    view.tap()
                    focus.clearFocus()
                    draft.send()
                },
                size = ActionSize.Small,
                density = ActionDensity.Compact,
                enabled = postable,
                loading = sending,
            )
        }

        BoxWithConstraints(
            Modifier.weight(1f)
                .fillMaxWidth()
                .padding(horizontal = SpaceMetrics.margin, vertical = Gap.xs),
            contentAlignment = Alignment.Center,
        ) {
            val aspect = chosen.firstOrNull()?.let { printAspect(photoAspect(it)) } ?: 1.25f
            val width = min(maxWidth, maxHeight * aspect)
            Box(Modifier.size(width, width / aspect).clip(SpaceShape.xl)) {
                if (chosen.isEmpty()) {
                    Column(
                        Modifier.fillMaxSize()
                            .background(Ink.raised)
                            .border(1.dp, Ink.line, SpaceShape.xl)
                            .padding(Gap.xl),
                        verticalArrangement =
                            Arrangement.spacedBy(Gap.sm, Alignment.CenterVertically),
                        horizontalAlignment = Alignment.CenterHorizontally,
                    ) {
                        Text(
                            Strings.composeEmpty,
                            style = SpaceType.title,
                            textAlign = TextAlign.Center,
                        )
                        Text(
                            Strings.composeEmptyHint,
                            style = SpaceType.prose,
                            color = Ink.dust,
                            textAlign = TextAlign.Center,
                        )
                    }
                } else {
                    HorizontalPager(
                        state = pager,
                        modifier = Modifier.fillMaxSize().background(Ink.raised),
                        key = { page -> chosen.getOrNull(page) ?: "page-$page" },
                    ) { page ->
                        val photo = chosen.getOrNull(page)
                        val clip = photo?.let(draft::clip)
                        if (clip != null) {
                            ClipPrint(
                                photo,
                                clip,
                                place = page + 1,
                                count = chosen.size,
                                enabled = !sending && !preparing,
                                onEdit = { editAgain(photo) },
                                onRetry = { draft.prepare(photo) },
                            )
                        } else if (photo != null) {
                            SpacePhoto(
                                photo,
                                Modifier.fillMaxSize(),
                                description = Strings.composePhotoInPost(page + 1, chosen.size),
                            )
                        }
                    }
                    if (chosen.size > 1) {
                        CarouselDots(
                            chosen.size,
                            showing,
                            Modifier.align(Alignment.BottomCenter).padding(bottom = Gap.md),
                        )
                    }
                }
            }
        }

        OrderRow(
            draft = draft,
            waitsFor = draft.unprepared,
            onShow = { scope.launch { pager.animateScrollToPage(it) } },
            count = chosen.size,
            isVideo = chosen.getOrNull(showing)?.let(draft::clip) != null,
            showing = showing,
            enabled = !sending,
            onEarlier = { move(-1) },
            onLater = { move(1) },
            onRemove = {
                chosen.getOrNull(pager.currentPage)?.let {
                    draft.remove(it)
                    view.tick()
                }
            },
        )

        val captionHint = Strings.composeCaptionHint
        Box(Modifier.fillMaxWidth().padding(horizontal = SpaceMetrics.margin, vertical = Gap.md)) {
            if (draft.caption.isEmpty()) Hint(captionHint, SpaceType.proseLarge, Ink.faint)
            BasicTextField(
                value = draft.caption,
                onValueChange = { draft.caption = capped(it) },
                modifier = Modifier.fillMaxWidth().semantics { contentDescription = captionHint },
                enabled = !sending,
                textStyle = SpaceType.proseLarge.copy(color = Ink.paper),
                keyboardOptions =
                    KeyboardOptions(
                        capitalization = KeyboardCapitalization.Sentences,
                        imeAction = ImeAction.Done,
                    ),
                keyboardActions = KeyboardActions(onDone = { focus.clearFocus() }),
                maxLines = 3,
                cursorBrush = SolidColor(Ink.paper),
            )
        }

        AnimatedVisibility(visible = !typing) {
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
                Text(
                    Strings.composeCount(chosen.size, maxPhotos),
                    style = SpaceType.small,
                    color = Ink.dust,
                )
                ActionButton(
                    if (chosen.isEmpty()) Strings.composeChoose else Strings.composeAddMore,
                    onClick = { picker.launch(PickVisualMediaRequest(ImageAndVideo)) },
                    variant = ActionVariant.Secondary,
                    enabled = !sending && !preparing && chosen.size < maxPhotos,
                )
            }
        }
    }

    if (asking) {
        ConfirmDialog(
            Strings.composeDiscardTitle,
            Strings.composeDiscardBody,
            Strings.composeDiscard,
            { asking = false },
            variant = ActionVariant.Critical,
            confirm = nav::closeComposer,
        )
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
                onClickLabel = Strings.clipEdit,
                role = Role.Button,
                onClick = onEdit,
            ),
        contentAlignment = Alignment.Center,
    ) {
        SpacePhoto(
            photo,
            Modifier.fillMaxSize(),
            description = Strings.clipInPost(place, count, seconds),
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
                    LinearProgressIndicator(
                        progress = { clip.progress.coerceIn(0f, 1f) },
                        modifier = Modifier.size(120.dp, 4.dp).clip(CircleShape),
                        color = Ink.paper,
                        trackColor = Ink.line,
                    )
                    Text(
                        Strings.clipPreparing,
                        style = SpaceType.small,
                        color = Ink.onPhoto,
                    )
                } else {
                    Text(
                        clip.problem.orEmpty(),
                        style = SpaceType.label,
                        color = Ink.ember,
                        textAlign = TextAlign.Center,
                    )
                    if (clip.problem == Strings.clipFailed) {
                        ActionButton(
                            Strings.commonTryAgain,
                            onRetry,
                            variant = ActionVariant.Link,
                            size = ActionSize.Small,
                            density = ActionDensity.Compact,
                        )
                    }
                }
            }
        }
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
) {
    val other = draft.photos.indexOf(waitsFor).takeIf { it >= 0 && it != showing }
    val failed = waitsFor?.let(draft::clip)?.load == Load.Failed
    val line =
        when {
            other != null ->
                if (failed) Strings.composeClipFailed(other + 1)
                else Strings.composeClipPreparing(other + 1)
            count == 0 -> Strings.composePick
            count == 1 -> if (isVideo) Strings.composeOneVideo else Strings.composeOnePhoto
            else ->
                if (isVideo) Strings.composeVideoPosition(showing + 1, count)
                else Strings.commonPhotoPosition(showing + 1, count)
        }
    Row(
        Modifier.fillMaxWidth().heightIn(min = 56.dp).padding(horizontal = Gap.md),
        horizontalArrangement = Arrangement.spacedBy(Gap.sm),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        IconAction(onEarlier, kind = IconActionKind.Circular, enabled = enabled && showing > 0) {
            Icon(
                Icons.AutoMirrored.Rounded.KeyboardArrowLeft,
                Strings.composeMoveEarlier,
                Modifier.size(22.dp),
            )
        }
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
        IconAction(
            onLater,
            kind = IconActionKind.Circular,
            enabled = enabled && showing < count - 1,
        ) {
            Icon(
                Icons.AutoMirrored.Rounded.KeyboardArrowRight,
                Strings.composeMoveLater,
                Modifier.size(22.dp),
            )
        }
        IconAction(onRemove, kind = IconActionKind.Circular, enabled = enabled && count > 0) {
            Icon(
                Icons.Rounded.Delete,
                Strings.composeTakeOut,
                Modifier.size(22.dp),
            )
        }
    }
}
