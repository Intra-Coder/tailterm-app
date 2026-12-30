package org.connectbot.terminal

import androidx.compose.ui.graphics.Color
import org.junit.Assert.assertEquals
import org.junit.Test

/** patches/0001-copied-text.patch: what the owner selects is what reaches the clipboard. */
class CopiedTextTest {
    @Test
    fun `keeps the space where a line wrapped`() {
        assertEquals("git commit --amend", copyAll(row("git commit", wraps = true), row(" --amend")))
        assertEquals("git push origin", copyAll(row("git push ", wraps = true), row("origin")))
    }

    @Test
    fun `keeps the wrapped space in line mode`() {
        assertEquals("git push origin", copyAll(row("git push ", wraps = true), row("origin"), mode = SelectionMode.LINE))
    }

    @Test
    fun `keeps the first line's indentation`() {
        assertEquals("    if ok:\n        run()", copyAll(row("    if ok:    "), row("        run()")))
    }

    @Test
    fun `a word split by the wrap stays whole`() {
        assertEquals("tailterm", copyAll(row("tail", wraps = true), row("term")))
    }

    @Test
    fun `a wide character that did not fit at the wrap brings no space`() {
        for (mode in listOf(SelectionMode.CHARACTER, SelectionMode.LINE)) {
            assertEquals("abcd日x", copyAll(row("abcd ", wraps = true), row("日x"), mode = mode))
            assertEquals("abc 日x", copyAll(row("abc  ", wraps = true), row("日x"), mode = mode))
        }
    }

    @Test
    fun `still drops the padding after a line and the blank lines around the text`() {
        assertEquals("one\n\ntwo", copyAll(row("     "), row("one  "), row("     "), row("two  "), row("     ")))
    }

    @Test
    fun `a blank selection copies nothing`() {
        assertEquals("", copyAll(row("     ")))
    }

    private fun row(text: String, wraps: Boolean = false) = text to wraps

    private fun cell(char: Char) =
        TerminalLine.Cell(char = char, fgColor = Color.White, bgColor = Color.Black, width = if (char == '日') 2 else 1)

    private fun copyAll(vararg rows: Pair<String, Boolean>, mode: SelectionMode = SelectionMode.CHARACTER): String {
        val cols = rows.maxOf { it.first.length }
        val lines = rows.mapIndexed { index, (text, wraps) ->
            val cells = text.map { cell(it) }
            TerminalLine(row = index, cells = cells, softWrapped = wraps)
        }
        val snapshot = TerminalSnapshot.empty(rows.size, cols, Color.White, Color.Black).copy(lines = lines)
        return SelectionManager().run {
            selectAll(rows.size, cols)
            setMode(mode, cols, snapshot)
            getSelectedText(snapshot)
        }
    }
}
