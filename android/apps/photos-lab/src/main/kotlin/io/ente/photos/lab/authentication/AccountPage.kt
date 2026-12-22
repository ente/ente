package io.ente.photos.lab.authentication

import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.rememberScrollState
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
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import io.ente.components.EnteSpacing
import io.ente.components.EnteTypography
import io.ente.components.IconAction
import io.ente.components.IconActionKind
import io.ente.components.LocalEntePalette
import io.ente.photos.lab.Hero
import io.ente.photos.lab.Strings
import io.ente.photos.lab.Wordmark

@Composable
internal fun AccountPage(
    title: String,
    onBack: (() -> Unit)?,
    onClose: (() -> Unit)?,
    hero: Boolean = false,
    actions: @Composable ColumnScope.() -> Unit,
    content: @Composable ColumnScope.() -> Unit,
) {
    val palette = LocalEntePalette.current
    val leave = onBack ?: onClose
    BackHandler(leave != null) { leave?.invoke() }
    CompositionLocalProvider(LocalContentColor provides palette.text) {
        ProvideTextStyle(EnteTypography.body) {
            Column(
                Modifier.fillMaxSize().safeDrawingPadding().padding(horizontal = EnteSpacing.xl)
            ) {
                if (hero || leave != null) {
                    Row(
                        Modifier.fillMaxWidth().heightIn(min = 64.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(EnteSpacing.lg),
                    ) {
                        if (leave != null) {
                            IconAction(leave, kind = IconActionKind.Circular, size = 48.dp) {
                                Icon(
                                    if (onBack != null) Icons.AutoMirrored.Outlined.ArrowBack
                                    else Icons.Outlined.Close,
                                    if (onBack != null) Strings.back else Strings.close,
                                )
                            }
                        }
                        if (hero) Wordmark()
                    }
                }
                Column(Modifier.weight(1f).fillMaxWidth().verticalScroll(rememberScrollState())) {
                    AnimatedVisibility(hero) {
                        Hero(Modifier.padding(top = EnteSpacing.sm).height(288.dp))
                    }
                    Text(
                        title,
                        Modifier.padding(vertical = EnteSpacing.xl).semantics { heading() },
                        style = EnteTypography.display2,
                    )
                    Column(
                        Modifier.fillMaxWidth(),
                        verticalArrangement = Arrangement.spacedBy(EnteSpacing.xl),
                        content = content,
                    )
                }
                Column(
                    Modifier.padding(vertical = EnteSpacing.md),
                    verticalArrangement = Arrangement.spacedBy(EnteSpacing.sm),
                    content = actions,
                )
            }
        }
    }
}
