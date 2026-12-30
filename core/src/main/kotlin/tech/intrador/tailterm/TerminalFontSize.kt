package tech.intrador.tailterm

import kotlin.math.ceil
import kotlin.math.floor

/** The terminal's font size in sp: what a pinch and the menu's A− and A+ may set. */
object TerminalFontSize {
    private const val MIN = 6f
    private const val MAX = 30f

    fun limited(size: Float): Float = size.coerceIn(MIN, MAX)

    /** The next whole size up: a pinch leaves fractions, and a step lands on a round number. */
    fun larger(size: Float): Float = limited(floor(size) + 1)

    /** The next whole size down. */
    fun smaller(size: Float): Float = limited(ceil(size) - 1)
}
