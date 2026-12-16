package io.ente.accounts.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.sp
import io.ente.components.ActionButton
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
) {
    val palette = LocalEntePalette.current
    Column(modifier, verticalArrangement = Arrangement.spacedBy(EnteSpacing.xl)) {
        Text(
            Strings.recoveryKeyOnForgotPassword,
            style = EnteTypography.body,
            color = palette.mutedText,
        )
        Row(
            Modifier.clip(RoundedCornerShape(EnteRadius.large))
                .background(palette.primaryDark)
                .clickable(
                    onClickLabel = Strings.copyRecoveryKey,
                    role = Role.Button,
                    onClick = onCopy,
                )
                .padding(EnteSpacing.xl),
            horizontalArrangement = Arrangement.spacedBy(EnteSpacing.lg),
        ) {
            Text(
                words,
                Modifier.weight(1f),
                color = Color.White,
                style =
                    TextStyle(
                        fontFamily = FontFamily.Monospace,
                        fontSize = 16.sp,
                        lineHeight = 24.sp,
                    ),
            )
            Icon(painterResource(R.drawable.accounts_copy), null, tint = Color.White)
        }
        Text(
            Strings.recoveryKeySaveDescription,
            style = EnteTypography.body,
            color = palette.mutedText,
        )
        ActionButton(Strings.saveKey, onSave)
    }
}
