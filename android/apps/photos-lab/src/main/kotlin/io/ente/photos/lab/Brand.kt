package io.ente.photos.lab

import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.GenericShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.graphics.painter.Painter
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import io.ente.components.EnteSpacing
import io.ente.components.LocalEntePalette
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.sin

@Composable
internal fun Wordmark(modifier: Modifier = Modifier, height: Dp = 26.dp) {
    Icon(painterResource(R.drawable.wordmark), "Ente", modifier.size(height * 3.2f, height))
}

@Composable
internal fun Hero(modifier: Modifier = Modifier) {
    val palette = LocalEntePalette.current
    Box(
        modifier.fillMaxWidth().clip(RoundedCornerShape(40.dp)).background(palette.primarySurface),
        contentAlignment = Alignment.Center,
    ) {
        Image(
            painterResource(R.drawable.doodle),
            null,
            Modifier.matchParentSize(),
            contentScale = ContentScale.Crop,
            colorFilter = ColorFilter.tint(palette.primary.copy(alpha = .16f)),
        )
        Box(
            Modifier.padding(EnteSpacing.xl)
                .aspectRatio(1f)
                .clip(Cookie)
                .background(palette.primaryDark),
            contentAlignment = Alignment.Center,
        ) {
            Image(painterResource(R.drawable.ducky), null, Modifier.fillMaxWidth(.78f))
        }
    }
}

@Composable
internal fun RowIcon(painter: Painter) {
    val palette = LocalEntePalette.current
    Box(
        Modifier.size(40.dp).background(palette.primarySurface, CircleShape),
        contentAlignment = Alignment.Center,
    ) {
        Icon(painter, null, Modifier.size(22.dp), tint = palette.primary)
    }
}

private val Cookie = GenericShape { size, _ ->
    val steps = 360
    repeat(steps) { step ->
        val angle = 2 * PI * step / steps
        val radius = size.width / 2 * (.94 + .06 * cos(12 * angle))
        val x = (size.width / 2 + radius * cos(angle)).toFloat()
        val y = (size.height / 2 + radius * sin(angle)).toFloat()
        if (step == 0) moveTo(x, y) else lineTo(x, y)
    }
    close()
}
