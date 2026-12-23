package io.ente.photos.lab.authentication

import androidx.activity.compose.BackHandler
import androidx.annotation.DrawableRes
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material3.Icon
import androidx.compose.runtime.Composable
import androidx.compose.ui.unit.dp
import io.ente.components.FormPage
import io.ente.components.IconAction
import io.ente.components.IconActionKind
import io.ente.photos.lab.BrandBackdrop
import io.ente.photos.lab.BrandHeader
import io.ente.photos.lab.Strings

@Composable
internal fun AccountPage(
    title: String,
    @DrawableRes illustration: Int,
    onBack: (() -> Unit)?,
    onClose: (() -> Unit)?,
    actions: @Composable ColumnScope.() -> Unit,
    content: @Composable ColumnScope.() -> Unit,
) {
    val leave = onBack ?: onClose
    BackHandler(leave != null) { leave?.invoke() }
    val navigation: (@Composable () -> Unit)? = leave?.let {
        {
            IconAction(it, kind = IconActionKind.OnMedia, size = 48.dp) {
                Icon(
                    if (onBack != null) Icons.AutoMirrored.Outlined.ArrowBack
                    else Icons.Outlined.Close,
                    if (onBack != null) Strings.back else Strings.close,
                )
            }
        }
    }
    FormPage(
        title,
        backdrop = { BrandBackdrop() },
        header = { BrandHeader(illustration, it, navigation) },
        actions = actions,
        content = content,
    )
}
