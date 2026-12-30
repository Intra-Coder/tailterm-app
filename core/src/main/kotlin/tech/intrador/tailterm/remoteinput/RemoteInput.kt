package tech.intrador.tailterm.remoteinput

/** The RFB input boundary: the Android session adapts this to VncSession only while active. */
interface RemoteInputSink {
    fun pointer(x: Int, y: Int, buttons: Int)
    fun key(keysym: Int, pressed: Boolean)
}

/** RFB pointer button mask bits. */
object RemoteButtons {
    const val LEFT: Int = 1
    const val WHEEL_UP: Int = 8
    const val WHEEL_DOWN: Int = 16
}

/** X11 keysyms used by remote screen keys and text. */
object RemoteKeysyms {
    const val BACKSPACE: Int = 0xFF08
    const val TAB: Int = 0xFF09
    const val RETURN: Int = 0xFF0D
    const val ESCAPE: Int = 0xFF1B
    const val LEFT: Int = 0xFF51
    const val UP: Int = 0xFF52
    const val RIGHT: Int = 0xFF53
    const val DOWN: Int = 0xFF54
    const val DELETE: Int = 0xFFFF
}

enum class RemoteSpecialKey(val keysym: Int) {
    Backspace(RemoteKeysyms.BACKSPACE),
    Tab(RemoteKeysyms.TAB),
    Enter(RemoteKeysyms.RETURN),
    Escape(RemoteKeysyms.ESCAPE),
    Delete(RemoteKeysyms.DELETE),
    Left(RemoteKeysyms.LEFT),
    Up(RemoteKeysyms.UP),
    Right(RemoteKeysyms.RIGHT),
    Down(RemoteKeysyms.DOWN),
}

private const val UNICODE_KEYSYM_BASE = 0x01000000

/** The X11 keysym for a Unicode code point, or null for controls that have no keysym. */
fun keysymFor(codepoint: Int): Int? {
    if (codepoint < 0 || codepoint > 0x10FFFF || codepoint in 0xD800..0xDFFF) return null
    return when (codepoint) {
        0x0A, 0x0D -> RemoteKeysyms.RETURN
        0x09 -> RemoteKeysyms.TAB
        0x08 -> RemoteKeysyms.BACKSPACE
        0x7F -> RemoteKeysyms.DELETE
        0x1B -> RemoteKeysyms.ESCAPE
        in 0x20..0x7E, in 0xA0..0xFF -> codepoint
        in 0x00..0x1F, in 0x80..0x9F -> null
        else -> UNICODE_KEYSYM_BASE or codepoint
    }
}

/** Translates committed IME text and special keys into RFB key events while [active]. */
class RemoteKeyboard(
    private val sink: RemoteInputSink,
    private val active: () -> Boolean = { true },
) {
    fun typeText(text: CharSequence) {
        if (!active()) return
        var index = 0
        while (index < text.length) {
            val codepoint = Character.codePointAt(text, index)
            index += Character.charCount(codepoint)
            val keysym = when (codepoint) {
                '\r'.code -> {
                    if (index < text.length && text[index] == '\n') index++
                    RemoteKeysyms.RETURN
                }

                '\n'.code -> RemoteKeysyms.RETURN
                else -> keysymFor(codepoint)
            }
            keysym?.let { sink.key(it, true); sink.key(it, false) }
        }
    }

    fun tap(key: RemoteSpecialKey) {
        if (!active()) return
        sink.key(key.keysym, true)
        sink.key(key.keysym, false)
    }
}
