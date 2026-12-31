package io.ente.photos.lab.gallery

import android.content.SharedPreferences
import androidx.activity.ComponentActivity
import androidx.activity.result.contract.ActivityResultContracts.RequestMultiplePermissions
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import io.ente.devicemedia.MediaPermissionManager

private const val DeniedKey = "photo_access_denied"

internal class PhotoAccess(
    private val activity: ComponentActivity,
    private val preferences: SharedPreferences,
    private val manager: MediaPermissionManager,
    private val onResult: () -> Unit,
) {
    var blocked by mutableStateOf(false)
        private set

    private val required = manager.requiredReadPermissions()

    private val canExplain
        get() = required.any(activity::shouldShowRequestPermissionRationale)

    private val launcher =
        activity.registerForActivityResult(RequestMultiplePermissions()) { answers ->
            // Closing the dialog also reports a denial, but only a real one makes Android ask for
            // an explanation next time.
            if (answers.containsValue(true)) {
                preferences.edit().remove(DeniedKey).apply()
            } else if (canExplain) {
                preferences.edit().putBoolean(DeniedKey, true).apply()
            }
            refresh()
            onResult()
        }

    fun refresh() {
        if (manager.currentPermissions().hasAnyReadAccess) {
            preferences.edit().remove(DeniedKey).apply()
            blocked = false
        } else {
            blocked = preferences.getBoolean(DeniedKey, false) && !canExplain
        }
    }

    fun request() = launcher.launch(required.toTypedArray())

    fun openSettings() = activity.startActivity(manager.appSettingsIntent())
}
