package io.ente.space.account

import androidx.activity.compose.BackHandler
import androidx.compose.animation.core.Animatable
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material3.Icon
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.key
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import io.ente.components.FormPage
import io.ente.space.R
import io.ente.space.ui.Gap
import io.ente.space.ui.Ink
import io.ente.space.ui.SpaceIconButton
import io.ente.space.ui.SpaceMetrics
import io.ente.space.ui.SpaceMotion

@Composable
internal fun AccountPage(
    title: String,
    icon: ImageVector,
    onBack: (() -> Unit)? = null,
    onClose: (() -> Unit)? = null,
    actions: @Composable ColumnScope.() -> Unit,
    content: @Composable ColumnScope.() -> Unit,
) {
    val leave = onBack ?: onClose
    BackHandler(leave != null) { leave?.invoke() }
    FormPage(
        title,
        backdrop = { Box(Modifier.fillMaxSize().background(Ink.raised)) },
        header = { Header(icon, back = onBack != null, leave, it) },
        actions = actions,
        content = content,
    )
}

@Composable
private fun Header(
    icon: ImageVector,
    back: Boolean,
    leave: (() -> Unit)?,
    modifier: Modifier,
) {
    Box(
        modifier
            .fillMaxWidth()
            .windowInsetsPadding(
                WindowInsets.safeDrawing.only(WindowInsetsSides.Top + WindowInsetsSides.Start)
            )
            .padding(horizontal = SpaceMetrics.margin, vertical = Gap.sm)
    ) {
        if (leave != null) {
            SpaceIconButton(
                if (back) Icons.AutoMirrored.Rounded.ArrowBack else Icons.Rounded.Close,
                stringResource(if (back) R.string.common_back else R.string.account_close),
                onClick = leave,
            )
        }
        key(icon) {
            val arrive = remember { Animatable(0f) }
            LaunchedEffect(Unit) { arrive.animateTo(1f, SpaceMotion.lively()) }
            Box(
                Modifier.align(Alignment.Center)
                    .heightIn(max = 148.dp)
                    .aspectRatio(1f, matchHeightConstraintsFirst = true)
                    .graphicsLayer {
                        scaleX = arrive.value
                        scaleY = arrive.value
                    }
                    .clip(CircleShape)
                    .background(Ink.accent),
                contentAlignment = Alignment.Center,
            ) {
                Icon(icon, null, Modifier.fillMaxSize(0.4f), Ink.onAccent)
            }
        }
    }
}
