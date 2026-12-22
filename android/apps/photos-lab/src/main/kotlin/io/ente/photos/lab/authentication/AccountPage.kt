package io.ente.photos.lab.authentication

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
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
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import io.ente.components.EnteSpacing
import io.ente.components.EnteTypography
import io.ente.components.IconAction
import io.ente.components.LocalEntePalette
import io.ente.photos.lab.Strings

@Composable
internal fun AccountPage(
    title: String,
    onClose: () -> Unit,
    modifier: Modifier = Modifier,
    actionsBottomPadding: Dp = EnteSpacing.lg,
    actions: @Composable ColumnScope.() -> Unit,
    content: @Composable ColumnScope.() -> Unit,
) {
    val palette = LocalEntePalette.current
    BackHandler(onBack = onClose)
    CompositionLocalProvider(LocalContentColor provides palette.text) {
        ProvideTextStyle(EnteTypography.body) {
            Column(modifier.fillMaxSize().background(palette.background)) {
                Box(
                    Modifier.fillMaxWidth().heightIn(min = 56.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    Text(
                        title,
                        Modifier.padding(horizontal = 56.dp).semantics { heading() },
                        style = EnteTypography.heading2,
                        textAlign = TextAlign.Center,
                    )
                    IconAction(
                        onClose,
                        Modifier.align(Alignment.CenterStart).padding(start = 4.dp),
                    ) {
                        Icon(
                            Icons.AutoMirrored.Outlined.ArrowBack,
                            Strings.back,
                            Modifier.size(24.dp),
                        )
                    }
                }
                Column(
                    Modifier.weight(1f)
                        .fillMaxWidth()
                        .verticalScroll(rememberScrollState())
                        .padding(horizontal = EnteSpacing.lg)
                        .padding(top = 24.dp, bottom = EnteSpacing.lg),
                    verticalArrangement = Arrangement.spacedBy(24.dp),
                    content = content,
                )
                Column(
                    Modifier.padding(horizontal = EnteSpacing.lg)
                        .padding(top = EnteSpacing.lg, bottom = actionsBottomPadding),
                    verticalArrangement = Arrangement.spacedBy(EnteSpacing.sm),
                    content = actions,
                )
            }
        }
    }
}
