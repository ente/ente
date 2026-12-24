package io.ente.accounts.ui

import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.offset
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.unit.dp
import io.ente.components.Checkmark
import io.ente.components.EnteTypography
import io.ente.components.LocalEntePalette

@Composable
public fun SignupConsent(
    agreed: Boolean,
    onAgreedChange: (Boolean) -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
) {
    SignupConsent(
        agreed,
        onAgreedChange,
        termsUrl = "https://ente.com/terms",
        privacyUrl = "https://ente.com/privacy",
        modifier = modifier,
        enabled = enabled,
    )
}

@Composable
public fun SignupConsent(
    agreed: Boolean,
    onAgreedChange: (Boolean) -> Unit,
    termsUrl: String,
    privacyUrl: String,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
) {
    val palette = LocalEntePalette.current
    val message = remember(termsUrl, privacyUrl) { Strings.signUpTerms(termsUrl, privacyUrl) }
    Row(modifier.offset(x = (-13).dp), verticalAlignment = Alignment.CenterVertically) {
        Checkmark(
            agreed,
            onAgreedChange,
            Modifier.semantics { contentDescription = message.text },
            enabled = enabled,
        )
        Text(
            if (enabled) message else AnnotatedString(message.text),
            style = EnteTypography.body,
            color = if (enabled) palette.mutedText else palette.disabledText,
        )
    }
}
