package io.ente.space.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp

// Right below the status bar on every screen that has a bar, and the buttons of a LargeTitle at the
// same height on those that have none.
@Composable
fun TopBar(
    icon: ImageVector,
    label: String,
    onLeave: () -> Unit,
    middle: @Composable RowScope.() -> Unit = { Spacer(Modifier.weight(1f)) },
    actions: @Composable RowScope.() -> Unit = {},
) {
    Row(
        Modifier.fillMaxWidth()
            .padding(horizontal = SpaceMetrics.margin, vertical = Gap.sm)
            .height(48.dp),
        horizontalArrangement = Arrangement.spacedBy(Gap.sm),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        SpaceIconButton(icon, label, onLeave)
        middle()
        actions()
    }
}

@Composable
fun RowScope.BarTitle(text: String) {
    Text(
        text,
        modifier = Modifier.weight(1f).padding(start = Gap.xs).semantics { heading() },
        style = SpaceType.title,
        maxLines = 1,
        overflow = TextOverflow.Ellipsis,
    )
}

@Composable
fun LargeTitle(
    title: String,
    line: String,
    modifier: Modifier = Modifier,
    actions: @Composable RowScope.() -> Unit,
) {
    Row(modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(Gap.sm)) {
        Column(Modifier.weight(1f)) {
            Text(title, modifier = Modifier.semantics { heading() }, style = SpaceType.hero)
            Text(line, style = SpaceType.label, color = Ink.dust)
        }
        actions()
    }
}
