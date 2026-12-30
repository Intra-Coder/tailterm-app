package tech.intrador.tailterm.session

import androidx.compose.runtime.MutableFloatState
import androidx.compose.runtime.mutableFloatStateOf
import android.app.Application
import android.content.ClipData
import android.content.ClipboardManager
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.connectbot.terminal.TerminalEmulator
import org.connectbot.terminal.TerminalEmulatorFactory
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.R

/** Where a Session shown on screen stands. */
sealed interface SessionPhase {
    data object Connecting : SessionPhase

    data class ConfirmHostKey(val hostKey: HostKey) : SessionPhase

    /**
     * Tailscale SSH check mode holds the login until the owner grants the Approval at [url].
     * [browserOpened] turns true once the link has been opened, so it opens only once.
     */
    data class AwaitingApproval(val url: String, val browserOpened: Boolean = false) : SessionPhase

    data object Connected : SessionPhase

    data class Ended(val reason: CloseReason, val keepTab: Boolean = false) : SessionPhase
}

/**
 * The Session on screen with the terminal emulator that renders it. The emulator belongs to the
 * tab: a reconnect writes into the same one, so earlier output stays in its scrollback.
 *
 * @property reconnected This Session was opened by a reconnect, after an earlier one ended.
 */
data class ActiveSession(
    val machine: Machine,
    val phase: SessionPhase,
    val emulator: TerminalEmulator,
    val requestPaste: (String) -> PasteConfirmation?,
    val stickyModifiers: StickyModifiers = StickyModifiers(),
    val reconnected: Boolean = false,
    /** The Session receiving input now, and the terminal's last reported size, for [ReadingTerminal]. */
    val session: () -> Session? = { null },
    val windowSize: () -> WindowSize? = { null },
    /** The pinched font size in sp, kept while the tab lives. */
    val fontSize: MutableFloatState = mutableFloatStateOf(12f),
)

/**
 * Owns the Session and its terminal emulator so both survive rotation and other configuration
 * changes. Nothing here is persisted; the [connector] alone remembers public host keys (ADR 0001).
 * No credential is written anywhere.
 */
class SessionViewModel @JvmOverloads constructor(
    private val application: Application,
    private val connector: SessionConnector = SshSessionConnector(),
) : AndroidViewModel(application) {
    private val _active = MutableStateFlow<ActiveSession?>(null)
    val active: StateFlow<ActiveSession?> = _active.asStateFlow()

    /** The current Session; events of any earlier one are ignored. */
    @Volatile
    private var session: Session? = null
    private var relay: Job? = null
    private var reconnecting: Job? = null

    /** The terminal size the emulator last reported; a new Session starts with it. */
    @Volatile
    private var size: WindowSize? = null

    /** Created with the first Session; input and size changes go to whichever Session is current. */
    private val emulator: TerminalEmulator by lazy {
        TerminalEmulatorFactory.create(
            defaultForeground = SessionScheme.terminalForeground,
            defaultBackground = SessionScheme.terminalBackground,
            maxScrollbackLines = 10_000,
            onKeyboardInput = { bytes -> session?.write(legacyCtrlKeys(bytes)) },
            onResize = { cells ->
                val size = WindowSize(cells.columns, cells.rows, cells.widthPixels, cells.heightPixels)
                this.size = size
                session?.resize(size)
            },
        ).apply { setAnsiPalette(SessionScheme.ansiPalette) }
    }

    /** Opens a Session to [machine] as its Login user, replacing the current one. */
    fun connect(machine: Machine) {
        reconnecting?.cancel()
        open(machine)
    }

    private fun open(machine: Machine) {
        val previous = _active.value
        session?.close()
        relay?.cancel()
        val session = connector.open(machine)
        size?.let(session::resize)
        this.session = session
        val emulator = emulator
        // The earlier Session may have ended inside a full-screen program, which never got to undo its modes.
        if (previous != null) feed(RESET_MODES_FOR_NEW_SESSION)
        _active.value = ActiveSession(
            machine, SessionPhase.Connecting, emulator,
            requestPaste = { text -> this.session?.requestPaste(text) { emulator.pasteText(it) } },
            stickyModifiers = previous?.stickyModifiers ?: StickyModifiers(),
            reconnected = previous != null,
            session = { this.session },
            windowSize = { size },
            fontSize = previous?.fontSize ?: mutableFloatStateOf(12f),
        )
        relay = viewModelScope.launch(Dispatchers.Default) {
            session.events.collect { event ->
                when (event) {
                    is SessionEvent.HostKeyReceived -> setPhase(SessionPhase.ConfirmHostKey(event.hostKey), session)
                    // Closed with CloseReason.HostKeyMismatch follows and carries the key shown to the owner.
                    is SessionEvent.HostKeyMismatch -> Unit
                    is SessionEvent.ApprovalRequired -> setPhase(SessionPhase.AwaitingApproval(event.url), session)
                    is SessionEvent.Connected -> setPhase(SessionPhase.Connected, session)
                    is SessionEvent.Output -> if (this@SessionViewModel.session === session) feed(event.bytes)
                    is SessionEvent.ClipboardCopy -> withContext(Dispatchers.Main.immediate) {
                        if (this@SessionViewModel.session === session) {
                            application.getSystemService(ClipboardManager::class.java)?.setPrimaryClip(
                                ClipData.newPlainText(application.getString(R.string.session_clipboard_label), event.text),
                            )
                        }
                    }
                    is SessionEvent.Closed -> setPhase(SessionPhase.Ended(event.reason), session)
                }
            }
        }
    }

    /**
     * Opens a new Session in this tab after the last one ended, to the Machine as [resolve] finds
     * it now (its current Login user, auto-tmux and pinned keys). Its output follows the earlier
     * output in the same terminal. The tab shows [SessionPhase.Connecting] from this call on.
     */
    fun reconnect(resolve: suspend (Machine) -> Machine) {
        val ended = _active.value ?: return
        if (ended.phase !is SessionPhase.Ended) return
        _active.value = ended.copy(phase = SessionPhase.Connecting)
        reconnecting = viewModelScope.launch {
            val machine = try {
                resolve(ended.machine)
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                ended.machine
            }
            if (machine.loginUser.isBlank()) {
                _active.value = ended.copy(phase = SessionPhase.Ended(CloseReason.LoginUserRequired))
            } else {
                open(machine)
            }
        }
    }

    fun acceptHostKey() {
        val session = session ?: return
        setPhase(SessionPhase.Connecting, session)
        session.acceptHostKey()
    }

    /** Records that the Approval link was opened in the browser, so it is not opened again. */
    fun approvalOpened() {
        _active.update { active ->
            val phase = active?.phase
            if (phase is SessionPhase.AwaitingApproval) active.copy(phase = phase.copy(browserOpened = true)) else active
        }
    }

    fun declineHostKey() {
        session?.declineHostKey()
    }

    /**
     * Stops waiting for the Approval. A reconnect returns the tab to its ended state, earlier
     * output and reconnect included; true when this was the tab's first Session, which leaves
     * nothing to show, so the tab can close.
     */
    fun cancelApproval(): Boolean {
        val active = _active.value ?: return false
        if (active.phase !is SessionPhase.AwaitingApproval) return false
        val first = !active.reconnected
        if (first) session?.close()
        else endLocally(SessionPhase.Ended(CloseReason.ClosedByOwner, keepTab = true))
        return first
    }

    internal fun onServiceInterrupted() {
        endLocally(SessionPhase.Ended(CloseReason.Dropped(null)))
    }

    /** Detach before closing so the connector's ClosedByOwner cannot override this outcome. */
    private fun endLocally(ended: SessionPhase.Ended) {
        val active = _active.value ?: return
        if (active.phase is SessionPhase.Ended) return
        reconnecting?.cancel()
        val interrupted = session
        session = null
        relay?.cancel()
        _active.update { if (it == null || it.phase is SessionPhase.Ended) it else it.copy(phase = ended) }
        interrupted?.close()
    }

    /** Ends the Session at the owner's request. */
    fun disconnect() {
        session?.close()
    }

    /** The tab closed: ends the Session, if any, and releases the terminal. */
    override fun onCleared() {
        reconnecting?.cancel()
        session?.close()
        session = null
        relay?.cancel()
        _active.value?.emulator?.close()
        _active.value = null
    }

    private fun feed(bytes: ByteArray) {
        try {
            emulator.writeInput(bytes)
        } catch (_: IllegalStateException) {
            // The emulator was closed while leaving the screen; the output has nowhere to go.
        }
    }

    private fun setPhase(phase: SessionPhase, from: Session) {
        _active.update { if (session === from) it?.copy(phase = phase) else it }
    }
}

/**
 * Undoes the terminal modes a program on the earlier Session may have left set, before the next
 * Session writes to the same emulator. Not a full reset (RIS), which would erase the primary
 * screen and its scrollback. The cursor stays where it is.
 *
 * - `CAN` cancels any incomplete control string without delivering its payload.
 * - `CSI ? 1047 l` leaves the alternate screen for the primary one, which keeps scrollback.
 * - `CSI ! p` (DECSTR, soft reset) clears cursor-key and keypad application modes, bracketed
 *   paste, focus reporting, origin and insert modes, the scroll region and margins, and character
 *   attributes, and shows the cursor again.
 * - `CSI ? 1000 l` turns mouse reporting off; DECSTR alone does not tell the emulator.
 * - `OSC 112 BEL` restores the default cursor colour.
 * - `OSC 8 ; ; BEL` ends any hyperlink span the earlier Session left active.
 */
private val RESET_MODES_FOR_NEW_SESSION = "\u0018\u001b[?1047l\u001b[!p\u001b[?1000l\u001b]112\u0007\u001b]8;;\u0007".toByteArray()
