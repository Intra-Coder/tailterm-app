package tech.intrador.tailterm.theme

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.ColorScheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Typography
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import tech.intrador.tailterm.UiPalette

/**
 * The app's one theme: two fixed schemes ([UiPalette]) that follow the system's dark or light mode
 * and never the wallpaper. The window's own background and system-bar icons, drawn before Compose,
 * follow the same mode through `res/values/themes.xml`. The terminal and the Session chrome keep
 * their own fixed dark scheme on top of this.
 */
@Composable
fun TailtermTheme(dark: Boolean = isSystemInDarkTheme(), content: @Composable () -> Unit) {
    CompositionLocalProvider(
        LocalTailtermColors provides if (dark) DarkTailtermColors else LightTailtermColors,
        LocalSpacing provides DefaultSpacing,
    ) {
        MaterialTheme(
            colorScheme = if (dark) DarkColorScheme else LightColorScheme,
            typography = TailtermTypography,
            content = content,
        )
    }
}

private val LightColorScheme = colorScheme(UiPalette.Light, fixed = UiPalette.Light, fixedDim = UiPalette.Dark)
private val DarkColorScheme = colorScheme(UiPalette.Dark, fixed = UiPalette.Light, fixedDim = UiPalette.Dark)

/**
 * Every Material role from [palette], so none falls back to Material's default purple. The "fixed"
 * roles are the same in both modes: [fixed]'s containers, and [fixedDim]'s accents as their dim step.
 */
private fun colorScheme(palette: UiPalette, fixed: UiPalette, fixedDim: UiPalette) = ColorScheme(
    primary = Color(palette.primary),
    onPrimary = Color(palette.onPrimary),
    primaryContainer = Color(palette.primaryContainer),
    onPrimaryContainer = Color(palette.onPrimaryContainer),
    inversePrimary = Color(palette.inversePrimary),
    secondary = Color(palette.secondary),
    onSecondary = Color(palette.onSecondary),
    secondaryContainer = Color(palette.secondaryContainer),
    onSecondaryContainer = Color(palette.onSecondaryContainer),
    tertiary = Color(palette.tertiary),
    onTertiary = Color(palette.onTertiary),
    tertiaryContainer = Color(palette.tertiaryContainer),
    onTertiaryContainer = Color(palette.onTertiaryContainer),
    background = Color(palette.surface),
    onBackground = Color(palette.onSurface),
    surface = Color(palette.surface),
    onSurface = Color(palette.onSurface),
    surfaceVariant = Color(palette.surfaceVariant),
    onSurfaceVariant = Color(palette.onSurfaceVariant),
    surfaceTint = Color(palette.primary),
    inverseSurface = Color(palette.inverseSurface),
    inverseOnSurface = Color(palette.inverseOnSurface),
    error = Color(palette.error),
    onError = Color(palette.onError),
    errorContainer = Color(palette.errorContainer),
    onErrorContainer = Color(palette.onErrorContainer),
    outline = Color(palette.outline),
    outlineVariant = Color(palette.outlineVariant),
    scrim = Color(palette.scrim),
    surfaceBright = Color(palette.surfaceBright),
    surfaceDim = Color(palette.surfaceDim),
    surfaceContainer = Color(palette.surfaceContainer),
    surfaceContainerHigh = Color(palette.surfaceContainerHigh),
    surfaceContainerHighest = Color(palette.surfaceContainerHighest),
    surfaceContainerLow = Color(palette.surfaceContainerLow),
    surfaceContainerLowest = Color(palette.surfaceContainerLowest),
    primaryFixed = Color(fixed.primaryContainer),
    primaryFixedDim = Color(fixedDim.primary),
    onPrimaryFixed = Color(fixed.onPrimaryContainer),
    onPrimaryFixedVariant = Color(fixed.onPrimaryContainer),
    secondaryFixed = Color(fixed.secondaryContainer),
    secondaryFixedDim = Color(fixedDim.secondary),
    onSecondaryFixed = Color(fixed.onSecondaryContainer),
    onSecondaryFixedVariant = Color(fixed.onSecondaryContainer),
    tertiaryFixed = Color(fixed.tertiaryContainer),
    tertiaryFixedDim = Color(fixedDim.tertiary),
    onTertiaryFixed = Color(fixed.onTertiaryContainer),
    onTertiaryFixedVariant = Color(fixed.onTertiaryContainer),
)

/**
 * The Material type roles the screens read through `MaterialTheme.typography`. The default scale
 * for now; a Tailterm voice can refine it here, once, instead of per screen.
 */
private val TailtermTypography = Typography()

/**
 * The body role for text read character by character rather than as prose: a host key's
 * fingerprint the owner compares, and the editor's file text, whose columns must line up. The
 * body role's size and spacing, in the platform's monospace face; it has no Material slot of its
 * own, so it is defined here, once.
 */
val Typography.bodyMonospace: TextStyle
    get() = bodyMedium.copy(fontFamily = FontFamily.Monospace)

/**
 * Colours the Material roles have no answer for, so they hold their meaning apart from the accent.
 * `UiPaletteTest` holds each to at least 3:1 on every surface step of its scheme.
 */
@Immutable
class TailtermColors(
    /** A Machine the tailnet reaches; a brighter green than the accent, always with a word or shape. */
    val online: Color,
    /** A Machine the tailnet does not reach; reads as muted next to [online]. */
    val offline: Color,
)

private val LightTailtermColors = TailtermColors(
    online = Color(UiPalette.Light.online),
    offline = Color(UiPalette.Light.offline),
)

private val DarkTailtermColors = TailtermColors(
    online = Color(UiPalette.Dark.online),
    offline = Color(UiPalette.Dark.offline),
)

/** The scheme-aware colours beyond the Material roles; provided by [TailtermTheme]. */
val MaterialTheme.tailtermColors: TailtermColors
    @Composable
    get() = LocalTailtermColors.current

private val LocalTailtermColors = staticCompositionLocalOf<TailtermColors> {
    error("TailtermColors is provided by TailtermTheme")
}

/**
 * The spacing scale every screen draws from instead of picking dp values: gaps, paddings and
 * insets are one of these six steps. Component metrics that are not spacing (an icon size, a
 * stroke width, a minimum touch target) keep their own values.
 */
@Immutable
class TailtermSpacing internal constructor(
    /** 4 dp — inside a tight pair: an icon to its label. */
    val xs: Dp = 4.dp,
    /** 8 dp — between related items in a group. */
    val sm: Dp = 8.dp,
    /** 12 dp — inside a panel or a row. */
    val md: Dp = 12.dp,
    /** 16 dp — a screen's content margin and between groups. */
    val lg: Dp = 16.dp,
    /** 24 dp — between sections of a screen. */
    val xl: Dp = 24.dp,
    /** 32 dp — the largest separation: a section head from what precedes it. */
    val xxl: Dp = 32.dp,
)

private val DefaultSpacing = TailtermSpacing()

/** The spacing scale of the app theme; provided by [TailtermTheme]. */
val MaterialTheme.spacing: TailtermSpacing
    @Composable
    get() = LocalSpacing.current

private val LocalSpacing = staticCompositionLocalOf<TailtermSpacing> {
    error("TailtermSpacing is provided by TailtermTheme")
}
