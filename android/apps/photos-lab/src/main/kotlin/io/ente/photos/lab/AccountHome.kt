package io.ente.photos.lab

import androidx.activity.ComponentActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.MoreVert
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.vector.rememberVectorPainter
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import io.ente.accounts.LoginStore
import io.ente.accounts.bindings.PendingSignup
import io.ente.accounts.bindings.SavedLogin
import io.ente.components.ActionButton
import io.ente.components.ActionVariant
import io.ente.components.Avatar
import io.ente.components.AvatarSize
import io.ente.components.ConfirmDialog
import io.ente.components.EnteDivider
import io.ente.components.EnteSpacing
import io.ente.components.IconAction
import io.ente.components.IllustratedPage
import io.ente.components.LocalEntePalette
import io.ente.components.MenuGroup
import io.ente.components.MenuItem
import io.ente.components.MenuRow
import io.ente.components.ModalSheet
import io.ente.components.PopupMenu
import io.ente.components.RowIcon
import io.ente.components.ThemeMode
import io.ente.photos.lab.authentication.AccountPage

@Composable
internal fun AccountHome(
    model: AccountModel,
    gallery: LocalGalleryModel,
    login: SavedLogin,
    theme: ThemeMode,
    selectTheme: (ThemeMode) -> Unit,
) {
    var accounts by rememberSaveable { mutableStateOf(false) }
    var settings by rememberSaveable { mutableStateOf(false) }
    if (settings) {
        AccountSettings(model, login, theme, selectTheme) { settings = false }
        return
    }
    val activity = LocalContext.current as ComponentActivity
    val permissions = gallery.library.permissions
    val permissionLauncher =
        rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
            val canShowRationale =
                permissions
                    .requiredReadPermissions()
                    .any(activity::shouldShowRequestPermissionRationale)
            gallery.onPermissionResult(it, canShowRationale)
        }
    DisposableEffect(activity, gallery) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_RESUME) {
                gallery.start()
            } else if (event == Lifecycle.Event.ON_PAUSE) {
                gallery.stop()
            }
        }
        activity.lifecycle.addObserver(observer)
        onDispose {
            activity.lifecycle.removeObserver(observer)
            gallery.stop()
        }
    }
    Column(Modifier.safeDrawingPadding()) {
        Row(
            Modifier.fillMaxWidth()
                .heightIn(min = 64.dp)
                .padding(start = EnteSpacing.xl, end = EnteSpacing.md),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Wordmark()
            IconAction(
                { accounts = true },
                Modifier.semantics { contentDescription = Strings.accounts },
                size = 48.dp,
            ) {
                Avatar(login.email, Modifier.clearAndSetSemantics {}, size = AvatarSize.Large)
            }
        }
        if (gallery.active && gallery.permissions.hasAnyReadAccess && gallery.items.isNotEmpty()) {
            LocalGalleryGrid(gallery, login.email, Modifier.weight(1f).fillMaxWidth())
        } else {
            Box(Modifier.weight(1f).fillMaxWidth()) {
                EmptyGrid(Modifier.matchParentSize().clipToBounds())
                if (gallery.active) {
                    val canRead = gallery.permissions.hasAnyReadAccess
                    val error = gallery.errorMessage.takeIf { canRead }
                    IllustratedPage(
                        error ?: Strings.emptyLibrary,
                        Strings.signedInAs(login.email),
                        illustration = { Image(painterResource(R.drawable.ducky), null) },
                        actions = {
                            when {
                                canRead ->
                                    ActionButton(
                                        if (error == null) Strings.syncPhotos else Strings.retry,
                                        { gallery.syncNow() },
                                        variant = ActionVariant.Secondary,
                                    )
                                gallery.permissionPermanentlyDenied ->
                                    ActionButton(
                                        Strings.openSettings,
                                        { activity.startActivity(permissions.appSettingsIntent()) },
                                        variant = ActionVariant.Secondary,
                                    )
                                else ->
                                    ActionButton(
                                        Strings.connectPhotos,
                                        {
                                            permissionLauncher.launch(
                                                permissions.requiredReadPermissions().toTypedArray()
                                            )
                                        },
                                        variant = ActionVariant.Secondary,
                                    )
                            }
                        },
                    )
                }
            }
        }
    }
    if (accounts) {
        ModalSheet(Strings.accounts, { accounts = false }) { leave ->
            Column(verticalArrangement = Arrangement.spacedBy(EnteSpacing.lg)) {
                AccountList(model, leave)
                MenuGroup {
                    MenuRow(
                        Strings.settings,
                        { leave { settings = true } },
                        showsChevron = true,
                    ) {
                        RowIcon(rememberVectorPainter(Icons.Outlined.Settings))
                    }
                }
            }
        }
    }
}

@Composable
private fun EmptyGrid(modifier: Modifier) {
    val tile = LocalEntePalette.current.fill
    Canvas(modifier) {
        val gap = 2.dp.toPx()
        val side = (size.width - 3 * gap) / 4
        val rows = 5
        repeat(rows) { row ->
            repeat(4) { column ->
                drawRect(
                    tile,
                    Offset(column * (side + gap), row * (side + gap)),
                    Size(side, side),
                    alpha = 1f - row / rows.toFloat(),
                )
            }
        }
    }
}

@Composable
internal fun AccountChooser(model: AccountModel) {
    val pending = model.snapshot?.signup
    if (pending != null && model.snapshot?.logins.isNullOrEmpty()) {
        UnfinishedSignup(model, pending)
        return
    }
    AccountPage(
        Strings.chooseAccount,
        R.drawable.ducky_wave,
        onBack = null,
        onClose = null,
        actions = {},
    ) {
        AccountList(model) { it() }
    }
}

@Composable
private fun AccountList(model: AccountModel, leave: (() -> Unit) -> Unit) {
    MenuGroup {
        model.snapshot?.logins?.forEach { login ->
            val current = login.id == model.activeLogin?.id
            if (login.paused) {
                InactiveAccountRow(
                    login.email,
                    details(Strings.logInAgain, login.server),
                    label = Strings.logInAgainAs(login.email),
                    removal = Strings.logout,
                    confirmation = Strings.logOutOf(login.email),
                    message = Strings.removeLoginDescription,
                    open = { leave { model.reauthenticate(login) } },
                    remove = { model.logout(login.id) },
                )
            } else {
                MenuRow(
                    login.email,
                    { leave { if (!current) model.select(login) } },
                    Modifier.semantics {
                        contentDescription =
                            if (current) Strings.signedInAs(login.email)
                            else Strings.switchTo(login.email)
                    },
                    subtitle = details(null, login.server),
                    selected = current,
                ) {
                    Avatar(login.email, size = AvatarSize.Large)
                }
            }
            EnteDivider()
        }
        model.snapshot?.signup?.let { pending ->
            InactiveAccountRow(
                pending.email,
                details(Strings.finishSignup, pending.server),
                label = Strings.resumeSignup,
                removal = Strings.discardSignup,
                confirmation = Strings.discardSignupFor(pending.email),
                message = Strings.discardSignupDescription,
                open = { leave(model::resumeSignup) },
                remove = { model.logout(pending.id) },
            )
            EnteDivider()
        }
        MenuRow(Strings.addAccount, { leave(model::addAccount) }) {
            RowIcon(rememberVectorPainter(Icons.Outlined.Add))
        }
    }
}

private fun details(status: String?, server: String) =
    listOfNotNull(status, customServer(server)).joinToString(" · ")

internal fun customServer(server: String) = server.takeUnless { it == LoginStore.defaultServer }

@Composable
private fun InactiveAccountRow(
    email: String,
    detail: String,
    label: String,
    removal: String,
    confirmation: String,
    message: String,
    open: () -> Unit,
    remove: () -> Unit,
) {
    val palette = LocalEntePalette.current
    var options by remember { mutableStateOf(false) }
    var confirming by remember { mutableStateOf(false) }
    Row(verticalAlignment = Alignment.CenterVertically) {
        MenuRow(
            email,
            open,
            Modifier.weight(1f).semantics { contentDescription = label },
            subtitle = detail,
        ) {
            Avatar(email, Modifier.alpha(.5f), size = AvatarSize.Large)
        }
        Box {
            IconAction({ options = true }) {
                Icon(
                    Icons.Outlined.MoreVert,
                    Strings.moreOptions(email),
                    tint = palette.mutedText,
                )
            }
            PopupMenu(options, { options = false }) {
                MenuItem(
                    removal,
                    {
                        options = false
                        confirming = true
                    },
                    critical = true,
                )
            }
        }
    }
    if (confirming) {
        ConfirmDialog(confirmation, message, removal, { confirming = false }, confirm = remove)
    }
}

@Composable
private fun UnfinishedSignup(model: AccountModel, pending: PendingSignup) {
    var discard by remember { mutableStateOf(false) }
    AccountPage(
        Strings.finishSignup,
        R.drawable.ducky_wave,
        onBack = null,
        onClose = null,
        actions = {
            ActionButton(Strings.resumeSignup, model::resumeSignup)
            ActionButton(Strings.logInInstead, model::addAccount, variant = ActionVariant.Secondary)
            ActionButton(
                Strings.discardSignup,
                { discard = true },
                variant = ActionVariant.CriticalText,
            )
        },
    ) {
        Text(
            listOfNotNull(pending.email, customServer(pending.server)).joinToString("\n"),
            color = LocalEntePalette.current.mutedText,
        )
    }
    if (discard) {
        ConfirmDialog(
            Strings.discardSignupFor(pending.email),
            Strings.discardSignupDescription,
            Strings.discardSignup,
            { discard = false },
        ) {
            model.logout(pending.id)
        }
    }
}
