package tech.intrador.tailterm.session

/** Rows of finger travel that make one notch of the wheel; programs scroll several lines per notch. */
private const val ROWS_PER_NOTCH = 3

private const val ESC = "\u001b"

/**
 * The modes of the remote program that decide what scrolling sends it, read from the CSI
 * sequences in its output. It follows termlib 0.5.2's libvterm (`state.c`) for what turns them
 * on and off, plus xterm's alternate scroll (`?1007`, on by default), which libvterm ignores.
 *
 * Output is read on one thread and [wheel] is called on another.
 */
internal class TerminalModes {
    private enum class MouseEncoding { X10, UTF8, SGR, RXVT }

    @Volatile private var mouse = false
    @Volatile private var encoding = MouseEncoding.X10
    @Volatile private var alternateScreen = false
    @Volatile private var alternateScroll = true
    @Volatile private var applicationCursorKeys = false

    /** Rows scrolled that do not yet make a whole notch; only the caller of [wheel] uses it. */
    private var pendingRows = 0

    val takesScroll: Boolean get() = mouse || (alternateScreen && alternateScroll)

    /**
     * A CSI sequence: its leader and intermediate bytes with the final one, such as `?h` for
     * `ESC [ ? 1049 h`, and its [parameters], negative where one is missing.
     */
    fun csi(function: String, parameters: IntArray) {
        if (function == "!p") {
            // DECSTR stays on its screen, but ends mouse reporting and the arrows' application mode.
            applicationCursorKeys = false
            mouse = false
            return
        }
        val set = when (function) {
            "?h" -> true
            "?l" -> false
            else -> return
        }
        for (mode in parameters) {
            when (mode) {
                1 -> applicationCursorKeys = set
                1000, 1002, 1003 -> mouse = set
                1005 -> encoding = if (set) MouseEncoding.UTF8 else MouseEncoding.X10
                1006 -> encoding = if (set) MouseEncoding.SGR else MouseEncoding.X10
                1015 -> encoding = if (set) MouseEncoding.RXVT else MouseEncoding.X10
                1007 -> alternateScroll = set
                1047, 1049 -> alternateScreen = set
            }
        }
    }

    /**
     * RIS (`ESC c`), which the owner's `reset` sends after a program died without undoing its
     * modes. libvterm keeps showing the alternate screen, but no program is left on it to scroll.
     */
    fun reset() {
        applicationCursorKeys = false
        mouse = false
        alternateScreen = false
        alternateScroll = true
    }

    /**
     * The input that scrolls the program by [rows], positive towards older content, with the
     * pointer at [column], [row] (from 0): wheel reports when it asked for the mouse, arrow keys
     * on the alternate screen otherwise, and nothing when it does not take scrolling.
     */
    fun wheel(rows: Int, column: Int, row: Int): ByteArray {
        if (!takesScroll) {
            pendingRows = 0
            return ByteArray(0)
        }
        if (!mouse) {
            pendingRows = 0
            val arrow = (if (applicationCursorKeys) "${ESC}O" else "$ESC[") + if (rows > 0) "A" else "B"
            return arrow.repeat(kotlin.math.abs(rows)).encodeToByteArray()
        }
        // A change of direction starts over, so the first notch back is not delayed.
        if (rows > 0 != pendingRows > 0) pendingRows = 0
        pendingRows += rows
        val notches = pendingRows / ROWS_PER_NOTCH
        pendingRows -= notches * ROWS_PER_NOTCH
        if (notches == 0) return ByteArray(0)
        val report = report(if (notches > 0) 64 else 65, column.coerceAtLeast(0), row.coerceAtLeast(0))
        val bytes = java.io.ByteArrayOutputStream()
        repeat(kotlin.math.abs(notches)) { bytes.write(report) }
        return bytes.toByteArray()
    }

    private fun report(button: Int, column: Int, row: Int): ByteArray = when (encoding) {
        MouseEncoding.SGR -> "$ESC[<$button;${column + 1};${row + 1}M".encodeToByteArray()
        MouseEncoding.RXVT -> "$ESC[${button + 32};${column + 1};${row + 1}M".encodeToByteArray()
        MouseEncoding.UTF8 -> "$ESC[M".encodeToByteArray() +
            String(charArrayOf((button + 32).toChar(), (column + 33).toChar(), (row + 33).toChar())).encodeToByteArray()
        // One byte per number, so the legacy form cannot name a cell past 222.
        MouseEncoding.X10 -> "$ESC[M".encodeToByteArray() +
            byteArrayOf((button + 32).toByte(), (column + 33).coerceAtMost(255).toByte(), (row + 33).coerceAtMost(255).toByte())
    }
}
