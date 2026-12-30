package tech.intrador.tailterm.files

import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.text
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.unit.Constraints
import java.text.BreakIterator

/**
 * [text] on one line, shortened in the middle when it does not fit: as much of the start as
 * fits, an ellipsis, and the whole extension (dot included) kept at the end, so `.jpeg` and
 * `.md` stay visible. When even the extension cannot fit, the start and the end share what fits.
 *
 * Only the drawing changes: control characters (a newline in a file name, say) are drawn as
 * their visible Unicode pictures so the name stays on its one line, and accessibility services
 * read [text] whole and exact, never the shortened drawing.
 */
@Composable
internal fun MiddleEllipsizedText(
    text: String,
    modifier: Modifier = Modifier,
    style: TextStyle = LocalTextStyle.current,
) {
    val measurer = rememberTextMeasurer()
    val density = LocalDensity.current
    val shown = remember(text) { visibleOnOneLine(text) }
    BoxWithConstraints(modifier.clearAndSetSemantics { this.text = AnnotatedString(text) }) {
        val maxPx = with(density) { maxWidth.roundToPx() }
        val drawn = if (constraints.maxWidth == Constraints.Infinity) {
            shown
        } else {
            remember(shown, maxPx, style, density) {
                // Measured exactly as drawn: one line, no wrapping.
                middleShortened(shown, maxPx) { measurer.measure(it, style, softWrap = false, maxLines = 1).size.width }
            }
        }
        Text(drawn, maxLines = 1, style = style, softWrap = false)
    }
}

/**
 * [text] for drawing on one line: each C0 control character and DEL as its Control Pictures
 * symbol (a newline as `␊`), each C1 control and line or paragraph separator as `�`. Nothing
 * else changes, so the shortening keeps the real extension.
 */
internal fun visibleOnOneLine(text: String): String {
    if (text.none { it.isLineBreaking() }) return text
    return buildString(text.length) {
        for (char in text) {
            append(
                when {
                    char.code < 0x20 -> (0x2400 + char.code).toChar()
                    char.code == 0x7F -> '␡'
                    char.isLineBreaking() -> '�'
                    else -> char
                },
            )
        }
    }
}

private fun Char.isLineBreaking(): Boolean =
    code < 0x20 || code in 0x7F..0x9F || this == ' ' || this == ' '

/**
 * [text] written into [maxWidth] pixels, with [measure] answering the drawn width of a string:
 * [text] itself when it fits, otherwise the longest start that fits before an ellipsis and the
 * extension — whenever the ellipsis and the extension fit, even with no start at all — or, when
 * they do not, a start and an end sharing the room. Every candidate is measured whole, as it
 * will be drawn, never as a sum of separately rounded pieces. Cuts fall only between whole
 * characters as a reader sees them (grapheme clusters), so no accent or surrogate pair is split.
 */
internal fun middleShortened(text: String, maxWidth: Int, measure: (String) -> Int): String {
    if (measure(text) <= maxWidth) return text
    if (measure(ELLIPSIS) > maxWidth) return ELLIPSIS
    val boundaries = graphemeBoundaries(text)
    val tail = extensionTailOf(text)
    if (tail.isNotEmpty() && measure(ELLIPSIS + tail) <= maxWidth) {
        val headEnd = longestFitting(boundaries.filter { it <= text.length - tail.length }, maxWidth) {
            measure(text.substring(0, it) + ELLIPSIS + tail)
        }
        return text.substring(0, headEnd) + ELLIPSIS + tail
    }
    val head = text.substring(0, longestFitting(boundaries, maxWidth / 2) { measure(text.substring(0, it) + ELLIPSIS) })
    val tailStart = longestFitting(boundaries.filter { it >= head.length }.reversed(), maxWidth) {
        measure(head + ELLIPSIS + text.substring(it))
    }
    return head + ELLIPSIS + text.substring(tailStart)
}

/**
 * The last of [candidates] — ordered from the shortest piece to the longest — whose piece fits
 * in [width]; the first candidate (an empty piece) when none does. Widths grow monotonically
 * along the candidates, so a binary search finds it.
 */
private fun longestFitting(candidates: List<Int>, width: Int, widthOf: (Int) -> Int): Int {
    var low = 0
    var high = candidates.size - 1
    while (low < high) {
        val middle = (low + high + 1) / 2
        if (widthOf(candidates[middle]) <= width) low = middle else high = middle - 1
    }
    return candidates[low]
}

/** The offsets in [text] where a reader's character starts or ends, 0 and the end included. */
private fun graphemeBoundaries(text: String): List<Int> {
    val iterator = BreakIterator.getCharacterInstance()
    iterator.setText(text)
    val boundaries = ArrayList<Int>()
    var boundary = iterator.first()
    while (boundary != BreakIterator.DONE) {
        boundaries += boundary
        boundary = iterator.next()
    }
    return boundaries
}

/** The tail of [name] worth keeping at the end: the dot and the whole extension, as Remote files reads it. */
private fun extensionTailOf(name: String): String {
    val dot = RemotePath.extensionDotOf(name)
    return if (dot < 0) "" else name.substring(dot)
}

private const val ELLIPSIS = "…"
