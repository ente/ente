package io.ente.accounts.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.ente.components.ActionButton
import io.ente.components.ActionVariant
import io.ente.components.EnteRadius
import io.ente.components.EnteSpacing
import io.ente.components.EnteTypography
import io.ente.components.LocalEntePalette

@Composable
public fun RecoveryKeyView(
    words: String,
    onCopy: () -> Unit,
    onSave: () -> Unit,
    modifier: Modifier = Modifier,
    neutral: Boolean = false,
) {
    val palette = LocalEntePalette.current
    var copied by remember { mutableStateOf(false) }
    Column(modifier, verticalArrangement = Arrangement.spacedBy(EnteSpacing.xl)) {
        Text(
            Strings.recoveryKeyOnForgotPassword,
            style = EnteTypography.body,
            color = palette.mutedText,
        )
        Text(
            words,
            Modifier.fillMaxWidth()
                .clip(RoundedCornerShape(EnteRadius.extraLarge))
                .background(if (neutral) palette.fill else palette.primaryDarker)
                .padding(24.dp),
            color = if (neutral) palette.text else Color.White,
            style =
                TextStyle(
                    fontFamily = FontFamily.Monospace,
                    fontSize = 16.sp,
                    lineHeight = 26.sp,
                ),
        )
        Row(horizontalArrangement = Arrangement.spacedBy(EnteSpacing.sm)) {
            ActionButton(
                if (copied) Strings.keyCopied else Strings.copyKey,
                {
                    onCopy()
                    copied = true
                },
                Modifier.weight(1f),
                variant = ActionVariant.Secondary,
            )
            ActionButton(
                Strings.saveKey,
                onSave,
                Modifier.weight(1f),
                variant = ActionVariant.Secondary,
            )
        }
        Text(
            Strings.recoveryKeySaveDescription,
            style = EnteTypography.body,
            color = palette.mutedText,
        )
    }
}
