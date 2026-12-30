package tech.intrador.tailterm.machines

import android.app.Application
import java.io.IOException
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import tech.intrador.tailterm.Discovery
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.MachineList
import tech.intrador.tailterm.MachineLoginDefaults
import tech.intrador.tailterm.MachineOptions
import tech.intrador.tailterm.TailtermApplication

/**
 * What the Machine list shows: the directory's [list] — rows and their source as one snapshot —
 * and where discovery stands.
 */
sealed interface MachineListState {
    val list: MachineList
    val machines: List<Machine> get() = list.machines
    val loginDefaults: MachineLoginDefaults

    /** Loading local data before deciding whether there is anything to query. */
    data class Reading(
        override val list: MachineList,
        override val loginDefaults: MachineLoginDefaults = MachineLoginDefaults(),
    ) : MachineListState

    /** Asking the Seeds. */
    data class Discovering(override val list: MachineList, override val loginDefaults: MachineLoginDefaults) : MachineListState

    /** The Seeds were asked; [discovery] says which answered or why none did. */
    data class Discovered(
        val discovery: Discovery,
        override val list: MachineList,
        override val loginDefaults: MachineLoginDefaults,
    ) : MachineListState
}

/** Where a save of the options sheet stands; each outcome is its own, even of the same options. */
sealed interface OptionsSave {
    data object Running : OptionsSave

    /** [options] were saved. */
    class Done(val options: MachineOptions, val machine: Machine?) : OptionsSave

    /** The options could not be written; the sheet keeps what the owner typed. */
    class Failed : OptionsSave
}

/** A manual Machine, named [machine], that could not be removed; each failure is its own, even of the same Machine. */
class RemovalFailure(val machine: String)

/**
 * Shows cached Machines while discovering on startup and on refresh. Seed queries verify each
 * Seed's host key against the remembered keys, which the answering Seed's published keys update.
 *
 * The rows come from the Machine directory's published list alone: discoveries, adds, removals
 * and saved options all publish through it in order, so an add that returned is on the list
 * whatever discovery does meanwhile, and the source line always describes the rows shown.
 */
class MachineListViewModel(
    application: Application,
) : AndroidViewModel(application) {
    private val app = application as TailtermApplication
    internal val seedStore = app.seedStore
    private val directory = app.directory

    private val outcome = MutableStateFlow<Discovery?>(null)
    private val querying = MutableStateFlow(false)
    private val loginDefaults = MutableStateFlow(MachineLoginDefaults())

    val state: StateFlow<MachineListState> = combine(outcome, querying, directory.listed, loginDefaults) { discovery, busy, list, defaults ->
        when {
            busy -> MachineListState.Discovering(list, defaults)
            discovery != null -> MachineListState.Discovered(discovery, list, defaults)
            else -> MachineListState.Reading(list, defaults)
        }
    }.stateIn(viewModelScope, SharingStarted.Eagerly, MachineListState.Reading(directory.listed.value))

    private val _optionsSave = MutableStateFlow<OptionsSave?>(null)

    /** The open options sheet's last save, or null when it has made none. */
    val optionsSave = _optionsSave.asStateFlow()

    private val _removalFailure = MutableStateFlow<RemovalFailure?>(null)

    /** The last removal, when it failed and the owner has not been told; see [removalFailureShown]. */
    val removalFailure = _removalFailure.asStateFlow()

    private var discovering: Job? = null

    init {
        startDiscovery(loadCache = true)
    }

    /**
     * Records that the owner opened or resumed a Session on [machine], making it the most recent
     * Machine on the list and on the launcher. A storage failure only leaves the recents as they were.
     */
    fun opened(machine: Machine) {
        app.machineShortcuts.reportOpened(machine)
        viewModelScope.launch {
            try {
                directory.opened(machine)
            } catch (_: IOException) {
                // The Session opens all the same; the next one records again.
            }
        }
    }

    /** The listed Machine a launcher shortcut names, or null when the list no longer has it. */
    suspend fun named(name: String): Machine? = try {
        directory.named(name)
    } catch (_: IOException) {
        null
    }

    suspend fun optionsFor(machine: Machine): MachineOptions = directory.optionsFor(machine)

    /**
     * Saves [options], reporting through [optionsSave]. It runs here and not in the sheet's scope,
     * which a rotation cancels: the write ends and the recreated sheet still learns how.
     */
    fun saveOptions(machine: Machine, options: MachineOptions) {
        if (_optionsSave.value == OptionsSave.Running) return
        _optionsSave.value = OptionsSave.Running
        viewModelScope.launch {
            _optionsSave.value = try {
                withContext(NonCancellable) { directory.saveOptions(machine, options) }
                OptionsSave.Done(options, directory.listed.value.machines.firstOrNull { it.name == machine.name })
            } catch (_: IOException) {
                OptionsSave.Failed()
            }
        }
    }

    /** The options sheet closed; the next one starts with no save to report. */
    fun optionsClosed() {
        _optionsSave.value = null
    }

    /**
     * Adds the Machine typed as [entry] (tailnet name or 100.x address) to the list; false when
     * [entry] is neither. On true the directory has already published the list with it.
     */
    suspend fun addManual(entry: String): Boolean = directory.addManual(entry) != null

    /**
     * Removes a manual Machine, forgetting its remembered host key, its options and its unsaved
     * drafts, and closes its Sessions. It runs here and not in the screen's scope, which a rotation
     * cancels. If its files cannot be written, the Machine stays listed, its Sessions stay open and
     * [removalFailure] says so, for the owner to try again.
     */
    fun removeManual(machine: Machine) {
        _removalFailure.value = null
        viewModelScope.launch {
            try {
                // Leaving the app halfway must not leave open the Sessions of a Machine it already forgot.
                withContext(NonCancellable) {
                    if (directory.removeManual(machine)) app.sessions.closeFor(machine)
                }
            } catch (_: IOException) {
                _removalFailure.value = RemovalFailure(machine.name)
            }
        }
    }

    /** The owner was told of [failure]; a newer one still waits its turn. */
    fun removalFailureShown(failure: RemovalFailure) {
        _removalFailure.compareAndSet(failure, null)
    }

    /** Asks the Seeds again, from the first. */
    fun discover() = startDiscovery(loadCache = false)

    suspend fun refreshAfterSeedEdit() {
        discovering?.cancel()
        // Local rows and existing tabs can use the saved account while a Seed is still answering.
        readLoginDefaults()
        directory.machines()
        discover()
    }

    private suspend fun readLoginDefaults() {
        loginDefaults.value = try {
            seedStore.settings().loginDefaults
        } catch (_: IOException) {
            MachineLoginDefaults()
        }
    }

    private fun startDiscovery(loadCache: Boolean) {
        if (discovering?.isActive == true) return
        querying.value = false
        discovering = viewModelScope.launch {
            if (loadCache) directory.cachedMachines()
            readLoginDefaults()
            outcome.value = directory.discover { querying.value = true }
            querying.value = false
        }
    }
}
