package io.ente.photos.lab.gallery

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.unit.dp
import io.ente.components.ActionButton
import io.ente.components.EnteTypography
import io.ente.components.IllustratedPage
import io.ente.components.LocalEntePalette
import io.ente.photos.lab.R
import io.ente.photos.lab.Strings

@Composable
internal fun AskForAccess(access: PhotoAccess, padding: PaddingValues) {
    if (access.blocked) {
        Message(Strings.accessOffTitle, Strings.accessOffMessage, padding) {
            ActionButton(Strings.openSettings, access::openSettings)
        }
    } else {
        Message(Strings.askTitle, Strings.askMessage, padding) {
            ActionButton(Strings.continueLabel, access::request)
        }
    }
}

@Composable
internal fun NothingSelected(access: PhotoAccess, padding: PaddingValues) {
    Message(Strings.nothingSelectedTitle, Strings.nothingSelectedMessage, padding) {
        ActionButton(Strings.selectPhotos, access::request)
    }
}

@Composable
internal fun NoPhotos(padding: PaddingValues) =
    Message(Strings.noPhotosTitle, Strings.noPhotosMessage, padding) {}

@Composable
private fun Message(
    title: String,
    text: String,
    padding: PaddingValues,
    action: @Composable () -> Unit,
) {
    IllustratedPage(
        title,
        text,
        Modifier.padding(padding),
        illustration = { Image(painterResource(R.drawable.ducky), null) },
        actions = action,
    )
}

@Composable
internal fun FindingPhotos(padding: PaddingValues) {
    val tile = MaterialTheme.colorScheme.surfaceContainerHighest
    val shown = remember { Animatable(0f) }
    LaunchedEffect(Unit) { shown.animateTo(1f, tween(400, delayMillis = 400)) }
    Box(
        Modifier.fillMaxSize().padding(padding).graphicsLayer { alpha = shown.value },
        contentAlignment = Alignment.Center,
    ) {
        Canvas(Modifier.matchParentSize().padding(horizontal = 8.dp)) {
            val gap = 2.dp.toPx()
            val side = (size.width - 2 * gap) / 3
            val rows = (size.height / side).toInt()
            repeat(rows * 3) { index ->
                val row = index / 3
                drawRoundRect(
                    tile,
                    Offset(index % 3 * (side + gap), row * (side + gap)),
                    Size(side, side),
                    CornerRadius(gap),
                    alpha = 1f - row / rows.toFloat(),
                )
            }
        }
        Text(
            Strings.finding,
            style = EnteTypography.bodyBold,
            color = LocalEntePalette.current.text,
        )
    }
}
