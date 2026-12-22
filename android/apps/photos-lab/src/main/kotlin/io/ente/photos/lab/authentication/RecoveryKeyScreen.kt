package io.ente.photos.lab.authentication

import android.app.Activity
import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.ContextWrapper
import android.content.Intent
import android.os.Build
import android.os.PersistableBundle
import android.view.WindowManager
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.ui.platform.LocalContext
import io.ente.accounts.ui.RecoveryKeyView
import io.ente.photos.lab.Strings

@Composable
fun RecoveryKeyScreen(words: String, onClose: () -> Unit) {
    AccountPage(Strings.recoveryKey, onClose, actions = {}) { ProtectedRecoveryKey(words) }
}

@Composable
internal fun ProtectedRecoveryKey(words: String) {
    val context = LocalContext.current
    DisposableEffect(context) {
        val window =
            generateSequence(context) { (it as? ContextWrapper)?.baseContext }
                .filterIsInstance<Activity>()
                .first()
                .window
        val flag = WindowManager.LayoutParams.FLAG_SECURE
        val added = window.attributes.flags and flag == 0
        if (added) window.addFlags(flag)
        onDispose { if (added) window.clearFlags(flag) }
    }
    RecoveryKeyView(
        words,
        onCopy = {
            val clip = ClipData.newPlainText(Strings.recoveryKey, words)
            if (Build.VERSION.SDK_INT >= 33) {
                clip.description.extras =
                    PersistableBundle().apply {
                        putBoolean(ClipDescription.EXTRA_IS_SENSITIVE, true)
                    }
            }
            context.getSystemService(ClipboardManager::class.java).setPrimaryClip(clip)
        },
        onSave = {
            val share =
                Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, words)
            context.startActivity(Intent.createChooser(share, Strings.shareRecoveryKey))
        },
    )
}
