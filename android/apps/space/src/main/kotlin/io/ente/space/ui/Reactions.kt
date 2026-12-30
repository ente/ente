package io.ente.space.ui

import android.content.Context
import android.view.ContextThemeWrapper
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Favorite
import androidx.compose.material3.BottomSheetDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntRect
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.ui.window.Popup
import androidx.compose.ui.window.PopupPositionProvider
import androidx.compose.ui.window.PopupProperties
import androidx.emoji2.emojipicker.EmojiPickerView
import androidx.emoji2.emojipicker.RecentEmojiProvider
import io.ente.space.R
import io.ente.space.Strings
import io.ente.space.bindings.isValidEmoji
import kotlinx.coroutines.launch

internal val QuickReactions = listOf("❤️", "😂", "😮", "😢", "🙏", "👍")

internal data class ReactionAction(
    val label: String,
    val icon: ImageVector,
    val critical: Boolean = false,
    val onClick: () -> Unit,
)

internal enum class ReactionMenuPlacement {
    Below,
    Above,
}

private fun reactionBase(emoji: String): String = buildString {
    var i = 0
    while (i < emoji.length) {
        val code = emoji.codePointAt(i)
        if (code != 0xFE0F && code !in 0x1F3FB..0x1F3FF) appendCodePoint(code)
        i += Character.charCount(code)
    }
}

internal fun quickReactions(ownEmoji: String?): List<String> {
    if (ownEmoji == null || ownEmoji in QuickReactions) return QuickReactions
    val base = reactionBase(ownEmoji)
    val index = QuickReactions.indexOfFirst { reactionBase(it) == base }
    return if (index >= 0) {
        QuickReactions.mapIndexed { slot, item -> if (slot == index) ownEmoji else item }
    } else {
        QuickReactions.dropLast(1) + ownEmoji
    }
}

private const val MaxRecentEmojis = 36
private const val EmojiPickerPrefs = "androidx.emoji2.emojipicker.preferences"

internal object SessionRecentEmojis : RecentEmojiProvider {
    private val recent = ArrayDeque<String>()

    override fun recordSelection(emoji: String) {
        if (!isValidEmoji(emoji)) return
        synchronized(recent) {
            recent.remove(emoji)
            recent.addFirst(emoji)
            while (recent.size > MaxRecentEmojis) recent.removeLast()
        }
    }

    override suspend fun getRecentEmojiList(): List<String> =
        synchronized(recent) { recent.toList() }

    fun clear() {
        synchronized(recent) { recent.clear() }
    }
}

internal fun clearEmojiPickerState(context: Context) {
    SessionRecentEmojis.clear()
    context.deleteSharedPreferences(EmojiPickerPrefs)
}

private class ReactionPositionProvider(
    private val placement: ReactionMenuPlacement,
    private val leadPx: Int,
    private val gapPx: Int,
    private val marginPx: Int,
    private val onPlacedAbove: (Boolean) -> Unit,
) : PopupPositionProvider {
    override fun calculatePosition(
        anchorBounds: IntRect,
        windowSize: IntSize,
        layoutDirection: LayoutDirection,
        popupContentSize: IntSize,
    ): IntOffset {
        val maxX = (windowSize.width - popupContentSize.width - marginPx).coerceAtLeast(marginPx)
        val rawX =
            if (layoutDirection == LayoutDirection.Rtl) {
                anchorBounds.right - leadPx - popupContentSize.width
            } else {
                anchorBounds.left + leadPx
            }
        val x = rawX.coerceIn(marginPx, maxX)
        val maxY = (windowSize.height - popupContentSize.height - marginPx).coerceAtLeast(marginPx)
        val belowY = anchorBounds.bottom + gapPx
        val aboveY = anchorBounds.top - popupContentSize.height - gapPx
        val placedAbove: Boolean
        val y: Int
        if (placement == ReactionMenuPlacement.Below) {
            if (belowY <= maxY) {
                placedAbove = false
                y = belowY
            } else {
                placedAbove = true
                y = aboveY.coerceAtLeast(marginPx)
            }
        } else {
            if (aboveY >= marginPx) {
                placedAbove = true
                y = aboveY
            } else {
                placedAbove = false
                y = belowY.coerceAtMost(maxY)
            }
        }
        onPlacedAbove(placedAbove)
        return IntOffset(x, y)
    }
}

@Composable
internal fun ReactionMenu(
    open: Boolean,
    ownEmoji: String?,
    placement: ReactionMenuPlacement,
    onDismiss: () -> Unit,
    onReact: (String) -> Unit,
    onMore: () -> Unit,
    leadOffset: Dp = 0.dp,
    actions: List<ReactionAction> = emptyList(),
) {
    if (!open) return
    val density = LocalDensity.current
    var placedAbove by remember { mutableStateOf(placement == ReactionMenuPlacement.Above) }
    val provider =
        remember(placement, leadOffset, density) {
            with(density) {
                ReactionPositionProvider(
                    placement = placement,
                    leadPx = leadOffset.roundToPx(),
                    gapPx = 8.dp.roundToPx(),
                    marginPx = 8.dp.roundToPx(),
                    onPlacedAbove = { placedAbove = it },
                )
            }
        }
    val enter = remember { Animatable(0f) }
    LaunchedEffect(Unit) { enter.animateTo(1f, tween(160)) }

    Popup(
        popupPositionProvider = provider,
        onDismissRequest = onDismiss,
        properties = PopupProperties(focusable = true),
    ) {
        val progress = enter.value
        val scale = 0.85f + 0.15f * progress
        val pivotX = if (LocalLayoutDirection.current == LayoutDirection.Rtl) 0.8f else 0.2f
        val origin = TransformOrigin(pivotX, if (placedAbove) 1f else 0f)
        Column(
            Modifier.graphicsLayer {
                alpha = progress
                scaleX = scale
                scaleY = scale
                transformOrigin = origin
            },
            verticalArrangement = Arrangement.spacedBy(Gap.sm),
        ) {
            ReactionPillBar(ownEmoji, onDismiss, onReact, onMore)
            if (actions.isNotEmpty()) {
                ReactionActionCard(actions, onDismiss)
            }
        }
    }
}

@Composable
private fun ReactionPillBar(
    ownEmoji: String?,
    onDismiss: () -> Unit,
    onReact: (String) -> Unit,
    onMore: () -> Unit,
) {
    val view = LocalView.current
    val scope = rememberCoroutineScope()
    val density = LocalDensity.current
    val emojiSize = with(density) { 24.dp.toSp() }
    val maxWidth = (LocalConfiguration.current.screenWidthDp - 16).dp
    val pillWidth = minOf(304.dp, maxWidth)
    var picking by remember { mutableStateOf(false) }

    Row(
        Modifier.width(pillWidth)
            .height(52.dp)
            .clip(CircleShape)
            .background(Ink.lifted)
            .border(1.dp, Ink.line, CircleShape)
            .padding(6.dp),
        horizontalArrangement = Arrangement.spacedBy(2.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        quickReactions(ownEmoji).forEach { emoji ->
            val isSelected = emoji == ownEmoji
            val pop = remember(emoji) { Animatable(1f) }
            val reactLabel =
                if (isSelected) Strings.postCommentRemoveOwnReaction(emoji)
                else Strings.postCommentReact(emoji)
            val surface =
                if (isSelected) {
                    Modifier.background(Ink.leaf.wash, CircleShape)
                        .border(1.dp, Ink.leaf.edge, CircleShape)
                } else {
                    Modifier
                }
            Box(
                Modifier.weight(1f)
                    .aspectRatio(1f)
                    .graphicsLayer {
                        scaleX = pop.value
                        scaleY = pop.value
                    }
                    .clip(CircleShape)
                    .then(surface)
                    .clickable(role = Role.Button) {
                        if (picking) return@clickable
                        picking = true
                        view.tap()
                        onReact(emoji)
                        scope.launch {
                            pop.animateTo(1.25f, tween(90))
                            onDismiss()
                        }
                    }
                    .semantics {
                        contentDescription = reactLabel
                        selected = isSelected
                    },
                contentAlignment = Alignment.Center,
            ) {
                Text(emoji, fontSize = emojiSize)
            }
        }
        Box(
            Modifier.weight(1f).aspectRatio(1f).clip(CircleShape).background(Ink.line).clickable(
                role = Role.Button
            ) {
                if (picking) return@clickable
                picking = true
                view.tap()
                onDismiss()
                onMore()
            },
            contentAlignment = Alignment.Center,
        ) {
            Icon(Icons.Rounded.Add, Strings.moreReactions, Modifier.size(20.dp), tint = Ink.paper)
        }
    }
}

@Composable
private fun ReactionActionCard(actions: List<ReactionAction>, onDismiss: () -> Unit) {
    Column(
        Modifier.widthIn(min = 200.dp)
            .width(IntrinsicSize.Max)
            .clip(SpaceShape.md)
            .background(Ink.lifted)
            .border(1.dp, Ink.line, SpaceShape.md)
    ) {
        actions.forEach { action ->
            val tint = if (action.critical) Ink.ember else Ink.paper
            Row(
                Modifier.fillMaxWidth()
                    .height(48.dp)
                    .clickable(role = Role.Button) {
                        onDismiss()
                        action.onClick()
                    }
                    .padding(horizontal = Gap.lg),
                horizontalArrangement = Arrangement.spacedBy(Gap.md),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(action.icon, contentDescription = null, Modifier.size(20.dp), tint = tint)
                Text(action.label, style = SpaceType.label, color = tint)
            }
        }
    }
}

@Composable
internal fun rememberReactionPopScale(key: Any?): Float {
    var seen by remember { mutableStateOf(key) }
    val scale = remember { Animatable(1f) }
    LaunchedEffect(key) {
        if (key != seen) {
            seen = key
            scale.snapTo(1.18f)
            scale.animateTo(
                1f,
                spring(dampingRatio = Spring.DampingRatioMediumBouncy, stiffness = 450f),
            )
        }
    }
    return scale.value
}

@Composable
internal fun ChatReactionBadge(
    reaction: String,
    onTap: (() -> Unit)?,
    modifier: Modifier = Modifier,
) {
    val density = LocalDensity.current
    val emojiSize = with(density) { 14.dp.toSp() }
    val scale = rememberReactionPopScale(reaction)
    val chip =
        @Composable {
            Box(
                Modifier.graphicsLayer {
                        scaleX = scale
                        scaleY = scale
                    }
                    .heightIn(min = 24.dp)
                    .widthIn(min = 28.dp)
                    .clip(CircleShape)
                    .background(Ink.raised)
                    .border(2.dp, Ink.canvas, CircleShape)
                    .padding(horizontal = 6.dp),
                contentAlignment = Alignment.Center,
            ) {
                if (reaction == "❤️") {
                    Icon(
                        Icons.Rounded.Favorite,
                        contentDescription = Strings.chatHearted,
                        modifier = Modifier.size(14.dp),
                        tint = Ink.ember,
                    )
                } else {
                    Text(
                        reaction,
                        fontSize = emojiSize,
                        modifier =
                            Modifier.semantics {
                                contentDescription = Strings.chatReacted(reaction)
                            },
                    )
                }
            }
        }
    if (onTap == null) {
        Box(modifier) { chip() }
    } else {
        Box(
            modifier
                .defaultMinSize(minWidth = 40.dp, minHeight = 40.dp)
                .clickable(role = Role.Button, onClickLabel = Strings.chatReact, onClick = onTap),
            contentAlignment = Alignment.Center,
        ) {
            chip()
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun EmojiPickerSheet(onPick: (String) -> Unit, onDismiss: () -> Unit) {
    val scope = rememberCoroutineScope()
    val state = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    val view = LocalView.current
    val currentPick by rememberUpdatedState(onPick)
    var picked by remember { mutableStateOf(false) }
    var rejected by remember { mutableStateOf(false) }
    val pickerHeight =
        (LocalConfiguration.current.screenHeightDp * 0.5f).dp.coerceIn(320.dp, 440.dp)

    fun leave(action: () -> Unit) {
        scope.launch {
            state.hide()
            onDismiss()
            action()
        }
    }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = state,
        containerColor = Ink.raised,
        shape = RoundedCornerShape(topStart = 28.dp, topEnd = 28.dp),
        dragHandle = { BottomSheetDefaults.DragHandle(color = Ink.faint) },
    ) {
        Column(Modifier.fillMaxWidth()) {
            if (rejected) {
                Text(
                    Strings.reactionUnsupported,
                    style = SpaceType.small,
                    color = Ink.ember,
                    modifier =
                        Modifier.padding(horizontal = Gap.lg, vertical = Gap.xs).semantics {
                            liveRegion = LiveRegionMode.Polite
                        },
                )
            }
            AndroidView(
                modifier =
                    Modifier.fillMaxWidth().height(pickerHeight).padding(horizontal = Gap.sm),
                factory = { context ->
                    EmojiPickerView(ContextThemeWrapper(context, R.style.SpaceEmojiPicker)).apply {
                        emojiGridColumns = 8
                        setRecentEmojiProvider(SessionRecentEmojis)
                        setOnEmojiPickedListener { item ->
                            if (picked) return@setOnEmojiPickedListener
                            if (isValidEmoji(item.emoji)) {
                                picked = true
                                rejected = false
                                view.tap()
                                currentPick(item.emoji)
                                leave {}
                            } else {
                                rejected = true
                                view.warning()
                            }
                        }
                    }
                },
            )
        }
    }
}
