package io.ente.photos.lab

import android.app.Activity
import androidx.annotation.DrawableRes
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.spring
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.material3.Icon
import androidx.compose.material3.LocalContentColor
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.key
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.painter.Painter
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.core.view.WindowCompat
import io.ente.components.EnteSpacing
import io.ente.components.LocalEntePalette

@Composable
internal fun Wordmark(modifier: Modifier = Modifier, height: Dp = 26.dp) {
    Icon(painterResource(R.drawable.wordmark), Strings.ente, modifier.size(height * 3.2f, height))
}

@Composable
internal fun BrandBackdrop() {
    val palette = LocalEntePalette.current
    val window = (LocalContext.current as Activity).window
    DisposableEffect(palette.isDark) {
        val bars = WindowCompat.getInsetsController(window, window.decorView)
        bars.isAppearanceLightStatusBars = false
        onDispose { bars.isAppearanceLightStatusBars = !palette.isDark }
    }
    Image(
        painterResource(R.drawable.doodle),
        null,
        Modifier.fillMaxSize().background(palette.primaryDark),
        contentScale = ContentScale.Crop,
        colorFilter = ColorFilter.tint(Color.Black.copy(alpha = .06f)),
    )
}

@Composable
internal fun BrandHeader(
    @DrawableRes illustration: Int,
    modifier: Modifier = Modifier,
    navigation: (@Composable () -> Unit)?,
) {
    BoxWithConstraints(modifier.fillMaxWidth().clipToBounds()) {
        val fitsWordmark = maxHeight > 400.dp
        key(illustration) {
            val drop = remember { Animatable(1f) }
            LaunchedEffect(drop) {
                drop.animateTo(0f, spring(Spring.DampingRatioLowBouncy, Spring.StiffnessMediumLow))
            }
            Image(
                painterResource(illustration),
                null,
                Modifier.align(Alignment.BottomCenter)
                    .heightIn(max = 320.dp)
                    .fillMaxHeight(.72f)
                    .fillMaxWidth()
                    .graphicsLayer { translationY = size.height * drop.value },
                alignment = Alignment.BottomCenter,
            )
        }
        CompositionLocalProvider(LocalContentColor provides Color.White) {
            Box(
                Modifier.windowInsetsPadding(
                        WindowInsets.safeDrawing.only(
                            WindowInsetsSides.Top + WindowInsetsSides.Start
                        )
                    )
                    .height(64.dp)
                    .padding(horizontal = EnteSpacing.md),
                contentAlignment = Alignment.CenterStart,
            ) {
                if (navigation != null) {
                    navigation()
                } else {
                    AnimatedVisibility(fitsWordmark, enter = fadeIn(), exit = fadeOut()) {
                        Wordmark(Modifier.padding(start = EnteSpacing.md))
                    }
                }
            }
        }
    }
}

@Composable
internal fun RowIcon(painter: Painter) {
    Icon(painter, null, Modifier.size(24.dp), tint = LocalEntePalette.current.text)
}
