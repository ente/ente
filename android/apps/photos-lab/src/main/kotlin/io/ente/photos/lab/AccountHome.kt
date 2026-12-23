package io.ente.photos.lab

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.MoreVert
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.vector.rememberVectorPainter
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import io.ente.accounts.LoginStore
import io.ente.accounts.bindings.PendingSignup
import io.ente.accounts.bindings.SavedLogin
import io.ente.components.ActionButton
import io.ente.components.ActionVariant
import io.ente.components.Avatar
import io.ente.components.AvatarSize
import io.ente.components.EnteDivider
import io.ente.components.EnteSpacing
import io.ente.components.EnteTypography
import io.ente.components.IconAction
import io.ente.components.LocalEntePalette
import io.ente.components.MenuGroup
import io.ente.components.MenuRow
import io.ente.components.SheetContent
import io.ente.components.ThemeMode
import io.ente.photos.lab.authentication.AccountPage
import kotlinx.coroutines.launch

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun AccountHome(
    model: AccountModel,
    login: SavedLogin,
    theme: ThemeMode,
    selectTheme: (ThemeMode) -> Unit,
) {
    val palette = LocalEntePalette.current
    val scope = rememberCoroutineScope()
    val sheet = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    var accounts by rememberSaveable { mutableStateOf(false) }
    var settings by rememberSaveable { mutableStateOf(false) }
    if (settings) {
        AccountSettings(model, login, theme, selectTheme) { settings = false }
        return
    }
    fun leave(action: () -> Unit) {
        scope
            .launch { sheet.hide() }
            .invokeOnCompletion {
                accounts = false
                action()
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
        Box(Modifier.weight(1f).fillMaxWidth()) {
            EmptyGrid(Modifier.matchParentSize())
            Column(
                Modifier.align(Alignment.Center)
                    .verticalScroll(rememberScrollState())
                    .padding(horizontal = 32.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Image(painterResource(R.drawable.ducky), null, Modifier.height(200.dp))
                Text(
                    Strings.emptyLibrary,
                    Modifier.padding(top = 24.dp, bottom = EnteSpacing.sm).semantics { heading() },
                    style = EnteTypography.display2,
                    textAlign = TextAlign.Center,
                )
                Text(
                    Strings.signedInAs(login.email),
                    color = palette.mutedText,
                    textAlign = TextAlign.Center,
                )
            }
        }
    }
    if (accounts) {
        ModalBottomSheet(
            onDismissRequest = { accounts = false },
            sheetState = sheet,
            containerColor = palette.background,
            dragHandle = null,
        ) {
            SheetContent(
                Strings.accounts,
                Modifier.verticalScroll(rememberScrollState()),
                dismiss = { leave {} },
            ) {
                Column(verticalArrangement = Arrangement.spacedBy(EnteSpacing.lg)) {
                    AccountList(model, ::leave)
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
            DropdownMenu(options, { options = false }, containerColor = palette.surface) {
                DropdownMenuItem(
                    { Text(removal, color = palette.danger) },
                    {
                        options = false
                        confirming = true
                    },
                )
            }
        }
    }
    if (confirming) {
        ConfirmRemoval(confirmation, message, removal, { confirming = false }) {
            confirming = false
            remove()
        }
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
        ConfirmRemoval(
            Strings.discardSignupFor(pending.email),
            Strings.discardSignupDescription,
            Strings.discardSignup,
            { discard = false },
        ) {
            model.logout(pending.id)
        }
    }
}
