package io.ente.space.ui

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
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
import androidx.compose.foundation.lazy.staggeredgrid.LazyVerticalStaggeredGrid
import androidx.compose.foundation.lazy.staggeredgrid.StaggeredGridCells
import androidx.compose.foundation.lazy.staggeredgrid.StaggeredGridItemSpan
import androidx.compose.foundation.lazy.staggeredgrid.items
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Favorite
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.ente.components.ActionButton
import io.ente.components.ActionDensity
import io.ente.components.ActionSize
import io.ente.components.ActionVariant
import io.ente.components.IconAction
import io.ente.components.IconActionKind
import io.ente.space.Load
import io.ente.space.R
import io.ente.space.SpaceModel
import io.ente.space.aspect
import io.ente.space.bindings.Person
import io.ente.space.bindings.Post
import io.ente.space.displayName
import io.ente.space.isShowable
import io.ente.space.videos
import kotlinx.coroutines.flow.filter
import kotlinx.coroutines.launch

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun WallScreen(model: SpaceModel) {
    val nav = LocalSpaceNav.current
    val scope = rememberCoroutineScope()
    var refreshing by remember { mutableStateOf(false) }
    val only = nav.wallPerson
    val mine = only == model.me.id
    val shown =
        when {
            only == null -> model.posts
            mine -> model.ownPosts
            else -> model.posts.filter { it.author.id == only }
        }
    val fresh = shown.filter { it.fresh && it.isShowable }
    val earlier = shown.filterNot { it.fresh && it.isShowable }
    val people =
        remember(model.posts, model.me) {
            model.posts.map { it.author }.distinctBy { it.id }.filterNot { it.id == model.me.id } +
                model.me
        }
    val topInset = WindowInsets.statusBars.asPaddingValues().calculateTopPadding()
    val bottomInset = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()

    LaunchedEffect(nav.droppedPostId) {
        if (nav.droppedPostId != null) {
            if (nav.wallPerson != null && nav.wallPerson != model.me.id) nav.wallPerson = null
            nav.wallGrid.scrollToItem(0)
            nav.droppedPostId = null
        }
    }
    LaunchedEffect(mine) { if (mine) model.openOwnPosts() }

    val hasMore = if (mine) model.ownPostsCursor != null else model.hasMore
    val moreLoad = if (mine) model.moreOwnLoad else model.moreLoad
    val loadMore = if (mine) model::loadMoreOwnPosts else model::loadMore
    LaunchedEffect(shown.size, only, hasMore, moreLoad == Load.Failed) {
        if (moreLoad != Load.Failed) {
            snapshotFlow {
                val last = nav.wallGrid.layoutInfo.visibleItemsInfo.lastOrNull()
                last != null && last.index >= nav.wallGrid.layoutInfo.totalItemsCount - 6
            }
                .filter { it }
                .collect { loadMore() }
        }
    }

    PullToRefreshBox(
        isRefreshing = refreshing,
        onRefresh = {
            scope.launch {
                refreshing = true
                model.pullToRefresh()?.join()
                refreshing = false
            }
        },
        modifier = Modifier.fillMaxSize(),
    ) {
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
            if (model.posts.isNotEmpty()) {
                item(key = "people", span = StaggeredGridItemSpan.FullLine) {
                    PeopleRail(model, people)
                }
            }
            items(fresh, key = { "post-${it.id}" }, span = { StaggeredGridItemSpan.FullLine }) {
                post ->
                HeroCard(model, post)
            }
            if (fresh.isNotEmpty()) {
                item(key = "caught-up", span = StaggeredGridItemSpan.FullLine) {
                    Row(
                        Modifier.fillMaxWidth().padding(vertical = Gap.md),
                        horizontalArrangement = Arrangement.spacedBy(Gap.md),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        HorizontalDivider(Modifier.weight(1f), color = Ink.line)
                        Text(
                            stringResource(R.string.wall_caught_up),
                            style = SpaceType.label,
                            color = Ink.dust,
                        )
                        HorizontalDivider(Modifier.weight(1f), color = Ink.line)
                    }
                }
            }
            items(earlier, key = { "post-${it.id}" }) { post ->
                if (post.isShowable) WallTile(model, post) else GoneTile(model, post)
            }
            if (hasMore && (moreLoad == Load.Failed || only != null)) {
                item(key = "more", span = StaggeredGridItemSpan.FullLine) {
                    if (moreLoad == Load.Failed) {
                        LoadNote(moreLoad, R.string.wall_more_failed, onRetry = loadMore)
                    } else {
                        Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
                            ActionButton(
                                stringResource(R.string.wall_more),
                                loadMore,
                                variant = ActionVariant.Secondary,
                                size = ActionSize.Small,
                                density = ActionDensity.Compact,
                            )
                        }
                    }
                }
            }
            if (shown.isEmpty()) {
                item(key = "empty", span = StaggeredGridItemSpan.FullLine) {
                    if (mine && model.ownPostsLoad != Load.Ready) {
                        LoadNote(model.ownPostsLoad, R.string.wall_own_failed, model::openOwnPosts)
                    } else {
                        EmptyWall(model, only)
                    }
                }
            }
        }
    }
}

@Composable
private fun WallHeader(model: SpaceModel, only: String?) {
    val nav = LocalSpaceNav.current
    val freshCount = model.posts.count { it.fresh && it.isShowable && !model.isMine(it) }
    val selected = only?.let { id -> model.posts.firstOrNull { it.author.id == id }?.author }
    val line =
        when {
            only == model.me.id -> stringResource(R.string.wall_only_you)
            selected != null -> stringResource(R.string.wall_only_person, model.plainName(selected))
            freshCount == 0 -> stringResource(R.string.wall_nothing_new)
            else -> pluralStringResource(R.plurals.wall_fresh, freshCount, freshCount)
        }
    val profileLabel = stringResource(R.string.profile_title)
    Row(
        Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(Gap.sm),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f)) {
            Text(
                stringResource(R.string.app_name),
                Modifier.semantics { heading() },
                style = SpaceType.hero,
            )
            Text(line, style = SpaceType.label, color = Ink.dust)
        }
        IconAction(nav::openWidgetStudio, kind = IconActionKind.Circular) {
            Icon(
                SpaceIcons.Widgets,
                contentDescription = stringResource(R.string.wall_widgets),
                modifier = Modifier.size(22.dp),
            )
        }
        PersonFace(
            model.me,
            44.dp,
            Modifier.clip(CircleShape)
                .clickable(role = Role.Button) { nav.profile = true }
                .semantics { contentDescription = profileLabel },
        )
    }
}

@Composable
private fun PeopleRail(model: SpaceModel, people: List<Person>) {
    val nav = LocalSpaceNav.current
    val view = LocalView.current
    val chosen = nav.wallPerson
    LazyRow(horizontalArrangement = Arrangement.spacedBy(Gap.sm)) {
        items(people, key = { it.id }) { person ->
            val selected = person.id == chosen
            val hasNew =
                person.id != model.me.id &&
                    model.posts.any { it.fresh && it.isShowable && it.author.id == person.id }
            Column(
                Modifier.width(72.dp)
                    .clip(SpaceShape.md)
                    .clickable {
                        view.tick()
                        nav.wallPerson = if (selected) null else person.id
                    }
                    .padding(vertical = Gap.xs)
                    .graphicsLayer { alpha = if (chosen != null && !selected) 0.42f else 1f },
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                PersonFace(person, 52.dp, ring = if (hasNew) Ink.paper else Color.Transparent)
                Text(
                    if (person.id == model.me.id) stringResource(R.string.common_you)
                    else person.displayName,
                    modifier = Modifier.padding(top = Gap.xs),
                    style = SpaceType.small,
                    color = if (selected) Ink.paper else Ink.dust,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun HeroCard(model: SpaceModel, post: Post) {
    val nav = LocalSpaceNav.current
    val view = LocalView.current
    val mine = model.isMine(post)
    val pager = rememberPagerState { post.photos.size }
    val onOpen by rememberUpdatedState { nav.openPost(post.id, model, pager.currentPage) }
    val onLove by rememberUpdatedState {
        if (!mine && !post.liked) model.toggleLike(post.id)
        if (!mine) view.heart()
    }
    Column(Modifier.fillMaxWidth()) {
        Box(
            Modifier.fillMaxWidth()
                .aspectRatio(printAspect(photoAspect(post.photos.first().picture, post.aspect)))
                .clip(SpaceShape.xl)
                .pointerInput(post.id) {
                    detectTapGestures(onTap = { onOpen() }, onDoubleTap = { onLove() })
                }
        ) {
            HorizontalPager(state = pager, modifier = Modifier.fillMaxSize()) { index ->
                SpacePhoto(post.photos[index].picture, Modifier.fillMaxSize())
            }
            Box(
                Modifier.align(Alignment.BottomCenter)
                    .fillMaxWidth()
                    .height(96.dp)
                    .background(Brush.verticalGradient(listOf(Color.Transparent, Ink.shade)))
            )
            Row(
                Modifier.align(Alignment.BottomStart).fillMaxWidth().padding(Gap.md),
                horizontalArrangement = Arrangement.spacedBy(Gap.sm),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                PersonFace(post.author, 34.dp)
                PersonName(post.author, model, Modifier.weight(1f))
                Text(shortAge(post), style = SpaceType.label, color = Ink.onPhoto)
            }
            Row(
                Modifier.align(Alignment.TopEnd).padding(Gap.md),
                horizontalArrangement = Arrangement.spacedBy(Gap.xs),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                if (post.photos[pager.currentPage].video) VideoBadge()
                if (post.photos.size > 1) CarouselDots(post.photos.size, pager.currentPage)
            }
        }
        Row(
            Modifier.fillMaxWidth().padding(start = Gap.xs, top = Gap.sm),
            horizontalArrangement = Arrangement.spacedBy(Gap.md),
            verticalAlignment = Alignment.Top,
        ) {
            val caption = post.caption.orEmpty()
            if (caption.isNotBlank()) {
                Text(
                    caption,
                    Modifier.weight(1f).padding(top = Gap.sm),
                    style = SpaceType.proseLarge,
                )
            } else {
                Spacer(Modifier.weight(1f))
            }
            if (mine && post.likes > 0) {
                Row(
                    Modifier.height(48.dp),
                    horizontalArrangement = Arrangement.spacedBy(Gap.xs),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Icon(Icons.Rounded.Favorite, null, Modifier.size(18.dp), Ink.ember)
                    Text(post.likes.toString(), style = SpaceType.label, color = Ink.dust)
                }
            } else if (!mine) {
                LikeButton(post.liked, 0, onToggle = { model.toggleLike(post.id) })
            }
        }
    }
}

@Composable
private fun WallTile(model: SpaceModel, post: Post) {
    val nav = LocalSpaceNav.current
    val view = LocalView.current
    val mine = model.isMine(post)
    val first = post.photos.first()
    val onOpen by rememberUpdatedState { nav.openPost(post.id, model) }
    val onLove by rememberUpdatedState {
        if (!mine && !post.liked) model.toggleLike(post.id)
        if (!mine) view.heart()
    }
    Box(
        Modifier.fillMaxWidth()
            .aspectRatio(printAspect(photoAspect(first.picture, post.aspect)))
            .clip(SpaceShape.lg)
            .pointerInput(post.id) {
                detectTapGestures(onTap = { onOpen() }, onDoubleTap = { onLove() })
            }
    ) {
        SpacePhoto(first.picture, Modifier.fillMaxSize())
        Row(
            Modifier.align(Alignment.BottomStart)
                .padding(Gap.sm)
                .clip(CircleShape)
                .background(Ink.scrim)
                .padding(start = Gap.hair, top = Gap.hair, end = Gap.sm, bottom = Gap.hair),
            horizontalArrangement = Arrangement.spacedBy(Gap.xs),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            PersonFace(post.author, 22.dp)
            Text(
                if (mine) stringResource(R.string.common_you) else model.plainName(post.author),
                style = SpaceType.small,
                color = Ink.onPhoto,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
        if (first.picture in post.videos) {
            VideoBadge(Modifier.align(Alignment.TopEnd).padding(Gap.sm))
        } else if (post.photos.size > 1) {
            Box(
                Modifier.align(Alignment.TopEnd)
                    .padding(Gap.sm)
                    .size(28.dp)
                    .clip(CircleShape)
                    .background(Ink.scrim),
                contentAlignment = Alignment.Center,
            ) {
                Icon(SpaceIcons.Album, null, Modifier.size(16.dp), Ink.onPhoto)
            }
        }
        if (post.liked) {
            Box(
                Modifier.align(Alignment.BottomEnd)
                    .padding(Gap.sm)
                    .size(26.dp)
                    .clip(CircleShape)
                    .background(Ink.scrim),
                contentAlignment = Alignment.Center,
            ) {
                Icon(
                    Icons.Rounded.Favorite,
                    stringResource(R.string.common_liked),
                    Modifier.size(14.dp),
                    Ink.ember,
                )
            }
        }
    }
}

@Composable
private fun GoneTile(model: SpaceModel, post: Post) {
    val nav = LocalSpaceNav.current
    val view = LocalView.current
    Column(
        Modifier.fillMaxWidth()
            .aspectRatio(1.1f)
            .clip(SpaceShape.lg)
            .background(Ink.raised)
            .border(1.dp, Ink.line, SpaceShape.lg)
            .clickable {
                view.warning()
                nav.say(R.string.common_post_gone, Ink.dust)
            }
            .padding(Gap.lg),
        verticalArrangement = Arrangement.SpaceBetween,
    ) {
        PersonFace(post.author, 32.dp)
        Column {
            Text(stringResource(R.string.wall_gone), style = SpaceType.label, color = Ink.dust)
            Text(
                stringResource(R.string.wall_gone_by, model.plainName(post.author), longAge(post)),
                style = SpaceType.small,
                color = Ink.faint,
            )
        }
    }
}

@Composable
private fun EmptyWall(model: SpaceModel, only: String?) {
    val nav = LocalSpaceNav.current
    Column(
        Modifier.fillMaxWidth().padding(vertical = Gap.xxl),
        verticalArrangement = Arrangement.spacedBy(Gap.md),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        if (only != null) {
            val person = if (only == model.me.id) model.me else model.friend(only)
            if (person != null) PersonFace(person, 68.dp)
            Text(
                when {
                    person == null -> stringResource(R.string.wall_none_here)
                    person.id == model.me.id -> stringResource(R.string.wall_none_from_you)
                    else -> stringResource(R.string.wall_none_from, model.plainName(person))
                },
                style = SpaceType.title,
                textAlign = TextAlign.Center,
            )
            ActionButton(stringResource(R.string.wall_show_everyone), { nav.wallPerson = null })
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
            ActionButton(stringResource(R.string.wall_empty_post), nav::compose)
            ActionButton(
                stringResource(R.string.add_friend),
                { nav.addingFriend = true },
                variant = ActionVariant.Secondary,
            )
        }
    }
}
