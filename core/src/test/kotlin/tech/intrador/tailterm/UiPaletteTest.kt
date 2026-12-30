package tech.intrador.tailterm

import kotlin.math.pow
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The contrast of every pairing the app draws, by the WCAG 2.2 formula
 * (https://www.w3.org/TR/WCAG22/#dfn-contrast-ratio), in both schemes.
 */
class UiPaletteTest {
    private val schemes = mapOf("light" to UiPalette.Light, "dark" to UiPalette.Dark)

    @Test
    fun theBackgroundsAreTheOnesTheOwnerChose() {
        assertEquals(0xFFFAFAF7, UiPalette.Light.surface)
        assertEquals(0xFF0D1015, UiPalette.Dark.surface)
    }

    @Test
    fun textReadsOnEverySurfaceStep() = check(TEXT) { palette ->
        val texts = mapOf(
            "onSurface" to palette.onSurface,
            "onSurfaceVariant" to palette.onSurfaceVariant,
            "primary" to palette.primary,
            "error" to palette.error,
        )
        texts.flatMap { (name, colour) -> surfaces(palette).map { (on, surface) -> Triple("$name on $on", colour, surface) } }
    }

    @Test
    fun textReadsOnEveryFilledColour() = check(TEXT) {
        listOf(
            Triple("onPrimary", it.onPrimary, it.primary),
            Triple("onPrimaryContainer", it.onPrimaryContainer, it.primaryContainer),
            Triple("onSecondary", it.onSecondary, it.secondary),
            Triple("onSecondaryContainer", it.onSecondaryContainer, it.secondaryContainer),
            Triple("onTertiary", it.onTertiary, it.tertiary),
            Triple("onTertiaryContainer", it.onTertiaryContainer, it.tertiaryContainer),
            Triple("onError", it.onError, it.error),
            Triple("onErrorContainer", it.onErrorContainer, it.errorContainer),
            Triple("inverseOnSurface", it.inverseOnSurface, it.inverseSurface),
            Triple("inversePrimary", it.inversePrimary, it.inverseSurface),
        )
    }

    @Test
    fun statusDotsAndAccentsShowOnEverySurfaceStep() = check(ICON) { palette ->
        val marks = mapOf(
            "online" to palette.online,
            "offline" to palette.offline,
            "secondary" to palette.secondary,
            "tertiary" to palette.tertiary,
        )
        marks.flatMap { (name, colour) -> surfaces(palette).map { (on, surface) -> Triple("$name on $on", colour, surface) } }
    }

    /**
     * The dark outline is under 3:1 on surfaceContainerHigh and surfaceContainerHighest, so a control
     * drawn on those, as Material's switch is while off, needs onSurfaceVariant instead.
     */
    @Test
    fun aControlsOutlineShowsOnTheSurfacesControlsSitOn() = check(ICON) {
        listOf(
            Triple("outline on surface", it.outline, it.surface),
            Triple("outline on surfaceContainerLowest", it.outline, it.surfaceContainerLowest),
            Triple("outline on surfaceContainerLow", it.outline, it.surfaceContainerLow),
            Triple("outline on surfaceContainer", it.outline, it.surfaceContainer),
        )
    }

    private fun surfaces(palette: UiPalette) = mapOf(
        "surface" to palette.surface,
        "surfaceVariant" to palette.surfaceVariant,
        "surfaceBright" to palette.surfaceBright,
        "surfaceDim" to palette.surfaceDim,
        "surfaceContainerLowest" to palette.surfaceContainerLowest,
        "surfaceContainerLow" to palette.surfaceContainerLow,
        "surfaceContainer" to palette.surfaceContainer,
        "surfaceContainerHigh" to palette.surfaceContainerHigh,
        "surfaceContainerHighest" to palette.surfaceContainerHighest,
    )

    private fun check(minimum: Double, pairs: (UiPalette) -> List<Triple<String, Long, Long>>) {
        for ((scheme, palette) in schemes) for ((pair, colour, behind) in pairs(palette)) {
            val ratio = contrast(colour, behind)
            assertTrue("$scheme: $pair is $ratio, below $minimum", ratio >= minimum)
        }
    }

    private fun contrast(a: Long, b: Long): Double {
        val (lighter, darker) = listOf(luminance(a), luminance(b)).sortedDescending()
        return (lighter + 0.05) / (darker + 0.05)
    }

    private fun luminance(argb: Long): Double {
        fun channel(shift: Int): Double {
            val value = (argb shr shift and 0xFF) / 255.0
            return if (value <= 0.04045) value / 12.92 else ((value + 0.055) / 1.055).pow(2.4)
        }
        return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
    }

    private companion object {
        const val TEXT = 4.5
        const val ICON = 3.0
    }
}
