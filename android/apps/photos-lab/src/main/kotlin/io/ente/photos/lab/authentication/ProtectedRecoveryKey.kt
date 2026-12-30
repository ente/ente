package io.ente.photos.lab.authentication

import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Intent
import android.os.Build
import android.os.PersistableBundle
import androidx.compose.runtime.Composable
import androidx.compose.ui.platform.LocalContext
import io.ente.accounts.ui.RecoveryKeyView
import io.ente.accounts.ui.SecureRecoveryKeyWindow
import io.ente.photos.lab.Strings

@Composable
internal fun ProtectedRecoveryKey(words: String) {
    val context = LocalContext.current
    SecureRecoveryKeyWindow()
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
