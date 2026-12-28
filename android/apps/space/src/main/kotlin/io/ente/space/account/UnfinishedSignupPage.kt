package io.ente.space.account

import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Person
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.res.stringResource
import io.ente.accounts.bindings.PendingSignup
import io.ente.components.ActionButton
import io.ente.components.ActionVariant
import io.ente.components.ConfirmDialog
import io.ente.components.LocalEntePalette
import io.ente.space.R
import io.ente.space.SpaceAccount

@Composable
internal fun UnfinishedSignupPage(account: SpaceAccount, pending: PendingSignup) {
    var discarding by remember { mutableStateOf(false) }
    AccountPage(
        stringResource(R.string.account_unfinished_title),
        Icons.Rounded.Person,
        onClose = account::closeForm,
        actions = {
            ActionButton(
                stringResource(R.string.account_unfinished_resume),
                { account.resumeSignup(pending) },
            )
            ActionButton(
                stringResource(R.string.account_unfinished_discard),
                { discarding = true },
                variant = ActionVariant.CriticalText,
            )
        },
    ) {
        Text(pending.email, color = LocalEntePalette.current.mutedText)
    }
    if (discarding) {
        ConfirmDialog(
            stringResource(R.string.account_unfinished_discard_title, pending.email),
            stringResource(R.string.account_unfinished_discard_body),
            stringResource(R.string.account_unfinished_discard),
            { discarding = false },
        ) {
            account.discardSignup(pending)
        }
    }
}
