package io.ente.space.account

import android.app.Activity
import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.content.ContextWrapper
import android.content.Intent
import android.os.Build
import android.os.PersistableBundle
import android.view.WindowManager
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Lock
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontFamily
import io.ente.accounts.bindings.AuthenticationException
import io.ente.components.ActionButton
import io.ente.components.ActionVariant
import io.ente.components.ConfirmDialog
import io.ente.components.LocalEntePalette
import io.ente.space.R
import io.ente.space.SpaceAccount
import io.ente.space.ui.Gap
import io.ente.space.ui.Ink
import io.ente.space.ui.SpaceShape
import io.ente.space.ui.SpaceType

@Composable
internal fun RecoveryKeyPage(account: SpaceAccount) {
    var words by remember { mutableStateOf<String?>(null) }
    var failure by remember { mutableStateOf<Int?>(null) }
    var confirming by remember { mutableStateOf(false) }
    LaunchedEffect(failure == null) {
        if (failure != null) return@LaunchedEffect
        try {
            words = account.recoveryWords()
        } catch (error: AuthenticationException) {
            failure = error.storageMessage
        }
    }
    AccountPage(
        stringResource(R.string.account_recovery_key),
        Icons.Rounded.Lock,
        actions = {
            if (failure == null) {
                ActionButton(
                    stringResource(R.string.account_continue),
                    { confirming = true },
                    enabled = words != null,
                )
            } else {
                ActionButton(stringResource(R.string.account_retry), { failure = null })
            }
        },
    ) {
        words?.let { Words(it) }
        failure?.let { Text(stringResource(it), color = LocalEntePalette.current.danger) }
    }
    if (confirming) {
        ConfirmDialog(
            stringResource(R.string.account_recovery_key_question),
            stringResource(R.string.account_recovery_key_note),
            stringResource(R.string.account_recovery_key_saved),
            { confirming = false },
            variant = ActionVariant.Primary,
            confirm = account::recoveryKeySaved,
        )
    }
}

// The shared RecoveryKeyView draws white words on the palette's darker primary, which is a light
// cream in Space.
@Composable
private fun Words(words: String) {
    val context = LocalContext.current
    val palette = LocalEntePalette.current
    val title = stringResource(R.string.account_recovery_key)
    val share = stringResource(R.string.account_recovery_key_share)
    var copied by remember { mutableStateOf(false) }
    DisposableEffect(context) {
        val window =
            generateSequence(context) { (it as? ContextWrapper)?.baseContext }
                .filterIsInstance<Activity>()
                .first()
                .window
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        onDispose { window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE) }
    }
    Text(stringResource(R.string.account_recovery_key_note), color = palette.mutedText)
    Text(
        words,
        Modifier.fillMaxWidth().clip(SpaceShape.xl).background(Ink.lifted).padding(Gap.xl),
        style = SpaceType.prose.copy(fontFamily = FontFamily.Monospace),
    )
    Row(horizontalArrangement = Arrangement.spacedBy(Gap.sm)) {
        ActionButton(
            stringResource(
                if (copied) R.string.account_recovery_key_copied
                else R.string.account_recovery_key_copy
            ),
            {
                copy(context, title, words)
                copied = true
            },
            Modifier.weight(1f),
            variant = ActionVariant.Secondary,
        )
        ActionButton(
            stringResource(R.string.account_recovery_key_save),
            {
                val send =
                    Intent(Intent.ACTION_SEND)
                        .setType("text/plain")
                        .putExtra(Intent.EXTRA_TEXT, words)
                context.startActivity(Intent.createChooser(send, share))
            },
            Modifier.weight(1f),
            variant = ActionVariant.Secondary,
        )
    }
    Text(stringResource(R.string.account_recovery_key_keep), color = palette.mutedText)
}

private fun copy(context: Context, label: String, words: String) {
    val clip = ClipData.newPlainText(label, words)
    if (Build.VERSION.SDK_INT >= 33) {
        clip.description.extras =
            PersistableBundle().apply { putBoolean(ClipDescription.EXTRA_IS_SENSITIVE, true) }
    }
    context.getSystemService(ClipboardManager::class.java).setPrimaryClip(clip)
}
