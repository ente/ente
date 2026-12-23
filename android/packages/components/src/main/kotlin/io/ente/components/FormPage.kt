package io.ente.components

import androidx.compose.animation.animateContentSize
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.isImeVisible
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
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

@OptIn(ExperimentalLayoutApi::class)
@Composable
public fun FormPage(
    title: String,
    modifier: Modifier = Modifier,
    backdrop: @Composable () -> Unit,
    header: @Composable (Modifier) -> Unit,
    actions: @Composable ColumnScope.() -> Unit,
    content: @Composable ColumnScope.() -> Unit,
) {
    val corner = EnteRadius.extraLarge
    BoxWithConstraints(modifier.fillMaxSize()) {
        val cardHeight = maxHeight - if (WindowInsets.isImeVisible) 100.dp else 148.dp
        backdrop()
        if (maxWidth > maxHeight) {
            Row(Modifier.statusBarsPadding().imePadding()) {
                header(Modifier.weight(1f).fillMaxHeight())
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
                header(Modifier.weight(1f))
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
            .padding(horizontal = EnteSpacing.xxl)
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
