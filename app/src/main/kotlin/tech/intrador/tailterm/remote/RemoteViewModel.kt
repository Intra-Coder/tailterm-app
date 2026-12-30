package tech.intrador.tailterm.remote

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.remoteinput.RemoteImeRouter
import tech.intrador.tailterm.remoteinput.RemoteSpecialKey
import tech.intrador.tailterm.vnc.VncSession

/**
 * Compose-facing owner of one remote visit. The state machine, port validation, stale-event
 * filtering, close-before-reopen ordering and route-loss handshake live in the pure
 * [RemoteSessionController] in :core; this class only runs the session event collector in the
 * visit's ViewModel store so rotation keeps the attempt and leaving clears it.
 */
internal class RemoteViewModel(
    machine: Machine,
    sessions: RemoteSessionOpener,
) : ViewModel() {
    private var relay: Job? = null
    private val controller = RemoteSessionController(
        machine = machine,
        open = { destination, onRouteLost -> sessions.open(destination, onRouteLost) },
        onSessionOpened = ::collectSession,
    )
    val state: StateFlow<RemoteUiState> = controller.state
    val ime: RemoteImeRouter get() = controller.ime

    init {
        controller.start()
    }

    private fun collectSession(session: VncSession) {
        relay?.cancel()
        relay = viewModelScope.launch {
            session.events.collect { event -> controller.onEvent(session, event) }
        }
    }

    fun applyPort(text: String): Boolean = controller.applyPort(text)

    fun retry() = controller.retry()

    fun submitPassword(password: String) = controller.submitPassword(password)

    fun disconnect() = controller.disconnect()

    fun onAppBackground() = controller.onAppBackground()

    fun pointer(x: Int, y: Int, buttons: Int) = controller.pointer(x, y, buttons)

    fun key(keysym: Int, pressed: Boolean) = controller.key(keysym, pressed)

    fun typeText(text: CharSequence) = controller.typeText(text)

    fun tapKey(key: RemoteSpecialKey) = controller.tapKey(key)

    fun close() {
        relay?.cancel()
        controller.close()
    }

    override fun onCleared() {
        close()
    }
}
