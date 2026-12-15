package io.ente.accounts.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import io.ente.components.ActionButton
import io.ente.components.ActionSize
import io.ente.components.ActionVariant
import io.ente.components.EnteSpacing
import io.ente.components.EnteTypography
import io.ente.components.LocalEntePalette
import io.ente.components.VerificationCodeField

@Composable
public fun EmailVerificationFields(
    email: String,
    code: String,
    onCodeChange: (String) -> Unit,
    onSubmit: () -> Unit,
    onResend: () -> Unit,
    modifier: Modifier = Modifier,
    error: String? = null,
    resendInSeconds: Int = 0,
    enabled: Boolean = true,
) {
    val palette = LocalEntePalette.current
    Column(
        modifier.fillMaxWidth(),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(EnteSpacing.sm),
    ) {
        Text(
            Strings.weHaveSentCode(email),
            style = EnteTypography.body,
            color = palette.text,
            textAlign = TextAlign.Center,
        )
        Text(
            Strings.checkInboxAndSpamFolder,
            style = EnteTypography.body,
            color = palette.mutedText,
            textAlign = TextAlign.Center,
        )
        VerificationCodeField(
            Strings.verificationCode,
            code,
            onCodeChange,
            modifier = Modifier.padding(top = 24.dp),
            error = error,
            enabled = enabled,
            keyboardActions = KeyboardActions(onDone = { onSubmit() }),
        )
        ActionButton(
            if (resendInSeconds > 0) Strings.resendCodeInSeconds(resendInSeconds)
            else Strings.resendCode,
            onResend,
            modifier = Modifier.align(Alignment.End),
            variant = ActionVariant.Link,
            size = ActionSize.Small,
            enabled = enabled && resendInSeconds <= 0,
        )
    }
}
