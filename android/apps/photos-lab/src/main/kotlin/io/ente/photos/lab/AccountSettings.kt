package io.ente.photos.lab

import android.app.Activity
import android.app.KeyguardManager
import android.hardware.biometrics.BiometricManager.Authenticators.BIOMETRIC_STRONG
import android.hardware.biometrics.BiometricManager.Authenticators.DEVICE_CREDENTIAL
import android.hardware.biometrics.BiometricPrompt
import android.os.Build
import android.os.CancellationSignal
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Check
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import io.ente.accounts.bindings.AuthenticationException
import io.ente.accounts.bindings.DeviceSession
import io.ente.accounts.bindings.SavedLogin
import io.ente.components.ActionButton
import io.ente.components.ActionVariant
import io.ente.components.Avatar
import io.ente.components.AvatarSize
import io.ente.components.EnteDivider
import io.ente.components.EnteRadius
import io.ente.components.EnteSpacing
import io.ente.components.EnteTypography
import io.ente.components.InfoRow
import io.ente.components.LocalEntePalette
import io.ente.components.MenuGroup
import io.ente.components.MenuRow
import io.ente.components.ThemeMode
import io.ente.components.settings.SettingsPage
import io.ente.photos.lab.authentication.ProtectedRecoveryKey
import io.ente.photos.lab.authentication.accountError
import java.text.DateFormat
import java.util.Date

@Composable
internal fun AccountSettings(
    model: AccountModel,
    login: SavedLogin,
    theme: ThemeMode,
    selectTheme: (ThemeMode) -> Unit,
    back: () -> Unit,
) {
    var sessions by rememberSaveable { mutableStateOf(false) }
    var recovery by remember { mutableStateOf(false) }
    BackHandler(onBack = back)
    if (sessions) {
        Sessions(model, login) { sessions = false }
        return
    }
    if (recovery) {
        RecoveryKey(model, login) { recovery = false }
        return
    }
    SettingsPage(Strings.settings, Strings.back, back, identifier = login.email) {
        Row(
            Modifier.padding(vertical = EnteSpacing.lg),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(EnteSpacing.lg),
        ) {
            Avatar(login.email, Modifier.clearAndSetSemantics {}, size = AvatarSize.Contact)
            Column {
                Text(login.email, style = EnteTypography.heading2)
                customServer(login.server)?.let {
                    Text(
                        it,
                        style = EnteTypography.mini,
                        color = LocalEntePalette.current.mutedText,
                    )
                }
            }
        }
        MenuGroup {
            MenuRow(Strings.activeSessions, { sessions = true }, showsChevron = true) {
                RowIcon(painterResource(R.drawable.devices))
            }
            EnteDivider()
            MenuRow(Strings.recoveryKey, { recovery = true }, showsChevron = true) {
                RowIcon(painterResource(R.drawable.key))
            }
            EnteDivider()
            AppearanceRow(theme, selectTheme)
        }
        LogoutButton(model, login)
    }
}

@Composable
private fun AppearanceRow(theme: ThemeMode, selectTheme: (ThemeMode) -> Unit) {
    val palette = LocalEntePalette.current
    var choosing by remember { mutableStateOf(false) }
    Box {
        MenuRow(Strings.appearance, { choosing = true }, subtitle = theme.label) {
            RowIcon(painterResource(R.drawable.contrast))
        }
        Box(Modifier.align(Alignment.BottomEnd)) {
            DropdownMenu(
                choosing,
                { choosing = false },
                shape = RoundedCornerShape(EnteRadius.button),
                containerColor = palette.surface,
            ) {
                ThemeMode.entries.forEach { mode ->
                    DropdownMenuItem(
                        { Text(mode.label) },
                        {
                            choosing = false
                            selectTheme(mode)
                        },
                        Modifier.semantics { selected = mode == theme },
                        trailingIcon = {
                            if (mode == theme) {
                                Icon(Icons.Outlined.Check, null, tint = palette.primary)
                            }
                        },
                    )
                }
            }
        }
    }
}

private val ThemeMode.label
    get() =
        when (this) {
            ThemeMode.System -> Strings.systemTheme
            ThemeMode.Light -> Strings.lightTheme
            ThemeMode.Dark -> Strings.darkTheme
        }

@Composable
private fun LogoutButton(model: AccountModel, login: SavedLogin) {
    var logout by remember(login.id) { mutableStateOf(false) }
    ActionButton(Strings.logout, { logout = true }, variant = ActionVariant.CriticalText)
    if (logout) {
        ConfirmRemoval(
            Strings.logOutOf(login.email),
            Strings.removeLoginDescription,
            Strings.logout,
            { logout = false },
        ) {
            model.logout(login.id)
        }
    }
}

@Composable
private fun Sessions(model: AccountModel, login: SavedLogin, back: () -> Unit) {
    var devices by remember { mutableStateOf<List<DeviceSession>?>(null) }
    var failure by remember { mutableStateOf<AuthenticationException?>(null) }
    BackHandler(onBack = back)
    LaunchedEffect(failure) {
        if (failure == null) {
            try {
                devices = model.devices(login)
            } catch (error: AuthenticationException) {
                failure = error
            }
        }
    }
    SettingsPage(Strings.activeSessions, Strings.back, back, identifier = login.email) {
        val date = remember { DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT) }
        when {
            failure is AuthenticationException.RestartRequired -> {
                Text(Strings.sessionExpired)
                ActionButton(Strings.logInAgain, { model.reauthenticate(login) })
            }
            failure != null -> {
                Text(checkNotNull(failure).accountError.message)
                ActionButton(Strings.retry, { failure = null }, variant = ActionVariant.Secondary)
            }
            devices == null ->
                CircularProgressIndicator(Modifier.align(Alignment.CenterHorizontally))
            else ->
                MenuGroup {
                    devices.orEmpty().forEachIndexed { index, device ->
                        if (index > 0) EnteDivider()
                        InfoRow(
                            if (device.current) Strings.thisDevice else device.device,
                            subtitle =
                                Strings.lastActive(
                                    date.format(Date(device.lastUsedMicros / 1_000))
                                ),
                        ) {
                            RowIcon(painterResource(R.drawable.devices))
                        }
                    }
                }
        }
    }
}

@Composable
private fun RecoveryKey(model: AccountModel, login: SavedLogin, back: () -> Unit) {
    val activity = LocalContext.current as ComponentActivity
    var unlocked by remember { mutableStateOf(false) }
    var words by remember { mutableStateOf<String?>(null) }
    var failure by remember { mutableStateOf<String?>(null) }
    val prompt =
        rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) {
            if (it.resultCode == Activity.RESULT_OK) unlocked = true else back()
        }
    BackHandler(onBack = back)
    DisposableEffect(activity) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_STOP && unlocked) {
                unlocked = false
                words = null
                back()
            }
        }
        activity.lifecycle.addObserver(observer)
        val cancellation = CancellationSignal()
        if (Build.VERSION.SDK_INT >= 30) {
            BiometricPrompt.Builder(activity)
                .setTitle(Strings.showRecoveryKey)
                .setAllowedAuthenticators(BIOMETRIC_STRONG or DEVICE_CREDENTIAL)
                .build()
                .authenticate(
                    cancellation,
                    activity.mainExecutor,
                    object : BiometricPrompt.AuthenticationCallback() {
                        override fun onAuthenticationSucceeded(
                            result: BiometricPrompt.AuthenticationResult
                        ) {
                            unlocked = true
                        }

                        override fun onAuthenticationError(code: Int, message: CharSequence) {
                            if (
                                code == BiometricPrompt.BIOMETRIC_ERROR_USER_CANCELED ||
                                    code == BiometricPrompt.BIOMETRIC_ERROR_CANCELED
                            )
                                back()
                            else failure = message.toString()
                        }
                    },
                )
        } else {
            val lock = activity.getSystemService(KeyguardManager::class.java)
            @Suppress("DEPRECATION")
            val intent = lock.createConfirmDeviceCredentialIntent(Strings.showRecoveryKey, null)
            if (intent == null) failure = Strings.devicePasscodeRequired else prompt.launch(intent)
        }
        onDispose {
            activity.lifecycle.removeObserver(observer)
            cancellation.cancel()
        }
    }
    if (unlocked) {
        LaunchedEffect(login.id) {
            try {
                words = model.recoveryWords(login)
            } catch (error: AuthenticationException) {
                failure = error.storageMessage
            }
        }
        words?.let { key ->
            SettingsPage(Strings.recoveryKey, Strings.back, back) { ProtectedRecoveryKey(key) }
        }
    }
    failure?.let { message ->
        AlertDialog(
            onDismissRequest = back,
            title = { Text(Strings.recoveryKeyUnavailable) },
            text = { Text(message) },
            confirmButton = { TextButton(onClick = back) { Text(Strings.ok) } },
        )
    }
}
