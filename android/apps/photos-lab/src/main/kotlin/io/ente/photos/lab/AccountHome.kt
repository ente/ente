package io.ente.photos.lab

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.Check
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.Menu
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material3.DrawerValue
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalDrawerSheet
import androidx.compose.material3.ModalNavigationDrawer
import androidx.compose.material3.Text
import androidx.compose.material3.rememberDrawerState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import io.ente.accounts.LoginStore
import io.ente.accounts.bindings.PendingSignup
import io.ente.accounts.bindings.SavedLogin
import io.ente.components.ActionButton
import io.ente.components.ActionVariant
import io.ente.components.Avatar
import io.ente.components.AvatarSize
import io.ente.components.EnteRadius
import io.ente.components.EnteSpacing
import io.ente.components.EnteTypography
import io.ente.components.IconAction
import io.ente.components.IllustratedPage
import io.ente.components.InfoRow
import io.ente.components.LocalEntePalette
import io.ente.components.MenuGroup
import io.ente.components.MenuRow
import io.ente.components.ThemeMode
import kotlinx.coroutines.launch

@Composable
internal fun AccountHome(
    model: AccountModel,
    login: SavedLogin,
    theme: ThemeMode,
    selectTheme: (ThemeMode) -> Unit,
) {
    val palette = LocalEntePalette.current
    val drawer = rememberDrawerState(DrawerValue.Closed)
    val scope = rememberCoroutineScope()
    var settings by remember { mutableStateOf(false) }
    if (settings) {
        AccountSettings(model, login, theme, selectTheme) { settings = false }
        return
    }
    fun close() {
        scope.launch { drawer.close() }
    }
    BackHandler(drawer.isOpen) { close() }
    ModalNavigationDrawer(
        drawerState = drawer,
        drawerContent = {
            ModalDrawerSheet(
                drawerContainerColor = palette.background,
                modifier = Modifier.fillMaxWidth(.86f),
            ) {
                Column(
                    Modifier.verticalScroll(rememberScrollState()).padding(EnteSpacing.lg),
                    verticalArrangement = Arrangement.spacedBy(EnteSpacing.lg),
                ) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(Strings.accounts, Modifier.weight(1f), style = EnteTypography.display2)
                        IconAction(::close) { Icon(Icons.Outlined.Close, Strings.closeMenu) }
                    }
                    AccountList(model, ::close)
                    model.snapshot?.signup?.let { PendingAccount(model, it) }
                    MenuGroup {
                        MenuRow(Strings.addAccount, model::addAccount) {
                            Icon(Icons.Outlined.Add, null)
                        }
                    }
                    MenuGroup {
                        MenuRow(
                            Strings.settings,
                            {
                                close()
                                settings = true
                            },
                            showsChevron = true,
                        ) {
                            Icon(Icons.Outlined.Settings, null)
                        }
                    }
                }
            }
        },
    ) {
        Column(Modifier.safeDrawingPadding()) {
            Row(
                Modifier.fillMaxWidth().heightIn(min = 60.dp).padding(horizontal = EnteSpacing.md),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(EnteSpacing.sm),
            ) {
                IconAction({ scope.launch { drawer.open() } }) {
                    Icon(Icons.Outlined.Menu, Strings.openMenu)
                }
                Text(stringResource(R.string.app_name), style = EnteTypography.display2)
            }
            IllustratedPage(
                Strings.emptyLibrary,
                Strings.signedInAs(login.email),
                illustration = {
                    Image(
                        painterResource(R.drawable.photos_lab),
                        null,
                        Modifier.size(88.dp),
                    )
                },
                actions = {},
                footer = {},
            )
        }
    }
}

@Composable
internal fun AccountList(model: AccountModel, close: () -> Unit) {
    val palette = LocalEntePalette.current
    model.snapshot?.logins?.forEach { login ->
        val current = login.id == model.activeLogin?.id
        Row(
            Modifier.fillMaxWidth()
                .clip(RoundedCornerShape(EnteRadius.large))
                .background(if (current) palette.primarySurface else palette.surface)
                .clickable(role = Role.Button) {
                    close()
                    if (!current) model.select(login)
                }
                .semantics {
                    selected = current
                    contentDescription =
                        when {
                            login.paused -> Strings.logInAgainAs(login.email)
                            current -> Strings.signedInAs(login.email)
                            else -> Strings.switchTo(login.email)
                        }
                },
            verticalAlignment = Alignment.CenterVertically,
        ) {
            InfoRow(login.email, Modifier.weight(1f), customServer(login.server)) {
                Avatar(login.email, size = AvatarSize.Large)
            }
            if (current)
                Icon(
                    Icons.Outlined.Check,
                    null,
                    Modifier.padding(end = EnteSpacing.lg),
                    tint = palette.primary,
                )
            if (login.paused)
                Text(
                    Strings.logInAgain,
                    Modifier.padding(end = EnteSpacing.lg),
                    color = palette.primary,
                )
        }
        if (login.paused) LogoutButton(model, login)
    }
}

@Composable
internal fun PendingAccount(model: AccountModel, pending: PendingSignup) {
    var discard by remember { mutableStateOf(false) }
    Column(
        Modifier.padding(EnteSpacing.lg),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(EnteSpacing.md),
    ) {
        Text(Strings.finishSignup, style = EnteTypography.heading2)
        Text(pending.email, style = EnteTypography.bodyBold)
        customServer(pending.server)?.let { Text(it, style = EnteTypography.mini) }
        ActionButton(Strings.resumeSignup, model::resumeSignup)
        if (model.snapshot?.logins.isNullOrEmpty()) {
            ActionButton(Strings.logInInstead, model::addAccount, variant = ActionVariant.Secondary)
        }
        ActionButton(
            Strings.discardSignup,
            { discard = true },
            variant = ActionVariant.CriticalText,
        )
        if (discard) {
            ConfirmRemoval(
                Strings.discardSignupFor(pending.email),
                Strings.discardSignupDescription,
                Strings.discardChanges,
                { discard = false },
            ) {
                model.logout(pending.id)
            }
        }
    }
}

private fun customServer(server: String) = server.takeUnless { it == LoginStore.defaultServer }
