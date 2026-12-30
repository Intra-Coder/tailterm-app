package tech.intrador.tailterm

/**
 * The colours of one of the app's two fixed schemes, as opaque ARGB values, one per Material role
 * the app's theme fills. They live here, apart from Compose, so `UiPaletteTest` can prove each
 * pairing's contrast: at least 4.5:1 for text and 3:1 for icons and control outlines. The Session
 * keeps a dark scheme of its own (`SessionScheme`).
 *
 * [surface] is also the background. The launch window can't read it from here, so
 * `app_background` in the app's `values/colors.xml` and `values-night/colors.xml` repeats it:
 * change both together, or the first frame flashes.
 */
class UiPalette private constructor(
    /** The one accent, green, from the owner's prototype like the rest of the palette. */
    val primary: Long,
    val onPrimary: Long,
    val primaryContainer: Long,
    val onPrimaryContainer: Long,
    val inversePrimary: Long,
    val secondary: Long,
    val onSecondary: Long,
    val secondaryContainer: Long,
    val onSecondaryContainer: Long,
    val tertiary: Long,
    val onTertiary: Long,
    val tertiaryContainer: Long,
    val onTertiaryContainer: Long,
    /** The background of every screen. */
    val surface: Long,
    val onSurface: Long,
    val surfaceVariant: Long,
    val onSurfaceVariant: Long,
    val inverseSurface: Long,
    val inverseOnSurface: Long,
    val error: Long,
    val onError: Long,
    val errorContainer: Long,
    val onErrorContainer: Long,
    val outline: Long,
    val outlineVariant: Long,
    val scrim: Long,
    val surfaceBright: Long,
    val surfaceDim: Long,
    /** A card on [surface]: a step above it in both schemes, though Material's dark one is a step below. */
    val surfaceContainerLowest: Long,
    val surfaceContainerLow: Long,
    val surfaceContainer: Long,
    val surfaceContainerHigh: Long,
    val surfaceContainerHighest: Long,
    /** A Machine the tailnet reaches; a brighter green than [primary], always with a word or shape. */
    val online: Long,
    /** A Machine the tailnet does not reach; muted next to [online]. */
    val offline: Long,
) {
    companion object {
        val Light = UiPalette(
            primary = 0xFF2F5D46,
            onPrimary = 0xFFFFFFFF,
            primaryContainer = 0xFFCFE9D8,
            onPrimaryContainer = 0xFF0B281B,
            inversePrimary = 0xFF7AD6A2,
            secondary = 0xFF4E6355,
            onSecondary = 0xFFFFFFFF,
            secondaryContainer = 0xFFDCE5DC,
            onSecondaryContainer = 0xFF18231C,
            tertiary = 0xFF3A6470,
            onTertiary = 0xFFFFFFFF,
            tertiaryContainer = 0xFFBEEAF7,
            onTertiaryContainer = 0xFF001F27,
            surface = 0xFFFAFAF7,
            onSurface = 0xFF1A1C18,
            surfaceVariant = 0xFFDBDCD2,
            onSurfaceVariant = 0xFF44483E,
            inverseSurface = 0xFF2A2F36,
            inverseOnSurface = 0xFFF3F6FA,
            error = 0xFFBA1A1A,
            onError = 0xFFFFFFFF,
            errorContainer = 0xFFFFDAD6,
            onErrorContainer = 0xFF410002,
            outline = 0xFF74786D,
            outlineVariant = 0xFFD6D8CE,
            scrim = 0xFF000000,
            surfaceBright = 0xFFFAFAF7,
            surfaceDim = 0xFFDBDCD2,
            surfaceContainerLowest = 0xFFFFFFFF,
            surfaceContainerLow = 0xFFF4F4EE,
            surfaceContainer = 0xFFECECE4,
            surfaceContainerHigh = 0xFFE4E4DB,
            surfaceContainerHighest = 0xFFDBDCD2,
            online = 0xFF1B873F,
            offline = 0xFF555555,
        )

        val Dark = UiPalette(
            primary = 0xFF7AD6A2,
            onPrimary = 0xFF072917,
            primaryContainer = 0xFF1D4B34,
            onPrimaryContainer = 0xFFCFE9D8,
            inversePrimary = 0xFF2F5D46,
            secondary = 0xFFB5CCBC,
            onSecondary = 0xFF20352A,
            secondaryContainer = 0xFF232D3B,
            onSecondaryContainer = 0xFFDCE5F2,
            tertiary = 0xFFA2CEDB,
            onTertiary = 0xFF023640,
            tertiaryContainer = 0xFF214C57,
            onTertiaryContainer = 0xFFBEEAF7,
            surface = 0xFF0D1015,
            onSurface = 0xFFE6EBF2,
            surfaceVariant = 0xFF2E3748,
            onSurfaceVariant = 0xFF9AA6B8,
            inverseSurface = 0xFFE6EBF2,
            inverseOnSurface = 0xFF1A212B,
            error = 0xFFFFB4AB,
            onError = 0xFF690005,
            errorContainer = 0xFF690005,
            onErrorContainer = 0xFFFFDAD6,
            outline = 0xFF647084,
            outlineVariant = 0xFF2A3240,
            scrim = 0xFF000000,
            surfaceBright = 0xFF2E3748,
            surfaceDim = 0xFF0D1015,
            surfaceContainerLowest = 0xFF141921,
            surfaceContainerLow = 0xFF171D26,
            surfaceContainer = 0xFF1D2430,
            surfaceContainerHigh = 0xFF242C3A,
            surfaceContainerHighest = 0xFF2E3748,
            online = 0xFF45D476,
            offline = 0xFF9E9E9E,
        )
    }
}
