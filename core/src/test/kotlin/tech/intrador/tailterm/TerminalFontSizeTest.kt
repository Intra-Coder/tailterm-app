package tech.intrador.tailterm

import org.junit.Assert.assertEquals
import org.junit.Test

class TerminalFontSizeTest {
    @Test
    fun aStepMovesOneWholeSize() {
        assertEquals(13f, TerminalFontSize.larger(12f))
        assertEquals(11f, TerminalFontSize.smaller(12f))
    }

    @Test
    fun aStepAfterAPinchLandsOnTheNearestWholeSizeInItsDirection() {
        assertEquals(13f, TerminalFontSize.larger(12.4f))
        assertEquals(12f, TerminalFontSize.smaller(12.4f))
    }

    @Test
    fun stepsAndPinchesStopAtTheSameLimits() {
        assertEquals(30f, TerminalFontSize.larger(30f))
        assertEquals(30f, TerminalFontSize.larger(29.5f))
        assertEquals(6f, TerminalFontSize.smaller(6f))
        assertEquals(30f, TerminalFontSize.limited(80f))
        assertEquals(6f, TerminalFontSize.limited(1f))
    }
}
