package io.ente.photos.lab

import android.graphics.Bitmap
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.unit.dp
import io.ente.components.ActionButton
import io.ente.components.ActionSize
import io.ente.components.ActionVariant
import io.ente.components.EnteSpacing
import io.ente.components.EnteTypography
import io.ente.components.LocalEntePalette
import io.ente.localmedia.bindings.MediaType
import io.ente.localmedia.bindings.VisibleAsset
import java.util.Locale

@Composable
internal fun LocalGalleryGrid(
    gallery: LocalGalleryModel,
    email: String,
    modifier: Modifier = Modifier,
) {
    val palette = LocalEntePalette.current
    Column(modifier.fillMaxSize()) {
        Column(
            Modifier.fillMaxWidth().padding(horizontal = EnteSpacing.lg, vertical = EnteSpacing.xs),
            verticalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            Text(
                Strings.signedInAs(email),
                style = EnteTypography.mini,
                color = palette.mutedText,
            )
            Row(
                Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                val summary =
                    gallery.lastSync?.let { sync ->
                        "${gallery.items.size} shown · ${gallery.albums.size} albums · ${sync.elapsedMs}ms"
                    } ?: "${gallery.items.size} shown · ${gallery.albums.size} albums"
                Text(summary, style = EnteTypography.mini, color = palette.mutedText)
            }
            gallery.errorMessage?.let { err ->
                Row(
                    Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(EnteSpacing.sm),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        err,
                        style = EnteTypography.mini,
                        color = palette.danger,
                        modifier = Modifier.weight(1f),
                    )
                    ActionButton(
                        Strings.retry,
                        { gallery.syncNow() },
                        variant = ActionVariant.Link,
                        size = ActionSize.Small,
                    )
                }
            }
        }
        LazyVerticalGrid(
            columns = GridCells.Fixed(3),
            modifier = Modifier.weight(1f).fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(2.dp),
            verticalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            val items = gallery.items
            items(items, key = { it.sourceId }) { asset ->
                if (asset.sourceId == items.last().sourceId) {
                    gallery.nextCursor?.let { cursor ->
                        LaunchedEffect(cursor) { gallery.loadMore(cursor) }
                    }
                }
                LocalAssetTile(gallery, asset)
            }
        }
    }
}

@Composable
private fun LocalAssetTile(gallery: LocalGalleryModel, asset: VisibleAsset) {
    val palette = LocalEntePalette.current
    var bitmap by
        remember(asset.sourceId, asset.visibilityEpoch, asset.revisionStamp) {
            mutableStateOf<Bitmap?>(null)
        }
    LaunchedEffect(asset.sourceId, asset.visibilityEpoch, asset.revisionStamp) {
        bitmap = gallery.loadVisibleThumbnail(asset)
    }
    Box(Modifier.aspectRatio(1f).background(palette.fill), contentAlignment = Alignment.BottomEnd) {
        val loaded = bitmap
        if (loaded != null) {
            Image(
                bitmap = loaded.asImageBitmap(),
                contentDescription = null,
                contentScale = ContentScale.Crop,
                modifier = Modifier.fillMaxSize(),
            )
        }
        if (asset.mediaType == MediaType.VIDEO) {
            asset.durationMs?.let { ms ->
                val secs = (ms / 1_000L).coerceAtLeast(0L)
                val label = String.format(Locale.US, "%d:%02d", secs / 60L, secs % 60L)
                Text(
                    label,
                    style = EnteTypography.mini,
                    color = Color.White,
                    modifier =
                        Modifier.padding(4.dp)
                            .background(Color.Black.copy(alpha = 0.6f))
                            .padding(horizontal = 4.dp, vertical = 1.dp),
                )
            }
        }
    }
}
