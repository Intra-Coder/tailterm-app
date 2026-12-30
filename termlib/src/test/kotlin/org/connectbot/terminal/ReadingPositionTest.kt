package org.connectbot.terminal

import androidx.compose.ui.graphics.Color
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** patches/0003-scroll-controller.patch and 0004-long-history.patch: the text being read stays put. */
class ReadingPositionTest {
    private val history = ScrollbackHistory(limit = 5)
    private var printed = 0

    private fun print(lines: Int) = repeat(lines) { history.append(line("line ${++printed}")) }

    private fun line(text: String) =
        TerminalLine(row = -1, cells = text.map { TerminalLine.Cell(char = it, fgColor = Color.White, bgColor = Color.Black) })

    private fun snapshot(rows: Int = 2, fullScreen: Boolean = false) =
        TerminalSnapshot.empty(rows, 10, Color.White, Color.Black).copy(
            scrollback = history.snapshot(),
            evictedLines = history.evicted,
            alternateScreen = fullScreen,
        )

    private fun reading(back: Int): TerminalScreenState = TerminalScreenState(snapshot()).apply { scrollBy(back) }

    private val TerminalScreenState.firstLine get() = getVisibleLine(0).text

    @Test
    fun `new output does not move the text being read`() {
        print(3)
        val state = reading(back = 2)
        assertEquals("line 2", state.firstLine)
        print(1)
        state.updateSnapshot(snapshot())
        assertEquals("line 2", state.firstLine)
    }

    @Test
    fun `a full history still keeps the text being read`() {
        print(5)
        val state = reading(back = 2)
        assertEquals("line 4", state.firstLine)
        print(2)
        state.updateSnapshot(snapshot())
        assertEquals("line 4", state.firstLine)
    }

    @Test
    fun `text dropped from the history gives way to the oldest line left`() {
        print(5)
        val state = reading(back = 2)
        print(8)
        state.updateSnapshot(snapshot())
        assertEquals("line 9", state.firstLine)
        assertEquals(5, state.scrollbackPosition)
    }

    @Test
    fun `the end stays the end`() {
        print(5)
        val state = reading(back = 0)
        print(3)
        state.updateSnapshot(snapshot())
        assertEquals(0, state.scrollbackPosition)
        assertFalse(state.hasNewOutput)
    }

    @Test
    fun `clearing the history returns to the end`() {
        print(5)
        val state = reading(back = 3)
        history.clear()
        state.updateSnapshot(snapshot())
        assertEquals(0, state.scrollbackPosition)
    }

    @Test
    fun `new output is announced only until the end is reached`() {
        print(3)
        val state = reading(back = 2)
        assertFalse(state.hasNewOutput)
        print(1)
        state.updateSnapshot(snapshot())
        assertTrue(state.hasNewOutput)
        state.scrollToBottom()
        assertFalse(state.hasNewOutput)
        state.scrollBy(1)
        assertFalse(state.hasNewOutput)
    }

    @Test
    fun `lines pushed by a shorter screen are not new output`() {
        print(3)
        val state = reading(back = 2)
        print(1)
        state.updateSnapshot(snapshot(rows = 1))
        assertFalse(state.hasNewOutput)
    }

    @Test
    fun `a full-screen program is shown even when it opens while reading`() {
        print(5)
        val state = reading(back = 3)
        state.updateSnapshot(snapshot(fullScreen = true))
        assertEquals(0, state.scrollbackPosition)
        state.scrollBy(3)
        assertEquals("it has no history to scroll into", 0, state.scrollbackPosition)
        state.updateSnapshot(snapshot())
        assertEquals(0, state.scrollbackPosition)
    }
}
