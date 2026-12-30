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
    Space,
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
    public val xxl: Dp = 24.dp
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
        EnteApp.Photos ->
            palette(
                dark,
                primary = Color(if (dark) 0xFF08C225 else 0xFF057C18),
                onPrimary = if (dark) Color.Black else Color.White,
                primarySurface = Color(if (dark) 0xFF1C4122 else 0xFFDDEEDF),
                primaryDark = Color(0xFF069D1E),
                primaryDarker = Color(0xFF057C18),
            )
        EnteApp.Auth ->
            palette(
                dark,
                primary = Color(0xFF9610D6),
                primarySurface = Color(if (dark) 0xFF271C32 else 0xFFF4E7FC),
                primaryDark = Color(0xFF7A0CAE),
                primaryDarker = Color(0xFF5D0884),
            )
        EnteApp.Locker ->
            palette(
                dark,
                primary = Color(0xFF1071FF),
                primarySurface = Color(if (dark) 0xFF292929 else 0xFFE7EFFA),
                primaryDark = Color(0xFF0E5FD9),
                primaryDarker = Color(0xFF0B4CAD),
            )
        EnteApp.Space -> space
    }

private val space =
    Palette(
        isDark = true,
        primary = Color(0xFFF5F0E8),
        onPrimary = Color(0xFF0B0A09),
        primarySurface = Color(0xFF262321),
        primaryDark = Color(0xFFE4DED4),
        primaryDarker = Color(0xFFD2CBC0),
        text = Color(0xFFF5F0E8),
        mutedText = Color(0xFFA79F95),
        hintText = Color(0xFF8A837A),
        disabledText = Color(0xFF66615A),
        reverseText = Color(0xFF0B0A09),
        background = Color(0xFF0B0A09),
        inverseBackground = Color(0xFFF5F0E8),
        surface = Color(0xFF171513),
        fill = Color(0xFF262321),
        fillDarker = Color(0xFF302C29),
        fillDarkest = Color(0xFF3A3633),
        border = Color(0xFF3A3633),
        faintBorder = Color(0xFF262321),
        danger = Color(0xFFFF5B3A),
        dangerDarker = Color(0xFFD9482B),
        caution = Color(0xFFF2B84B),
        information = Color(0xFFA294FF),
    )

private fun palette(
    dark: Boolean,
    primary: Color,
    primarySurface: Color,
    primaryDark: Color,
    primaryDarker: Color,
    onPrimary: Color = Color.White,
) =
    Palette(
        isDark = dark,
        primary = primary,
        onPrimary = onPrimary,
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
