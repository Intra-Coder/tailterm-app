package tech.intrador.tailterm.session

import android.app.Application
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.ViewModelStore
import androidx.lifecycle.viewmodel.initializer
import androidx.lifecycle.viewmodel.viewModelFactory
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.flatMapLatest
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.launch
import tech.intrador.tailterm.Machine

/**
 * Keeps terminal history separate from the count of Sessions that are still live. Every tab opens
 * its Session through [connector], which holds the remembered host keys; a reconnect first
 * [resolve]s the tab's Machine again from the Machine directory.
 *
 * [keepAlive] starts the service that keeps live Sessions running in the background; it starts
 * nothing while the app is in the background, so [onForeground] calls it again.
 */
class SessionRegistry internal constructor(
    private val application: Application,
    private val connector: SessionConnector = SshSessionConnector(),
    private val resolve: suspend (Machine) -> Machine = { it },
    private val keepAlive: () -> Unit,
) {
    class Tab internal constructor(val id: Int, val machine: Machine, application: Application, connector: SessionConnector) {
        private val store = ViewModelStore()
        val session = ViewModelProvider.create(
            store,
            viewModelFactory { initializer { SessionViewModel(application, connector) } },
        )[SessionViewModel::class]

        /** The use counter's value the last time this tab came to the front, so [mostRecent] can compare. */
        internal var lastUsed: Long = 0

        internal fun close() = store.clear()
    }

    private val _tabs = MutableStateFlow<List<Tab>>(emptyList())
    val tabs = _tabs.asStateFlow()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private val endObservers = mutableMapOf<Tab, Job>()
    private var nextId = 1
    private var useCounter = 0L

    @OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
    internal fun observeLiveCount(scope: CoroutineScope, onCount: (Int) -> Unit): Job = scope.launch {
        tabs.flatMapLatest { current ->
            if (current.isEmpty()) flowOf(0)
            else combine(current.map { it.session.active }) { states ->
                states.count { it != null && it.phase !is SessionPhase.Ended }
            }
        }.collect { onCount(liveCount()) }
    }

    internal fun liveCount() = tabs.value.count {
        val active = it.session.active.value
        active != null && active.phase !is SessionPhase.Ended
    }

    /** The app is visible again: live Sessions get the service they could not get before. */
    internal fun onForeground() {
        if (liveCount() > 0) keepAlive()
    }

    /** Called from the main thread, like [close]. */
    fun open(machine: Machine): Tab {
        if (liveCount() == 0) keepAlive()
        val tab = Tab(nextId++, machine, application, connector)
        tab.session.connect(machine)
        _tabs.value += tab
        // After the tab is in the list: touch ignores a tab that is not.
        touch(tab)
        endObservers[tab] = scope.launch {
            tab.session.active.first { it?.phase.isNormalEnd() }
            close(tab)
        }
        return tab
    }

    /**
     * Records that the owner is looking at [tab]. The Machine list resumes the most recently
     * used Session of a Machine, so every selection — explicit or because a neighbour closed —
     * counts as use.
     */
    fun touch(tab: Tab) {
        if (tab in tabs.value) tab.lastUsed = ++useCounter
    }

    /**
     * The tab of [machine] the owner used most recently, or null when it has none. Every open
     * tab counts, an ended one included: resuming it shows its ended notice. Machines compare
     * by name, the Machine's identity, because a refresh returns new instances of the same one.
     */
    fun mostRecent(machine: Machine): Tab? =
        tabs.value.filter { it.machine.name == machine.name }.maxByOrNull { it.lastUsed }

    fun reconnect(tab: Tab) {
        val phase = tab.session.active.value?.phase
        if (tab !in tabs.value || phase !is SessionPhase.Ended || phase.isNormalEnd()) return
        if (liveCount() == 0) keepAlive()
        tab.session.reconnect(resolve)
    }

    internal fun closeAll() {
        // The notification disconnects live Sessions, not tabs retained for an earlier failure.
        tabs.value.filter {
            val phase = it.session.active.value?.phase
            phase !is SessionPhase.Ended || phase.isNormalEnd()
        }.forEach(::close)
    }

    /** Closes every tab of [machine], ended ones included: it was removed from the phone. */
    internal fun closeFor(machine: Machine) {
        tabs.value.filter { it.machine.name == machine.name }.forEach(::close)
    }

    internal fun onServiceInterrupted() {
        tabs.value.forEach { it.session.onServiceInterrupted() }
    }

    fun close(tab: Tab) {
        if (tab !in tabs.value) return
        endObservers.remove(tab)?.cancel()
        _tabs.value -= tab
        tab.close()
    }
}

private fun SessionPhase?.isNormalEnd(): Boolean = when (val reason = (this as? SessionPhase.Ended)?.reason) {
    CloseReason.ClosedByOwner -> !keepTab
    is CloseReason.RemoteExit -> reason.status == 0L
    else -> false
}
