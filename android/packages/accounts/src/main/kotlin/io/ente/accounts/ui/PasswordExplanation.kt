package io.ente.accounts.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import io.ente.components.EnteSpacing
import io.ente.components.EnteTypography
import io.ente.components.LocalEntePalette

@Composable
public fun PasswordExplanation(isNewAccount: Boolean, modifier: Modifier = Modifier) {
    val color = LocalEntePalette.current.mutedText
    Column(modifier, verticalArrangement = Arrangement.spacedBy(EnteSpacing.sm)) {
        Text(
            if (isNewAccount) Strings.enterPasswordToEncrypt else Strings.enterNewPasswordToEncrypt,
            style = EnteTypography.body,
            color = color,
        )
        Text(Strings.passwordWarning, style = EnteTypography.body, color = color)
    }
}
