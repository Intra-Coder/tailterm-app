package tech.intrador.tailterm

import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import tech.intrador.tailterm.files.EditorDraft
import tech.intrador.tailterm.files.EditorDraftStore

/**
 * Keeps a removed manual Machine forgotten. A connection or a File browser visit can outlive the
 * removal of its Machine — a host key prompt still open, a reconnect under way, a draft being
 * written — so what it learns goes to the phone's stores only through [hostKeysFor] and
 * [draftsFor], which drop a write when the Machine was removed since they were called, even if it
 * was added again, and when a manual Machine is not in [manualMachines].
 *
 * Share one with the Machine directory, which removes through [removing], and with everything that
 * connects to Machines. Without [manualMachines] only removals count.
 */
class MachineRecords(private val manualMachines: ManualMachineStore? = null) {
    /** Held by one write or one removal at a time, so a write lands wholly before a removal or not at all. */
    private val lock = Mutex()

    /** How many times a Machine of each name was removed since the app started; no attempt outlives the app. */
    private val removals = ConcurrentHashMap<String, Int>()

    /** [store] for one connection attempt to [machine], starting now. */
    internal fun hostKeysFor(machine: Machine, store: HostKeyStore): HostKeyStore {
        val hold = Hold(machine)
        return object : HostKeyStore by store {
            override suspend fun remember(machine: String, keys: List<String>) =
                hold.write { store.remember(machine, keys) }
        }
    }

    /** [store] for one File browser visit to [machine], starting now. */
    internal fun draftsFor(machine: Machine, store: EditorDraftStore): EditorDraftStore {
        val hold = Hold(machine)
        return object : EditorDraftStore by store {
            override suspend fun save(machine: String, path: String, draft: EditorDraft) =
                hold.write { store.save(machine, path, draft) }
        }
    }

    /** Runs [erase], which forgets the Machine named [name]; when it returns, nothing begun before may write about it. */
    internal suspend fun removing(name: String, erase: suspend () -> Unit) = lock.withLock {
        erase()
        removals.merge(name, 1, Int::plus)
        Unit
    }

    /** [machine] as it stands now, to tell at each write whether it is still the same one. */
    private inner class Hold(private val machine: Machine) {
        private val since = removals[machine.name]

        suspend fun write(store: suspend () -> Unit) = lock.withLock {
            val listed = manualMachines == null || !machine.manual || machine.name in manualMachines.load()
            if (listed && removals[machine.name] == since) store()
        }
    }
}
