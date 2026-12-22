package io.ente.components

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.ColorScheme
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Typography
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.ProvidableCompositionLocal
import androidx.compose.runtime.remember
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.ente.fonts.EnteFontFamily

public enum class EnteApp {
    Photos,
    Auth,
    Locker,
}

public enum class ThemeMode {
    System,
    Light,
    Dark,
}

@Immutable
public class Palette
internal constructor(
    public val isDark: Boolean,
    public val primary: Color,
    public val onPrimary: Color,
    public val primarySurface: Color,
    public val primaryDark: Color,
    public val primaryDarker: Color,
    public val text: Color,
    public val mutedText: Color,
    public val hintText: Color,
    public val disabledText: Color,
    public val reverseText: Color,
    public val background: Color,
    public val inverseBackground: Color,
    public val surface: Color,
    public val fill: Color,
    public val fillDarker: Color,
    public val fillDarkest: Color,
    public val border: Color,
    public val faintBorder: Color,
    public val danger: Color,
    public val dangerDarker: Color,
    public val caution: Color,
    public val information: Color,
)

public val LocalEntePalette: ProvidableCompositionLocal<Palette> = staticCompositionLocalOf {
    palette(EnteApp.Photos, dark = false)
}

public object EnteSpacing {
    public val xs: Dp = 4.dp
    public val sm: Dp = 8.dp
    public val md: Dp = 12.dp
    public val lg: Dp = 16.dp
    public val xl: Dp = 20.dp
}

public object EnteRadius {
    public val medium: Dp = 12.dp
    public val large: Dp = 16.dp
    public val button: Dp = 20.dp
    public val extraLarge: Dp = 28.dp
}

public object EnteMotion {
    public const val quick: Int = 120
}

public object EnteTypography {
    public val display2: TextStyle =
        TextStyle(
            fontFamily = EnteFontFamily.outfit,
            fontSize = 34.sp,
            fontWeight = FontWeight.SemiBold,
            lineHeight = 40.sp,
        )
    public val body: TextStyle =
        TextStyle(
            fontFamily = EnteFontFamily.inter,
            fontSize = 16.sp,
            fontWeight = FontWeight.Normal,
            lineHeight = 24.sp,
        )
    public val bodyBold: TextStyle = body.copy(fontWeight = FontWeight.SemiBold)
    public val heading2: TextStyle = bodyBold.copy(fontSize = 20.sp, lineHeight = 28.sp)
    public val mini: TextStyle = body.copy(fontSize = 13.sp, lineHeight = 18.sp)
    public val avatarExtraSmall: TextStyle = body.copy(fontSize = 8.sp, lineHeight = 15.sp)
    public val avatarSmall: TextStyle = body.copy(fontSize = 10.sp, lineHeight = 15.sp)

    internal val material =
        Typography().run {
            val inter = EnteFontFamily.inter
            copy(
                displayLarge = displayLarge.copy(fontFamily = inter),
                displayMedium = displayMedium.copy(fontFamily = inter),
                displaySmall = displaySmall.copy(fontFamily = inter),
                headlineLarge = headlineLarge.copy(fontFamily = inter),
                headlineMedium = headlineMedium.copy(fontFamily = inter),
                headlineSmall = headlineSmall.copy(fontFamily = inter),
                titleLarge = titleLarge.copy(fontFamily = inter),
                titleMedium = heading2,
                titleSmall = bodyBold,
                bodyLarge = body,
                bodyMedium = body,
                bodySmall = mini,
                labelLarge = bodyBold,
                labelMedium = mini,
                labelSmall = labelSmall.copy(fontFamily = inter),
            )
        }
}

@Composable
public fun EnteTheme(
    app: EnteApp,
    mode: ThemeMode = ThemeMode.System,
    content: @Composable () -> Unit,
) {
    val dark =
        when (mode) {
            ThemeMode.System -> isSystemInDarkTheme()
            ThemeMode.Light -> false
            ThemeMode.Dark -> true
        }
    val palette = remember(app, dark) { palette(app, dark) }
    val scheme = remember(palette) { palette.colorScheme() }
    CompositionLocalProvider(
        LocalEntePalette provides palette,
        LocalContentColor provides palette.text,
    ) {
        MaterialTheme(colorScheme = scheme, typography = EnteTypography.material, content = content)
    }
}

private fun Palette.colorScheme(): ColorScheme =
    ColorScheme(
        primary = primary,
        onPrimary = onPrimary,
        primaryContainer = primarySurface,
        onPrimaryContainer = text,
        inversePrimary = primary,
        secondary = fill,
        onSecondary = text,
        secondaryContainer = primarySurface,
        onSecondaryContainer = text,
        tertiary = primary,
        onTertiary = onPrimary,
        tertiaryContainer = primarySurface,
        onTertiaryContainer = text,
        background = background,
        onBackground = text,
        surface = surface,
        onSurface = text,
        surfaceVariant = fill,
        onSurfaceVariant = mutedText,
        surfaceTint = surface,
        inverseSurface = inverseBackground,
        inverseOnSurface = reverseText,
        error = danger,
        onError = reverseText,
        errorContainer = dangerDarker,
        onErrorContainer = Color.White,
        outline = border,
        outlineVariant = faintBorder,
        scrim = Color.Black,
        surfaceBright = if (isDark) fillDarkest else surface,
        surfaceDim = if (isDark) background else fillDarker,
        surfaceContainerLowest = if (isDark) fill else surface,
        surfaceContainerLow = background,
        surfaceContainer = surface,
        surfaceContainerHigh = surface,
        surfaceContainerHighest = if (isDark) fillDarkest else fill,
    )

private fun palette(app: EnteApp, dark: Boolean): Palette =
    when (app) {
        EnteApp.Photos -> photosPalette(dark)
        EnteApp.Auth ->
            neutralPalette(
                dark,
                primary = Color(0xFF9610D6),
                primarySurface = Color(if (dark) 0xFF271C32 else 0xFFF4E7FC),
                primaryDark = Color(0xFF7A0CAE),
                primaryDarker = Color(0xFF5D0884),
            )
        EnteApp.Locker ->
            neutralPalette(
                dark,
                primary = Color(0xFF1071FF),
                primarySurface = Color(if (dark) 0xFF292929 else 0xFFE7EFFA),
                primaryDark = Color(0xFF0E5FD9),
                primaryDarker = Color(0xFF0B4CAD),
            )
    }

private fun photosPalette(dark: Boolean) =
    Palette(
        isDark = dark,
        primary = Color(if (dark) 0xFF5BDC74 else 0xFF0A842B),
        onPrimary = if (dark) Color(0xFF00390F) else Color.White,
        primarySurface = Color(if (dark) 0xFF14401E else 0xFFC4EFC8),
        primaryDark = Color(0xFF0A842B),
        primaryDarker = Color(0xFF076A22),
        text = Color(if (dark) 0xFFE1E8DE else 0xFF161D17),
        mutedText = Color(if (dark) 0xFFA9B5A8 else 0xFF4F5B50),
        hintText = Color(if (dark) 0xFF8B978B else 0xFF6B776B),
        disabledText = Color(if (dark) 0xFF667066 else 0xFF98A398),
        reverseText = Color(if (dark) 0xFF161D17 else 0xFFFFFFFF),
        background = Color(if (dark) 0xFF0D140E else 0xFFF0F7ED),
        inverseBackground = Color(if (dark) 0xFFF0F7ED else 0xFF0D140E),
        surface = Color(if (dark) 0xFF1B251D else 0xFFFFFFFF),
        fill = Color(if (dark) 0xFF232E25 else 0xFFDFE9DC),
        fillDarker = Color(if (dark) 0xFF2B372D else 0xFFD5E0D2),
        fillDarkest = Color(if (dark) 0xFF354237 else 0xFFC8D4C5),
        border = Color(if (dark) 0xFF445046 else 0xFFBBC7B9),
        faintBorder = Color(if (dark) 0xFF2B372D else 0xFFDFE9DC),
        danger = Color(if (dark) 0xFFFF8A80 else 0xFFBA1A1A),
        dangerDarker = Color(if (dark) 0xFFE57368 else 0xFF93000A),
        caution = Color(0xFFF08A1E),
        information = Color(0xFF1071FF),
    )

private fun neutralPalette(
    dark: Boolean,
    primary: Color,
    primarySurface: Color,
    primaryDark: Color,
    primaryDarker: Color,
) =
    Palette(
        isDark = dark,
        primary = primary,
        onPrimary = Color.White,
        primarySurface = primarySurface,
        primaryDark = primaryDark,
        primaryDarker = primaryDarker,
        text = if (dark) Color.White else Color.Black,
        mutedText = Color(if (dark) 0xFF999999 else 0xFF666666),
        hintText = Color(0xFF969696),
        disabledText = Color(if (dark) 0xFF414141 else 0xFFD6D6D6),
        reverseText = if (dark) Color.Black else Color.White,
        background = Color(if (dark) 0xFF161616 else 0xFFF4F4F4),
        inverseBackground = Color(if (dark) 0xFFF4F4F4 else 0xFF161616),
        surface = Color(if (dark) 0xFF212121 else 0xFFFFFFFF),
        fill = Color(if (dark) 0xFF0A0A0A else 0xFFEAEAEA),
        fillDarker = Color(if (dark) 0xFF141414 else 0xFFDEDEDE),
        fillDarkest = Color(if (dark) 0xFF292929 else 0xFFD2D2D2),
        border = Color(if (dark) 0xFF3E3E3E else 0xFFE0E0E0),
        faintBorder = Color(if (dark) 0xFF2A2A2A else 0xFFEBEBEB),
        danger = Color(0xFFF63A3A),
        dangerDarker = Color(0xFFC52E2E),
        caution = Color(0xFFF08A1E),
        information = Color(0xFF1071FF),
    )
