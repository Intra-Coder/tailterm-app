package tech.intrador.tailterm.session

import kotlinx.coroutines.flow.Flow
import tech.intrador.tailterm.Machine

/** Opens Sessions to Machines. */
fun interface SessionConnector {
    /** Starts connecting to [machine] at once; follow progress on [Session.events]. */
    fun open(machine: Machine): Session
}

/**
 * One SSH connection with an interactive terminal.
 *
 * [events] supports a single collector. The Session waits after [SessionEvent.HostKeyReceived]
 * until the owner calls [acceptHostKey] or [declineHostKey]; no login is attempted before that.
 */
interface Session {
    val events: Flow<SessionEvent>

    /** Trusts the host key reported in [SessionEvent.HostKeyReceived] and lets the login proceed. */
    fun acceptHostKey()

    /** Refuses the host key; the Session closes with [CloseReason.HostKeyDeclined]. */
    fun declineHostKey()

    /** Sends input bytes (keyboard, paste) to the remote terminal, in call order. */
    fun write(bytes: ByteArray)

    /**
     * True while the program on screen takes scrolling itself: it asked for mouse reports, or it
     * runs on the alternate screen, which keeps no scrollback.
     */
    val takesScroll: Boolean

    /**
     * Scrolls the program on screen by [rows] terminal rows, positive towards older content, with
     * the pointer over the cell at [column], [row] (from 0). Does nothing unless [takesScroll].
     */
    fun scroll(rows: Int, column: Int, row: Int)

    /**
     * Sends short pastes through [send]; longer ones are held until confirmed or discarded. [send]
     * gets the text as a terminal types it: see [pasteSafe].
     */
    fun requestPaste(text: String, send: (String) -> Unit): PasteConfirmation? {
        if (text.isEmpty()) return null
        // CRLF is one separator, and a final separator terminates rather than adds a line.
        val lines = text.lineSequence().count() - if (text.last() in "\r\n") 1 else 0
        val typed = pasteSafe(text)
        if (lines > 5) return PasteConfirmation(lines) { send(typed) }
        send(typed)
        return null
    }

    /** Reports the terminal view size; the latest size is sent to the Machine. */
    fun resize(size: WindowSize)

    /** Ends the Session from this side. */
    fun close()
}

/** A deferred paste. Discard this value to cancel without sending anything. */
class PasteConfirmation internal constructor(val lineCount: Int, private val send: () -> Unit) {
    fun confirm() = send()
}

/** Terminal size in character cells, with optional pixel dimensions. */
data class WindowSize(
    val columns: Int,
    val rows: Int,
    val widthPixels: Int = 0,
    val heightPixels: Int = 0,
)

/**
 * A Machine's SSH host key as shown to the owner.
 *
 * @property algorithm SSH key type, e.g. `ssh-ed25519`.
 * @property fingerprint SHA-256 fingerprint in OpenSSH format, e.g. `SHA256:47DEQ…`.
 */
data class HostKey(
    val algorithm: String,
    val fingerprint: String,
)

/**
 * Pasted text as xterm sends it: each line break as the carriage return that Enter types, and
 * xterm's default `disallowedPasteControls` (BS, DEL, ENQ, EOT, ESC, NUL) as spaces. Without
 * ESC a paste cannot inject escape sequences, nor be read as one of the keyboard's key reports.
 */
private fun pasteSafe(text: String): String {
    val lines = text.replace("\r\n", "\r").replace('\n', '\r')
    return buildString(lines.length) {
        for (ch in lines) append(if (ch.code in disallowedPasteControls) ' ' else ch)
    }
}

private val disallowedPasteControls = setOf(0x00, 0x04, 0x05, 0x08, 0x1b, 0x7f)
