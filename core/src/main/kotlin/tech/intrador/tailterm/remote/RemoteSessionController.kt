package tech.intrador.tailterm.remote

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.remoteinput.RemoteImeRouter
import tech.intrador.tailterm.remoteinput.RemoteInputSink
import tech.intrador.tailterm.remoteinput.RemotePort
import tech.intrador.tailterm.remoteinput.RemoteSpecialKey
import tech.intrador.tailterm.vnc.VncCloseReason
import tech.intrador.tailterm.vnc.VncDestination
import tech.intrador.tailterm.vnc.VncEvent
import tech.intrador.tailterm.vnc.VncRouteRefusal
import tech.intrador.tailterm.vnc.VncSession

/** One immutable full framebuffer snapshot delivered by the VNC core. */
class RemoteFrame(val width: Int, val height: Int, val pixels: IntArray)

sealed interface RemotePhase {
    data object Connecting : RemotePhase
    data object PasswordRequired : RemotePhase
    data class Active(val width: Int, val height: Int) : RemotePhase
    data class Ended(val reason: VncCloseReason, val backgrounded: Boolean = false) : RemotePhase
}

data class RemoteUiState(
    val machine: Machine,
    val port: Int = RemotePort.DEFAULT,
    val phase: RemotePhase = RemotePhase.Connecting,
    val frame: RemoteFrame? = null,
)

private data class PendingClose(val backgrounded: Boolean)

private data class ClosedAction(
    val nextPort: Int?,
    val close: PendingClose?,
    val reason: VncCloseReason,
)

/**
 * Pure state machine for one remote-screen visit: it opens attempts, routes core events into the
 * UI state, orders close-before-reopen, ignores stale sessions/events, and owns the route-loss
 * handshake with the dialer. All shared state with the route-loss callback is guarded by
 * [routeLock], so a loss before session assignment is never lost and an invalidated attempt
 * closes the session it produced instead of continuing.
 */
class RemoteSessionController(
    private val machine: Machine,
    private val open: (VncDestination, () -> Unit) -> VncSession,
    private val onSessionOpened: (VncSession) -> Unit = {},
) {
    private val _state = MutableStateFlow(RemoteUiState(machine))
    val state: StateFlow<RemoteUiState> = _state.asStateFlow()

    private val routeLock = Any()
    private var token = 0L
    private var activeSession: VncSession? = null
    private var routeLostWhileOpening = false

    private var started = false
    private var pendingClose: PendingClose? = null
    private var pendingNextPort: Int? = null

    val ime = RemoteImeRouter(
        sink = object : RemoteInputSink {
            override fun pointer(x: Int, y: Int, buttons: Int) {
                this@RemoteSessionController.pointer(x, y, buttons)
            }

            override fun key(keysym: Int, pressed: Boolean) {
                this@RemoteSessionController.key(keysym, pressed)
            }
        },
        active = { activeSessionForInput() != null },
    )

    fun start() {
        if (started) return
        started = true
        startAttempt(RemotePort.DEFAULT)
    }

    private fun startAttempt(port: Int) {
        val attempt: Long
        val previous: VncSession?
        synchronized(routeLock) {
            token += 1
            attempt = token
            previous = activeSession
            activeSession = null
            routeLostWhileOpening = false
        }
        pendingClose = null
        pendingNextPort = null
        if (previous != null) closeSessionQuietly(previous)
        publish(RemoteUiState(machine = machine, port = port, phase = RemotePhase.Connecting, frame = null))

        val opened = try {
            open(VncDestination(machine, port)) { onRouteLost(attempt) }
        } catch (_: VncRouteRefusal.Unavailable) {
            finishIfCurrent(attempt, RemotePhase.Ended(VncCloseReason.RouteUnavailable))
            return
        } catch (_: VncRouteRefusal.Unverified) {
            finishIfCurrent(attempt, RemotePhase.Ended(VncCloseReason.RouteUnverified))
            return
        } catch (_: Exception) {
            finishIfCurrent(attempt, RemotePhase.Ended(VncCloseReason.Dropped(null)))
            return
        }

        val lostWhileOpening: Boolean? = synchronized(routeLock) {
            if (token != attempt) {
                null
            } else {
                activeSession = opened
                val pending = routeLostWhileOpening
                routeLostWhileOpening = false
                pending
            }
        }
        if (lostWhileOpening == null) {
            closeSessionQuietly(opened)
            return
        }
        onSessionOpened(opened)
        if (lostWhileOpening) {
            val stillAttached = synchronized(routeLock) { activeSession === opened }
            if (stillAttached) opened.routeLost()
        }
    }

    private fun onRouteLost(attempt: Long) {
        val target: VncSession? = synchronized(routeLock) {
            if (token != attempt) {
                null
            } else {
                val current = activeSession
                if (current == null) {
                    routeLostWhileOpening = true
                    null
                } else {
                    current
                }
            }
        }
        target?.routeLost()
    }

    private fun finishIfCurrent(attempt: Long, ended: RemotePhase.Ended) {
        val next: RemoteUiState? = synchronized(routeLock) {
            if (token != attempt) null else _state.value.copy(phase = ended, frame = null)
        }
        if (next != null) publish(next)
    }

    /** Applies a port override for this visit's next attempt; false when the text is invalid. */
    fun applyPort(text: String): Boolean {
        val port = RemotePort.parse(text) ?: return false
        if (port == _state.value.port) return true
        val current = synchronized(routeLock) { activeSession }
        if (current == null) {
            startAttempt(port)
        } else {
            pendingClose = null
            pendingNextPort = port
            publish(_state.value.copy(port = port, phase = RemotePhase.Connecting, frame = null))
            closeSessionQuietly(current)
        }
        return true
    }

    /** Starts a fresh attempt after an ended state, using the same port and no saved password. */
    fun retry() {
        if (_state.value.phase !is RemotePhase.Ended) return
        if (synchronized(routeLock) { activeSession } != null) return
        startAttempt(_state.value.port)
    }

    /**
     * Sends the password once while the core asks for it. The temporary array is zeroed before
     * returning, and no copy is retained by this controller.
     */
    fun submitPassword(password: String) {
        val current = synchronized(routeLock) { activeSession } ?: return
        if (_state.value.phase !is RemotePhase.PasswordRequired) return
        val chars = password.toCharArray()
        publish(_state.value.copy(phase = RemotePhase.Connecting))
        try {
            current.providePassword(chars)
        } catch (_: Exception) {
            closeSessionQuietly(current)
            publish(_state.value.copy(phase = RemotePhase.Ended(VncCloseReason.Dropped(null)), frame = null))
        } finally {
            chars.fill('\u0000')
        }
    }

    /** Asks the core to close the current attempt and waits for its final `Closed` event. */
    fun disconnect() {
        pendingNextPort = null
        val current = synchronized(routeLock) { activeSession }
        if (current == null) {
            if (_state.value.phase !is RemotePhase.Ended) {
                publish(_state.value.copy(phase = RemotePhase.Ended(VncCloseReason.ClosedByOwner), frame = null))
            }
            return
        }
        pendingClose = PendingClose(backgrounded = false)
        closeSessionQuietly(current)
    }

    /** The app went to a real background (not a configuration change): end the session now. */
    fun onAppBackground() {
        if (_state.value.phase is RemotePhase.Ended) return
        pendingNextPort = null
        val current = synchronized(routeLock) { activeSession }
        if (current == null) {
            publish(_state.value.copy(phase = RemotePhase.Ended(VncCloseReason.ClosedByOwner, backgrounded = true), frame = null))
            return
        }
        pendingClose = PendingClose(backgrounded = true)
        closeSessionQuietly(current)
    }

    fun onEvent(source: VncSession, event: VncEvent) {
        when (event) {
            VncEvent.PasswordRequired -> updateIfCurrent(source) { current ->
                if (pendingClose == null && pendingNextPort == null && current.phase is RemotePhase.Connecting) {
                    current.copy(phase = RemotePhase.PasswordRequired, frame = null)
                } else {
                    current
                }
            }

            is VncEvent.Connected -> updateIfCurrent(source) { current ->
                if (pendingClose == null && pendingNextPort == null &&
                    (current.phase is RemotePhase.Connecting || current.phase is RemotePhase.PasswordRequired)
                ) {
                    current.copy(phase = RemotePhase.Active(event.width, event.height), frame = null)
                } else {
                    current
                }
            }

            is VncEvent.Frame -> updateIfCurrent(source) { current ->
                if (pendingClose == null && pendingNextPort == null && current.phase is RemotePhase.Active) {
                    current.copy(frame = RemoteFrame(event.width, event.height, event.pixels))
                } else {
                    current
                }
            }

            is VncEvent.Closed -> handleClosed(source, event.reason)
        }
    }

    private fun updateIfCurrent(source: VncSession, transform: (RemoteUiState) -> RemoteUiState) {
        val next: RemoteUiState? = synchronized(routeLock) {
            if (activeSession !== source) null else transform(_state.value)
        }
        if (next != null) publish(next)
    }

    private fun handleClosed(source: VncSession, reason: VncCloseReason) {
        val action = synchronized(routeLock) {
            if (activeSession !== source) return
            activeSession = null
            routeLostWhileOpening = false
            val finished = ClosedAction(pendingNextPort, pendingClose, reason)
            pendingNextPort = null
            pendingClose = null
            finished
        }
        when {
            action.nextPort != null -> startAttempt(action.nextPort)
            action.close != null -> publish(
                _state.value.copy(
                    phase = RemotePhase.Ended(VncCloseReason.ClosedByOwner, action.close.backgrounded),
                    frame = null,
                ),
            )

            else -> publish(_state.value.copy(phase = RemotePhase.Ended(action.reason), frame = null))
        }
    }

    fun pointer(x: Int, y: Int, buttons: Int) {
        activeSessionForInput()?.pointer(x, y, buttons)
    }

    fun key(keysym: Int, pressed: Boolean) {
        activeSessionForInput()?.key(keysym, pressed)
    }

    fun typeText(text: CharSequence) {
        ime.typeText(text)
    }

    fun tapKey(key: RemoteSpecialKey) {
        ime.pressControlKey(key)
    }

    /** Stops this visit, detaching the session and ignoring later events from it. */
    fun close() {
        val previous: VncSession?
        synchronized(routeLock) {
            token += 1
            previous = activeSession
            activeSession = null
            routeLostWhileOpening = false
        }
        pendingClose = null
        pendingNextPort = null
        if (previous != null) closeSessionQuietly(previous)
    }

    private fun activeSessionForInput(): VncSession? {
        if (_state.value.phase !is RemotePhase.Active) return null
        if (pendingClose != null || pendingNextPort != null) return null
        return synchronized(routeLock) { activeSession }
    }

    private fun closeSessionQuietly(session: VncSession?) {
        if (session == null) return
        try {
            session.close()
        } catch (_: Exception) {
            // The attempt is being discarded; a failing close must not block cleanup or reopen.
        }
    }

    private fun publish(next: RemoteUiState) {
        _state.value = next
    }
}
