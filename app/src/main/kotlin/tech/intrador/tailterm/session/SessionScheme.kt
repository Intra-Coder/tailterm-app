package tech.intrador.tailterm.session

import androidx.compose.ui.graphics.Color

/**
 * The one fixed dark scheme of the Session: the terminal, its bar and its extra keys read as a
 * single surface that never follows the system's light or dark mode. Every colour lives here, so
 * the terminal ticket, the bar ticket and the extra-keys ticket draw the same surface.
 *
 * The terminal colours are measured against [terminalBackground] with the WCAG contrast formula:
 * the default foreground and every ANSI colour except black reach at least 4.5:1. ANSI black is
 * the background's own colour (a black cell is invisible either way) and is exempt. Ratios:
 *
 * | colour         | ratio |
 * |----------------|-------|
 * | foreground     | 11.46 |
 * | red            |  5.96 |
 * | green          |  9.45 |
 * | yellow         | 11.03 |
 * | blue           |  8.06 |
 * | magenta        |  6.47 |
 * | cyan           |  8.04 |
 * | white          |  8.94 |
 * | bright black   |  5.42 |
 * | bright red     |  8.57 |
 * | bright green   | 11.84 |
 * | bright yellow  | 13.11 |
 * | bright blue    | 10.58 |
 * | bright magenta |  9.14 |
 * | bright cyan    | 10.57 |
 * | bright white   | 11.46 |
 */
object SessionScheme {
    /** The terminal's background, and ANSI black itself; the app's dark theme has the same one. */
    val terminalBackground = Color(0xFF0D1015)

    /** The default foreground of terminal output; also the bright white of the palette. */
    val terminalForeground = Color(0xFFC4C9D2)

    /**
     * The 16 ANSI colours in palette order (black, red, green, yellow, blue, magenta, cyan,
     * white, then the bright variants in the same order), as the ARGB integers termlib's
     * `setAnsiPalette` and `applyColorScheme` take.
     */
    val ansiPalette: IntArray
        get() = ANSI_PALETTE.clone()

    /** The bar's background: a step lighter than the terminal, so the surfaces read apart. */
    val barBackground = Color(0xFF131820)

    /** Text and icons on the bar, its keys and its menu: 14.87:1 on [barBackground]. */
    val barForeground = Color(0xFFE6EBF2)

    /** Secondary text on the bar, such as an unselected tab's name. */
    val barMuted = Color(0xFF8A9199)

    /** The bar's state mark while its Session connects. */
    val stateConnecting = Color(0xFFE5C07B)

    /** The bar's state mark while its Session is connected. */
    val stateConnected = Color(0xFF98C379)

    /** The bar's state mark after its Session ended. */
    val stateEnded = barMuted

    /**
     * The scheme's `surfaceContainerHigh`: the extra keys, the Session's menu and its dialogs,
     * lighter than the bar. The two differ by only 1.14:1, so a key also draws [outline].
     */
    val surfaceContainerHigh = Color(0xFF1D2430)

    /** The edge of a key and of the menu: 1.40:1 on [barBackground]; the label identifies the key. */
    val outline = Color(0xFF2A3342)

    /** An extra key's label: 13.01:1 on [surfaceContainerHigh]. */
    val keyForeground = barForeground

    /** The fill of a latched Ctrl or Alt key, and the selected tab's edge: 10.15:1 on [barBackground]. */
    val accent = Color(0xFF7AD6A2)

    /** Text on [accent]: 8.94:1. */
    val onAccent = Color(0xFF072917)

    private val ANSI_PALETTE = intArrayOf(
        0xFF0D1015.toInt(), // black: the background's own colour, exempt from contrast
        0xFFE06C75.toInt(), // red
        0xFF98C379.toInt(), // green
        0xFFE5C07B.toInt(), // yellow
        0xFF61AFEF.toInt(), // blue
        0xFFC678DD.toInt(), // magenta
        0xFF56B6C2.toInt(), // cyan
        0xFFABB2BF.toInt(), // white
        0xFF828997.toInt(), // bright black
        0xFFE9989E.toInt(), // bright red
        0xFFB7D5A1.toInt(), // bright green
        0xFFEDD3A3.toInt(), // bright yellow
        0xFF90C7F4.toInt(), // bright blue
        0xFFD7A0E7.toInt(), // bright magenta
        0xFF89CCD4.toInt(), // bright cyan
        0xFFC4C9D2.toInt(), // bright white
    )
}
