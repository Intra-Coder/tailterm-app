package tech.intrador.tailterm.remoteinput

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class RemoteKeyboardTest {
    private data class KeyCall(val keysym: Int, val pressed: Boolean)

    private class RecordingSink : RemoteInputSink {
        val pointers = mutableListOf<Triple<Int, Int, Int>>()
        val keys = mutableListOf<KeyCall>()

        override fun pointer(x: Int, y: Int, buttons: Int) {
            pointers += Triple(x, y, buttons)
        }

        override fun key(keysym: Int, pressed: Boolean) {
            keys += KeyCall(keysym, pressed)
        }
    }

    @Test
    fun printableAsciiAndLatin1UseTheirOwnKeysyms() {
        assertEquals(0x61, keysymFor('a'.code))
        assertEquals(0x5A, keysymFor('Z'.code))
        assertEquals(0x35, keysymFor('5'.code))
        assertEquals(0x20, keysymFor(' '.code))
        assertEquals(0xE9, keysymFor('é'.code))
        assertEquals(0xE7, keysymFor('ç'.code))
        assertEquals(0xFF, keysymFor('ÿ'.code))
    }

    @Test
    fun otherUnicodeCodePointsUseTheX11UnicodeKeysymRange() {
        assertEquals(0x010020AC, keysymFor(0x20AC))
        assertEquals(0x0101F600, keysymFor(0x1F600))
        assertEquals(0x01001000, keysymFor(0x1000))
    }

    @Test
    fun controlCharactersMapToSpecialKeysOrAreSkipped() {
        assertEquals(RemoteKeysyms.RETURN, keysymFor('\n'.code))
        assertEquals(RemoteKeysyms.RETURN, keysymFor('\r'.code))
        assertEquals(RemoteKeysyms.TAB, keysymFor('\t'.code))
        assertEquals(RemoteKeysyms.BACKSPACE, keysymFor('\b'.code))
        assertEquals(RemoteKeysyms.DELETE, keysymFor(0x7F))
        assertEquals(0xFFFF, keysymFor(0x7F))
        assertEquals(0xFFFF, RemoteKeysyms.DELETE)
        assertEquals(RemoteKeysyms.ESCAPE, keysymFor(0x1B))
        assertNull(keysymFor(0))
        assertNull(keysymFor(0x01))
        assertNull(keysymFor(0x85))
        assertNull(keysymFor(0xD800))
        assertNull(keysymFor(0x110000))
    }

    @Test
    fun typeTextSendsPressAndReleaseForEveryCodePointInOrder() {
        val sink = RecordingSink()
        val keyboard = RemoteKeyboard(sink)

        keyboard.typeText("Aé😀\n\u0000z")

        assertEquals(
            listOf(
                KeyCall(0x41, true), KeyCall(0x41, false),
                KeyCall(0xE9, true), KeyCall(0xE9, false),
                KeyCall(0x0101F600, true), KeyCall(0x0101F600, false),
                KeyCall(RemoteKeysyms.RETURN, true), KeyCall(RemoteKeysyms.RETURN, false),
                KeyCall(0x7A, true), KeyCall(0x7A, false),
            ),
            sink.keys,
        )
        assertEquals(emptyList<Triple<Int, Int, Int>>(), sink.pointers)
    }

    @Test
    fun typeTextNormalizesCrLfAndCrToASingleReturn() {
        val sink = RecordingSink()
        val keyboard = RemoteKeyboard(sink)

        keyboard.typeText("a\r\nb\rc\n")

        assertEquals(
            listOf(
                KeyCall(0x61, true), KeyCall(0x61, false),
                KeyCall(RemoteKeysyms.RETURN, true), KeyCall(RemoteKeysyms.RETURN, false),
                KeyCall(0x62, true), KeyCall(0x62, false),
                KeyCall(RemoteKeysyms.RETURN, true), KeyCall(RemoteKeysyms.RETURN, false),
                KeyCall(0x63, true), KeyCall(0x63, false),
                KeyCall(RemoteKeysyms.RETURN, true), KeyCall(RemoteKeysyms.RETURN, false),
            ),
            sink.keys,
        )
    }

    @Test
    fun specialKeysSendTheirKeysymDownAndUp() {
        val sink = RecordingSink()
        val keyboard = RemoteKeyboard(sink)

        keyboard.tap(RemoteSpecialKey.Backspace)
        keyboard.tap(RemoteSpecialKey.Enter)
        keyboard.tap(RemoteSpecialKey.Tab)
        keyboard.tap(RemoteSpecialKey.Escape)
        keyboard.tap(RemoteSpecialKey.Delete)
        keyboard.tap(RemoteSpecialKey.Left)
        keyboard.tap(RemoteSpecialKey.Up)
        keyboard.tap(RemoteSpecialKey.Right)
        keyboard.tap(RemoteSpecialKey.Down)

        assertEquals(
            listOf(
                KeyCall(0xFF08, true), KeyCall(0xFF08, false),
                KeyCall(0xFF0D, true), KeyCall(0xFF0D, false),
                KeyCall(0xFF09, true), KeyCall(0xFF09, false),
                KeyCall(0xFF1B, true), KeyCall(0xFF1B, false),
                KeyCall(0xFFFF, true), KeyCall(0xFFFF, false),
                KeyCall(0xFF51, true), KeyCall(0xFF51, false),
                KeyCall(0xFF52, true), KeyCall(0xFF52, false),
                KeyCall(0xFF53, true), KeyCall(0xFF53, false),
                KeyCall(0xFF54, true), KeyCall(0xFF54, false),
            ),
            sink.keys,
        )
    }

    @Test
    fun inactiveKeyboardSendsNothing() {
        val sink = RecordingSink()
        val keyboard = RemoteKeyboard(sink) { false }

        keyboard.typeText("abc")
        keyboard.tap(RemoteSpecialKey.Enter)
        keyboard.tap(RemoteSpecialKey.Backspace)

        assertEquals(emptyList<KeyCall>(), sink.keys)
    }
}
