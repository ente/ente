package io.ente.photos.lab.authentication

import androidx.activity.compose.BackHandler
import androidx.annotation.DrawableRes
import androidx.compose.animation.animateContentSize
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material3.Icon
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.ProvideTextStyle
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import io.ente.components.EnteRadius
import io.ente.components.EnteSpacing
import io.ente.components.EnteTypography
import io.ente.components.IconAction
import io.ente.components.IconActionKind
import io.ente.components.LocalEntePalette
import io.ente.photos.lab.BrandBackdrop
import io.ente.photos.lab.BrandHeader
import io.ente.photos.lab.Strings

@Composable
internal fun AccountPage(
    title: String,
    @DrawableRes illustration: Int,
    onBack: (() -> Unit)?,
    onClose: (() -> Unit)?,
    actions: @Composable ColumnScope.() -> Unit,
    content: @Composable ColumnScope.() -> Unit,
) {
    val leave = onBack ?: onClose
    BackHandler(leave != null) { leave?.invoke() }
    val navigation: (@Composable () -> Unit)? = leave?.let {
        {
            IconAction(it, kind = IconActionKind.OnMedia, size = 48.dp) {
                Icon(
                    if (onBack != null) Icons.AutoMirrored.Outlined.ArrowBack
                    else Icons.Outlined.Close,
                    if (onBack != null) Strings.back else Strings.close,
                )
            }
        }
    }
    val corner = EnteRadius.extraLarge
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val cardHeight = maxHeight - 148.dp
        BrandBackdrop()
        if (maxWidth > maxHeight) {
            Row(Modifier.statusBarsPadding().imePadding()) {
                BrandHeader(illustration, Modifier.weight(1f).fillMaxHeight(), navigation)
                Card(
                    title,
                    RoundedCornerShape(topStart = corner, bottomStart = corner),
                    WindowInsetsSides.End + WindowInsetsSides.Vertical,
                    Modifier.weight(1f).fillMaxHeight(),
                ) {
                    content()
                    Actions(actions)
                }
            }
        } else {
            Column {
                BrandHeader(illustration, Modifier.weight(1f), navigation)
                Card(
                    title,
                    RoundedCornerShape(topStart = corner, topEnd = corner),
                    WindowInsetsSides.Horizontal + WindowInsetsSides.Bottom,
                    Modifier.heightIn(max = cardHeight),
                    footer = { Actions(actions) },
                    content = content,
                )
            }
        }
    }
}

@Composable
private fun Card(
    title: String,
    shape: Shape,
    insets: WindowInsetsSides,
    modifier: Modifier,
    footer: @Composable () -> Unit = {},
    content: @Composable ColumnScope.() -> Unit,
) {
    val palette = LocalEntePalette.current
    Column(
        modifier
            .fillMaxWidth()
            .clip(shape)
            .background(palette.background)
            .windowInsetsPadding(WindowInsets.safeDrawing.only(insets))
            .padding(horizontal = 24.dp)
    ) {
        CompositionLocalProvider(LocalContentColor provides palette.text) {
            ProvideTextStyle(EnteTypography.body) {
                Column(
                    Modifier.weight(1f, fill = false)
                        .verticalScroll(rememberScrollState())
                        .animateContentSize()
                        .padding(top = 28.dp),
                    verticalArrangement = Arrangement.spacedBy(EnteSpacing.lg),
                ) {
                    Text(title, Modifier.semantics { heading() }, style = EnteTypography.display2)
                    content()
                }
                footer()
            }
        }
    }
}

@Composable
private fun Actions(content: @Composable ColumnScope.() -> Unit) {
    Column(
        Modifier.padding(top = EnteSpacing.xl, bottom = EnteSpacing.lg),
        verticalArrangement = Arrangement.spacedBy(EnteSpacing.sm),
        content = content,
    )
}
