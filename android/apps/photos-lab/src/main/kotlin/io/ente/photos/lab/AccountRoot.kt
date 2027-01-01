package io.ente.photos.lab

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.key
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import io.ente.components.ActionButton
import io.ente.components.ConfirmDialog
import io.ente.components.EnteSpacing
import io.ente.components.MessageDialog
import io.ente.components.ThemeMode
import io.ente.photos.lab.authentication.AuthenticationPage
import io.ente.photos.lab.gallery.LocalGalleryModel
import io.ente.photos.lab.gallery.PhotoAccess

@Composable
internal fun AccountRoot(
    model: AccountModel,
    gallery: LocalGalleryModel,
    access: PhotoAccess,
    theme: ThemeMode,
    selectTheme: (ThemeMode) -> Unit,
) {
    val login = model.activeLogin
    val authentication = model.authentication
    val error = model.error
    DisposableEffect(login == null) {
        if (login == null) gallery.onLoggedOut()
        onDispose {}
    }
    when {
        authentication != null ->
            key(authentication) {
                AuthenticationPage(
                    authentication,
                    dismissible = model.hasAccounts,
                    onBack = model::changeEmail,
                    onClose = model::closeForm,
                )
            }
        login != null && model.showsNewRecoveryKey -> key(login.id) { NewRecoveryKey(model, login) }
        login != null ->
            key(login.id) { AccountHome(model, gallery, access, login, theme, selectTheme) }
        model.hasAccounts -> AccountChooser(model)
        error != null ->
            Column(
                Modifier.fillMaxSize().safeDrawingPadding().padding(EnteSpacing.lg),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement =
                    Arrangement.spacedBy(EnteSpacing.lg, Alignment.CenterVertically),
            ) {
                Text(error.message, textAlign = TextAlign.Center)
                ActionButton(Strings.tryAgain, model::restore)
            }
        else ->
            Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                Wordmark(height = 40.dp)
            }
    }
    if (error != null && (authentication != null || model.hasAccounts)) {
        val damaged = error.damagedLogin
        if (damaged != null) {
            ConfirmDialog(Strings.accounts, error.message, Strings.remove, model::dismissError) {
                model.logout(damaged.id)
            }
        } else {
            MessageDialog(null, error.message, model::dismissError)
        }
    }
}
