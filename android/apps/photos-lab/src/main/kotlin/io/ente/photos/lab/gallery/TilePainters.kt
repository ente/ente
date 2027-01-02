package io.ente.photos.lab.gallery

import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Favorite
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.remember
import androidx.compose.ui.graphics.painter.Painter
import androidx.compose.ui.graphics.vector.rememberVectorPainter
import androidx.compose.ui.res.painterResource
import io.ente.photos.lab.R

@Immutable
internal class TilePainters(
    val play: Painter,
    val heart: Painter,
    val slowMotion: Painter,
)

@Composable
internal fun rememberTilePainters(): TilePainters {
    val play = rememberVectorPainter(Icons.Filled.PlayArrow)
    val heart = rememberVectorPainter(Icons.Filled.Favorite)
    val slowMotion = painterResource(R.drawable.slow_motion)
    return remember(play, heart, slowMotion) { TilePainters(play, heart, slowMotion) }
}
