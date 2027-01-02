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
    onResult: () -> Unit,
) {
    var blocked by mutableStateOf(false)
        private set

    private val required = manager.requiredReadPermissions()

    private val canExplain
        get() = required.any(activity::shouldShowRequestPermissionRationale)

    private val launcher =
        activity.registerForActivityResult(RequestMultiplePermissions()) {
            refresh()
            onResult()
        }

    fun refresh() {
        val hasAccess = manager.currentPermissions().hasAnyReadAccess
        val wasDenied = preferences.getBoolean(DeniedKey, false)
        val canRetry = !hasAccess && canExplain
        if (hasAccess && wasDenied) {
            preferences.edit().remove(DeniedKey).apply()
        } else if (canRetry && !wasDenied) {
            preferences.edit().putBoolean(DeniedKey, true).apply()
        }
        blocked = !hasAccess && wasDenied && !canRetry
    }

    fun request() = launcher.launch(required.toTypedArray())

    fun openSettings() = activity.startActivity(manager.appSettingsIntent())
}
