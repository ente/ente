package io.ente.accounts.ui

import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import io.ente.components.ActionButton
import io.ente.components.ActionVariant
import io.ente.components.EnteSpacing
import io.ente.components.SheetContent

@Composable
public fun SignOutOtherDevicesPrompt(
    onKeepSignedIn: () -> Unit,
    onSignOut: () -> Unit,
    onDismiss: () -> Unit,
    modifier: Modifier = Modifier,
) {
    SheetContent(
        title = Strings.signOutFromOtherDevices,
        message = Strings.signOutOtherBody,
        dismiss = onDismiss,
        modifier = modifier,
    ) {
        ActionButton(Strings.doNotSignOut, onKeepSignedIn)
        ActionButton(
            Strings.signOutOtherDevices,
            onSignOut,
            modifier = Modifier.padding(top = EnteSpacing.sm),
            variant = ActionVariant.CriticalText,
        )
    }
}
