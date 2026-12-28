package io.ente.space.ui

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.PressInteraction
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.staggeredgrid.LazyStaggeredGridState
import androidx.compose.foundation.lazy.staggeredgrid.LazyVerticalStaggeredGrid
import androidx.compose.foundation.lazy.staggeredgrid.StaggeredGridCells
import androidx.compose.foundation.lazy.staggeredgrid.StaggeredGridItemSpan
import androidx.compose.foundation.lazy.staggeredgrid.items
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Favorite
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.layout
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import io.ente.space.Load
import io.ente.space.R
import io.ente.space.SpaceModel
import io.ente.space.SpacePerson
import io.ente.space.SpacePost
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.flow.filter
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch

private const val CaughtUpKey = "caught-up"
private const val PagingReach = 6
private var caughtUpDrawn = false
private val CaughtUpDraw = tween<Float>(720)

private val SpacePost.isShowable: Boolean
    get() = !unavailable && images.isNotEmpty()

@Composable
fun WallScreen(model: SpaceModel) {
    val nav = LocalSpaceNav.current
    val me = model.me
    val posts = model.posts
    val only = nav.wallPerson
    val mine = only == me.id
    val shown =
        when {
            only == null -> posts
            mine -> model.ownPosts
            else -> posts.filter { it.author.id == only }
        }
    val fresh = shown.filter { it.isNew && it.isShowable }
    val earlier = shown.filterNot { it.isNew && it.isShowable }
    val people =
        remember(posts, me) {
            posts.map { it.author }.distinctBy { it.id }.filterNot { it.id == me.id } + me
        }
    val topInset = WindowInsets.statusBars.asPaddingValues().calculateTopPadding()
    val bottomInset = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()
    var dropId by remember { mutableStateOf<String?>(null) }

    LaunchedEffect(nav.droppedPostId) {
        val id = nav.droppedPostId
        if (id != null) {
            if (nav.wallPerson != null && nav.wallPerson != me.id) nav.wallPerson = null
            dropId = id
            nav.wallGrid.scrollToItem(0)
            nav.droppedPostId = null
        }
    }

    LaunchedEffect(mine) { if (mine) model.openOwnPosts() }
    val hasMore = if (mine) model.ownPostsCursor != null else model.hasMore
    val moreLoad = if (mine) model.moreOwnLoad else model.moreLoad
    val loadMore = if (mine) model::loadMoreOwnPosts else model::loadMore
    // Counts what is shown. With only one person's posts, a page without any ends the search.
    LaunchedEffect(shown.size, only, hasMore, moreLoad == Load.Failed) {
        if (moreLoad != Load.Failed) {
            snapshotFlow { nav.wallGrid.isNearEnd() }.filter { it }.collect { loadMore() }
        }
    }

    Box(Modifier.fillMaxSize()) {
        LazyVerticalStaggeredGrid(
            columns = StaggeredGridCells.Fixed(2),
            modifier = Modifier.fillMaxSize(),
            state = nav.wallGrid,
            contentPadding =
                PaddingValues(
                    start = SpaceMetrics.margin,
                    top = topInset + Gap.sm,
                    end = SpaceMetrics.margin,
                    bottom = bottomInset + SpaceMetrics.barClearance,
                ),
            verticalItemSpacing = Gap.md,
            horizontalArrangement = Arrangement.spacedBy(Gap.md),
        ) {
            item(key = "header", span = StaggeredGridItemSpan.FullLine) { WallHeader(model, only) }
            if (posts.isNotEmpty()) {
                item(key = "people", span = StaggeredGridItemSpan.FullLine) {
                    PeopleRail(model, people, modifier = Modifier.bleed(SpaceMetrics.margin))
                }
            }
            items(fresh, key = { "post-${it.id}" }, span = { StaggeredGridItemSpan.FullLine }) {
                post ->
                HeroCard(
                    model,
                    post,
                    dropping = post.id == dropId || post.id == nav.droppedPostId,
                    onDropped = { dropId = null },
                    modifier = Modifier.animateItem(),
                )
            }
            if (fresh.isNotEmpty()) {
                item(key = CaughtUpKey, span = StaggeredGridItemSpan.FullLine) {
                    CaughtUpLine(
                        hasEarlier = earlier.isNotEmpty(),
                        modifier = Modifier.animateItem(),
                    )
                }
            }
            items(earlier, key = { "post-${it.id}" }) { post ->
                if (post.isShowable) {
                    WallTile(model, post, modifier = Modifier.animateItem())
                } else {
                    GoneTile(model, post, modifier = Modifier.animateItem())
                }
            }
            if (hasMore && (moreLoad == Load.Failed || only != null)) {
                item(key = "more", span = StaggeredGridItemSpan.FullLine) {
                    if (moreLoad == Load.Failed) {
                        LoadNote(moreLoad, R.string.wall_more_failed, onRetry = loadMore)
                    } else {
                        Box(Modifier.padding(Gap.md), contentAlignment = Alignment.Center) {
                            TextAction(stringResource(R.string.wall_more), loadMore)
                        }
                    }
                }
            }
            if (shown.isEmpty()) {
                item(key = "empty", span = StaggeredGridItemSpan.FullLine) {
                    if (mine && model.ownPostsLoad != Load.Ready) {
                        LoadNote(
                            model.ownPostsLoad,
                            R.string.wall_own_failed,
                            onRetry = model::openOwnPosts,
                        )
                    } else {
                        EmptyWall(model, only, modifier = Modifier.animateItem())
                    }
                }
            }
        }
        Box(
            Modifier.fillMaxWidth()
                .height(topInset + 20.dp)
                .background(
                    Brush.verticalGradient(
                        listOf(Ink.canvas.copy(alpha = 0.92f), Color.Transparent)
                    )
                )
        )
    }
}

@Composable
private fun WallHeader(model: SpaceModel, only: String?) {
    val nav = LocalSpaceNav.current
    val fresh = model.posts.count { it.isNew && it.isShowable && !model.isMine(it) }
    val person = only?.let { id -> model.posts.firstOrNull { it.author.id == id }?.author }
    val line =
        when {
            only == model.me.id -> stringResource(R.string.wall_only_you)
            person != null -> stringResource(R.string.wall_only_person, model.plainName(person))
            fresh == 0 -> stringResource(R.string.wall_nothing_new)
            else -> pluralStringResource(R.plurals.wall_fresh, fresh, fresh)
        }
    val profile = stringResource(R.string.profile_title)
    LargeTitle(stringResource(R.string.app_name), line) {
        SpaceIconButton(
            SpaceIcons.Widgets,
            stringResource(R.string.wall_widgets),
            onClick = { nav.openWidgetStudio() },
        )
        val source = remember { MutableInteractionSource() }
        PersonFace(
            model.me,
            48.dp,
            Modifier.pressScale(source, 0.9f)
                .clickable(
                    interactionSource = source,
                    indication = null,
                    role = Role.Button,
                    onClickLabel = profile,
                ) {
                    nav.profile = true
                }
                .semantics { contentDescription = profile },
        )
    }
}

@Composable
private fun PeopleRail(
    model: SpaceModel,
    people: List<SpacePerson>,
    modifier: Modifier = Modifier,
) {
    val nav = LocalSpaceNav.current
    val haptics = LocalHaptics.current
    val chosen = nav.wallPerson
    LazyRow(
        modifier.fillMaxWidth(),
        contentPadding = PaddingValues(horizontal = Gap.md),
        horizontalArrangement = Arrangement.spacedBy(Gap.hair),
    ) {
        items(people, key = { it.id }) { person ->
            val selected = person.id == chosen
            RailFace(
                person,
                name =
                    if (person.id == model.me.id) stringResource(R.string.common_you)
                    else person.name,
                handle = person.username.takeIf { model.isNamesake(person) },
                selected = selected,
                dimmed = chosen != null && !selected,
                hasNew =
                    person.id != model.me.id &&
                        model.posts.any { it.isNew && it.isShowable && it.author.id == person.id },
                onClick = {
                    haptics.tick()
                    nav.wallPerson = if (selected) null else person.id
                },
            )
        }
    }
}

@Composable
private fun RailFace(
    person: SpacePerson,
    name: String,
    handle: String?,
    selected: Boolean,
    dimmed: Boolean,
    hasNew: Boolean,
    onClick: () -> Unit,
) {
    val scale by
        animateFloatAsState(if (selected) 1.1f else 1f, SpaceMotion.pop(), label = "railScale")
    val fade by
        animateFloatAsState(if (dimmed) 0.42f else 1f, SpaceMotion.settle(), label = "railFade")
    val new = stringResource(R.string.wall_new)
    Column(
        Modifier.width(80.dp)
            .clip(SpaceShape.lg)
            .selectable(selected = selected, role = Role.Tab, onClick = onClick)
            .padding(vertical = Gap.sm)
            .graphicsLayer { alpha = fade },
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        PersonFace(
            person,
            56.dp,
            modifier =
                Modifier.graphicsLayer {
                        scaleX = scale
                        scaleY = scale
                    }
                    .semantics { if (hasNew) contentDescription = new },
            ring = if (hasNew) Ink.paper else Color.Transparent,
        )
        Text(
            name,
            modifier = Modifier.padding(top = Gap.xs),
            style = SpaceType.small,
            color = if (selected) Ink.paper else Ink.dust,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
        if (handle != null) {
            Text(
                "@$handle",
                style = SpaceType.tiny,
                color = Ink.faint,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun HeroCard(
    model: SpaceModel,
    post: SpacePost,
    dropping: Boolean,
    onDropped: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val nav = LocalSpaceNav.current
    val haptics = LocalHaptics.current
    val mine = model.isMine(post)
    val bursts = remember { HeartBursts() }
    val source = remember { MutableInteractionSource() }
    val pager = rememberPagerState { post.images.size }
    val page by remember { derivedStateOf { pager.currentPage } }
    val aspect = printAspect(photoAspect(post.images.first(), post.aspect))
    val overlay by
        animateFloatAsState(
            if (nav.postId == post.id) 0f else 1f,
            SpaceMotion.quick(),
            label = "heroOverlay",
        )
    val fall = remember { Animatable(if (dropping) 0f else 1f) }
    val landed by rememberUpdatedState(onDropped)
    val love: (Offset) -> Unit = { at ->
        if (!mine) {
            if (!post.liked) model.toggleLike(post.id)
            bursts.pop(at)
            haptics.heart()
        }
    }

    LaunchedEffect(dropping) {
        if (dropping) {
            fall.snapTo(0f)
            delay(200)
            launch {
                delay(170)
                haptics.success()
            }
            fall.animateTo(1f, SpaceMotion.toss())
            landed()
        }
    }
    if (post.images.size > 1) {
        LaunchedEffect(pager) {
            snapshotFlow { pager.currentPage }.drop(1).collect { haptics.tick() }
        }
    }

    Column(modifier.fillMaxWidth().falling { fall.value }) {
        Box(
            Modifier.fillMaxWidth()
                .aspectRatio(aspect)
                .pressScale(source, 0.98f)
                .photoTaps(
                    source,
                    postLabel(model, post),
                    onOpen = { nav.openPost(post.id, model, pager.currentPage) },
                    onLove = love,
                )
        ) {
            Box(Modifier.matchParentSize().sharedPhoto(post.id).clip(SpaceShape.xl)) {
                if (post.images.size > 1) {
                    HorizontalPager(state = pager, modifier = Modifier.fillMaxSize()) { index ->
                        SpacePhoto(post.images[index], Modifier.fillMaxSize())
                    }
                } else {
                    SpacePhoto(post.images.first(), Modifier.fillMaxSize())
                }
            }
            HeroOverlay(post, page, Modifier.matchParentSize().graphicsLayer { alpha = overlay }) {
                PersonName(post.author, model, modifier = Modifier.weight(1f))
            }
            HeartBurstLayer(bursts, Modifier.matchParentSize())
        }
        HeroFooter(post.caption) {
            if (mine) OwnLikes(post.likes)
            else LikeButton(post.liked, 0, onToggle = { model.toggleLike(post.id) })
        }
    }
}

// A new print drops onto the wall from above, a little askew.
private fun Modifier.falling(rest: () -> Float): Modifier = graphicsLayer {
    val away = 1f - rest()
    val grow = 1f + 0.12f * away
    translationY = -160.dp.toPx() * away
    rotationZ = -5f * away
    scaleX = grow
    scaleY = grow
    alpha = (rest() * 4f).coerceIn(0f, 1f)
}

@Composable
private fun HeroOverlay(
    post: SpacePost,
    page: Int,
    modifier: Modifier = Modifier,
    name: @Composable RowScope.() -> Unit,
) {
    Box(modifier.clip(SpaceShape.xl)) {
        Box(
            Modifier.align(Alignment.BottomCenter)
                .fillMaxWidth()
                .height(104.dp)
                .background(Brush.verticalGradient(listOf(Color.Transparent, Ink.shade)))
        )
        Row(
            Modifier.align(Alignment.BottomStart).fillMaxWidth().padding(Gap.md),
            horizontalArrangement = Arrangement.spacedBy(Gap.sm),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            PersonFace(post.author, 38.dp)
            name()
            Text(
                shortAge(post),
                style = SpaceType.label,
                color = Ink.onPhoto,
            )
        }
        Row(
            Modifier.align(Alignment.TopEnd).padding(Gap.md),
            horizontalArrangement = Arrangement.spacedBy(Gap.xs),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (post.images[page] in post.videos) VideoBadge()
            if (post.images.size > 1) CarouselDots(post.images.size, page)
        }
    }
}

@Composable
private fun HeroFooter(caption: String, likes: @Composable () -> Unit) {
    Row(
        Modifier.fillMaxWidth().padding(start = Gap.sm, top = Gap.md, bottom = Gap.md),
        horizontalArrangement = Arrangement.spacedBy(Gap.md),
        verticalAlignment = Alignment.Top,
    ) {
        if (caption.isNotBlank()) {
            Text(
                caption,
                modifier = Modifier.weight(1f).padding(top = Gap.sm),
                style = SpaceType.proseLarge,
            )
        } else {
            Spacer(Modifier.weight(1f))
        }
        likes()
    }
}

@Composable
private fun OwnLikes(count: Int, modifier: Modifier = Modifier) {
    if (count > 0) {
        val description = pluralStringResource(R.plurals.common_likes, count, count)
        Row(
            modifier.height(48.dp).padding(horizontal = Gap.xs).semantics(mergeDescendants = true) {
                contentDescription = description
            },
            horizontalArrangement = Arrangement.spacedBy(Gap.xs),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(
                Icons.Rounded.Favorite,
                contentDescription = null,
                modifier = Modifier.size(18.dp),
                tint = Ink.ember,
            )
            Text(count.toString(), style = SpaceType.label, color = Ink.dust)
        }
    }
}

@Composable
private fun CaughtUpLine(hasEarlier: Boolean, modifier: Modifier = Modifier) {
    val nav = LocalSpaceNav.current
    val haptics = LocalHaptics.current
    val drawn = remember { Animatable(if (caughtUpDrawn) 1f else 0f) }
    LaunchedEffect(Unit) {
        if (!caughtUpDrawn) {
            snapshotFlow { nav.wallGrid.shows(CaughtUpKey) }.first { seen -> seen }
            caughtUpDrawn = true
            haptics.success()
            drawn.animateTo(1f, CaughtUpDraw)
        }
    }
    Column(
        modifier.fillMaxWidth().padding(top = Gap.lg, bottom = Gap.sm),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Squiggle(
            Modifier.size(width = 120.dp, height = 14.dp),
            color = Ink.paper,
            progress = drawn.value,
        )
        Text(
            stringResource(R.string.wall_caught_up),
            modifier = Modifier.padding(top = Gap.lg).graphicsLayer { alpha = drawn.value },
            style = SpaceType.title,
        )
        if (hasEarlier) {
            Text(
                stringResource(R.string.wall_earlier),
                modifier = Modifier.padding(top = Gap.xs),
                style = SpaceType.label,
                color = Ink.dust,
            )
        }
    }
}

@Composable
private fun WallTile(model: SpaceModel, post: SpacePost, modifier: Modifier = Modifier) {
    val nav = LocalSpaceNav.current
    val haptics = LocalHaptics.current
    val mine = model.isMine(post)
    val bursts = remember { HeartBursts() }
    val source = remember { MutableInteractionSource() }
    val first = post.images.first()
    val overlay by
        animateFloatAsState(
            if (nav.postId == post.id) 0f else 1f,
            SpaceMotion.quick(),
            label = "tileOverlay",
        )
    val love: (Offset) -> Unit = { at ->
        if (!mine) {
            if (!post.liked) model.toggleLike(post.id)
            bursts.pop(at)
            haptics.heart()
        }
    }
    Box(
        modifier
            .fillMaxWidth()
            .aspectRatio(printAspect(photoAspect(first, post.aspect)))
            .pressScale(source)
            .photoTaps(
                source,
                postLabel(model, post),
                onOpen = { nav.openPost(post.id, model) },
                onLove = love,
            )
    ) {
        SpacePhoto(first, Modifier.matchParentSize().sharedPhoto(post.id).clip(SpaceShape.xl))
        TileMarks(
            post,
            chipName(model, post.author),
            Modifier.matchParentSize().graphicsLayer { alpha = overlay },
        )
        HeartBurstLayer(bursts, Modifier.matchParentSize())
    }
}

@Composable
internal fun TileMarks(post: SpacePost, name: String, modifier: Modifier = Modifier) {
    Box(modifier) {
        Row(
            Modifier.align(Alignment.BottomStart)
                .padding(Gap.sm)
                .clip(CircleShape)
                .background(Ink.scrim)
                .padding(start = Gap.hair, top = Gap.hair, end = Gap.sm, bottom = Gap.hair),
            horizontalArrangement = Arrangement.spacedBy(Gap.xs),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            PersonFace(post.author, 24.dp)
            Text(
                name,
                style = SpaceType.label,
                color = Ink.onPhoto,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
        if (post.images.first() in post.videos) {
            VideoBadge(Modifier.align(Alignment.TopEnd).padding(Gap.sm))
        } else if (post.images.size > 1) {
            TileGlyph(
                SpaceIcons.Album,
                pluralStringResource(R.plurals.wall_photos, post.images.size, post.images.size),
                Ink.onPhoto,
                modifier = Modifier.align(Alignment.TopEnd).padding(Gap.sm),
            )
        }
        AnimatedVisibility(
            visible = post.liked,
            modifier = Modifier.align(Alignment.BottomEnd).padding(Gap.sm),
            enter = scaleIn(SpaceMotion.pop()) + fadeIn(),
            exit = scaleOut() + fadeOut(),
        ) {
            TileGlyph(Icons.Rounded.Favorite, stringResource(R.string.common_liked), Ink.ember)
        }
    }
}

@Composable
private fun TileGlyph(
    icon: ImageVector,
    description: String,
    tint: Color,
    modifier: Modifier = Modifier,
) {
    Box(
        modifier.size(28.dp).clip(CircleShape).background(Ink.scrim),
        contentAlignment = Alignment.Center,
    ) {
        Icon(icon, contentDescription = description, modifier = Modifier.size(16.dp), tint = tint)
    }
}

@Composable
private fun GoneTile(model: SpaceModel, post: SpacePost, modifier: Modifier = Modifier) {
    val nav = LocalSpaceNav.current
    val haptics = LocalHaptics.current
    Column(
        modifier
            .fillMaxWidth()
            .aspectRatio(1.1f)
            .clip(SpaceShape.xl)
            .background(Ink.raised)
            .border(1.dp, Ink.line, SpaceShape.xl)
            .clickable(onClickLabel = stringResource(R.string.wall_check_post)) {
                haptics.warning()
                nav.say(R.string.common_post_gone, Ink.dust)
            }
            .padding(Gap.lg),
        verticalArrangement = Arrangement.SpaceBetween,
    ) {
        PersonFace(post.author, 34.dp, modifier = Modifier.graphicsLayer { alpha = 0.5f })
        Column {
            Text(stringResource(R.string.wall_gone), style = SpaceType.label, color = Ink.dust)
            Text(
                stringResource(
                    R.string.wall_gone_by,
                    model.plainName(post.author),
                    longAge(post),
                ),
                style = SpaceType.small,
                color = Ink.faint,
            )
        }
    }
}

@Composable
private fun EmptyWall(model: SpaceModel, only: String?, modifier: Modifier = Modifier) {
    val nav = LocalSpaceNav.current
    Column(
        modifier.fillMaxWidth().padding(vertical = Gap.xxl),
        verticalArrangement = Arrangement.spacedBy(Gap.lg),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        if (only != null) {
            val person = if (only == model.me.id) model.me else model.friend(only)
            if (person != null) PersonFace(person, 72.dp)
            Text(
                when {
                    person == null -> stringResource(R.string.wall_none_here)
                    person.id == model.me.id -> stringResource(R.string.wall_none_from_you)
                    else -> stringResource(R.string.wall_none_from, model.plainName(person))
                },
                style = SpaceType.title,
                textAlign = TextAlign.Center,
            )
            SpaceButton(
                stringResource(R.string.wall_show_everyone),
                onClick = { nav.wallPerson = null },
            )
        } else {
            Text(
                stringResource(R.string.wall_empty),
                style = SpaceType.title,
                textAlign = TextAlign.Center,
            )
            Text(
                stringResource(R.string.wall_empty_hint),
                style = SpaceType.prose,
                color = Ink.dust,
                textAlign = TextAlign.Center,
            )
            SpaceButton(
                stringResource(R.string.wall_empty_post),
                onClick = { nav.compose() },
                icon = Icons.Rounded.Add,
            )
            SpaceButton(
                stringResource(R.string.add_friend),
                onClick = { nav.addingFriend = true },
                container = Ink.lifted,
                ink = Ink.paper,
                icon = SpaceIcons.AddPerson,
            )
        }
    }
}

@Composable
private fun postLabel(model: SpaceModel, post: SpacePost): String {
    val who =
        if (model.isMine(post)) stringResource(R.string.common_you)
        else model.plainName(post.author)
    val photos = post.images.size
    val label =
        when {
            !post.isVideo ->
                pluralStringResource(
                    R.plurals.wall_label_photos,
                    photos,
                    photos,
                    who,
                    longAge(post),
                )
            photos == 1 -> stringResource(R.string.wall_label_video, who, longAge(post))
            else ->
                pluralStringResource(
                    R.plurals.wall_label_mixed,
                    photos,
                    photos,
                    who,
                    longAge(post),
                )
        }
    return if (post.caption.isBlank()) label
    else stringResource(R.string.wall_label_caption, label, post.caption)
}

@Composable
private fun chipName(model: SpaceModel, person: SpacePerson): String =
    when {
        person.id == model.me.id -> stringResource(R.string.common_you)
        model.isNamesake(person) -> "@${person.username}"
        else -> person.name
    }

private fun LazyStaggeredGridState.shows(key: Any): Boolean {
    val info = layoutInfo
    val item = info.visibleItemsInfo.firstOrNull { it.key == key } ?: return false
    return item.offset.y + item.size.height <= info.viewportEndOffset - info.afterContentPadding
}

private fun LazyStaggeredGridState.isNearEnd(): Boolean {
    val last = layoutInfo.visibleItemsInfo.lastOrNull() ?: return false
    return last.index >= layoutInfo.totalItemsCount - PagingReach
}

private fun Modifier.bleed(margin: Dp): Modifier = layout { measurable, constraints ->
    val extra = margin.roundToPx()
    val wide = constraints.maxWidth + extra * 2
    val placeable = measurable.measure(constraints.copy(minWidth = wide, maxWidth = wide))
    layout(constraints.maxWidth, placeable.height) { placeable.place(-extra, 0) }
}

private fun Modifier.photoTaps(
    source: MutableInteractionSource,
    label: String,
    onOpen: () -> Unit,
    onLove: (Offset) -> Unit,
): Modifier = composed {
    val open by rememberUpdatedState(onOpen)
    val love by rememberUpdatedState(onLove)
    var center by remember { mutableStateOf(Offset.Zero) }
    val openLabel = stringResource(R.string.wall_open_post)
    val likeLabel = stringResource(R.string.common_like)
    onSizeChanged { center = Offset(it.width / 2f, it.height / 2f) }
        .pointerInput(source) {
            detectTapGestures(
                onPress = { at ->
                    val press = PressInteraction.Press(at)
                    source.emit(press)
                    source.emit(
                        if (tryAwaitRelease()) PressInteraction.Release(press)
                        else PressInteraction.Cancel(press)
                    )
                },
                onDoubleTap = { at -> love(at) },
                onTap = { open() },
            )
        }
        .semantics(mergeDescendants = true) {
            role = Role.Button
            contentDescription = label
            onClick(label = openLabel) {
                open()
                true
            }
            customActions =
                listOf(
                    CustomAccessibilityAction(likeLabel) {
                        love(center)
                        true
                    }
                )
        }
}
