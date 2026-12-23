package io.ente.components

import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.spring
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp

public enum class ActionVariant {
    Primary,
    Secondary,
    Neutral,
    Critical,
    CriticalText,
    Link,
}

public enum class ActionDensity {
    Regular,
    Compact,
}

public enum class ActionSize {
    Small,
    Large,
}

@Composable
public fun ActionButton(
    label: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    variant: ActionVariant = ActionVariant.Primary,
    size: ActionSize = ActionSize.Large,
    density: ActionDensity = ActionDensity.Regular,
    enabled: Boolean = true,
    loading: Boolean = false,
) {
    val colors = actionColors(variant, LocalEntePalette.current, enabled)
    val interactionSource = remember { MutableInteractionSource() }
    val pressed by interactionSource.collectIsPressedAsState()
    val corner by
        animateDpAsState(
            if (pressed) EnteRadius.medium else EnteRadius.extraLarge,
            spring(),
            label = "actionCorner",
        )
    val inlineLink = variant == ActionVariant.Link && size == ActionSize.Small

    Surface(
        onClick = onClick,
        modifier =
            (if (size == ActionSize.Large) modifier.fillMaxWidth() else modifier).semantics {
                contentDescription = label
            },
        enabled = enabled && !loading,
        shape = RoundedCornerShape(corner),
        color = colors.background,
        contentColor = colors.foreground,
        interactionSource = interactionSource,
    ) {
        Box(
            modifier =
                Modifier.padding(
                        horizontal = if (inlineLink) 0.dp else EnteSpacing.xl,
                        vertical =
                            if (inlineLink) {
                                4.dp
                            } else if (density == ActionDensity.Regular) {
                                16.dp
                            } else {
                                12.dp
                            },
                    )
                    .heightIn(min = if (inlineLink) 0.dp else 24.dp),
            contentAlignment = Alignment.Center,
        ) {
            Text(
                text = label,
                modifier = Modifier.alpha(if (loading) 0f else 1f).clearAndSetSemantics {},
                textAlign = TextAlign.Center,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
                style =
                    if (density == ActionDensity.Regular) {
                        EnteTypography.bodyBold
                    } else {
                        EnteTypography.body
                    },
            )
            if (loading) {
                CircularProgressIndicator(
                    modifier = Modifier.size(20.dp).clearAndSetSemantics {},
                    color = colors.foreground,
                    strokeWidth = 2.dp,
                )
            }
        }
    }
}

private data class ActionColors(val background: Color, val foreground: Color)

private fun actionColors(
    variant: ActionVariant,
    palette: Palette,
    enabled: Boolean,
): ActionColors {
    val plain = variant == ActionVariant.CriticalText || variant == ActionVariant.Link
    if (!enabled) {
        return ActionColors(if (plain) Color.Transparent else palette.fill, palette.hintText)
    }
    return when (variant) {
        ActionVariant.Primary -> ActionColors(palette.primary, palette.onPrimary)
        ActionVariant.Secondary ->
            ActionColors(
                if (palette.isDark) palette.fillDarkest else palette.fillDarker,
                palette.text,
            )
        ActionVariant.Neutral -> ActionColors(palette.text, palette.reverseText)
        ActionVariant.Critical -> ActionColors(palette.danger, palette.reverseText)
        ActionVariant.CriticalText -> ActionColors(Color.Transparent, palette.danger)
        ActionVariant.Link -> ActionColors(Color.Transparent, palette.primary)
    }
}
