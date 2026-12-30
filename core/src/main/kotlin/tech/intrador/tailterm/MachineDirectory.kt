package tech.intrador.tailterm

import java.io.IOException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import tech.intrador.tailterm.files.EditorDraftStore
import tech.intrador.tailterm.files.InMemoryEditorDraftStore

/**
 * Runs [MachineDirectory.STATUS_COMMAND] on a Seed over a credential-free Session.
 *
 * Returns the command's standard output, or null when the Seed is unreachable, refuses the login
 * or the command fails. Throws [SeedVpnOff] when the attempt lacks a VPN route. Throws [HostKeyChangedException] when the Seed presented a host key other
 * than the one pinned for it. In the app this is the Session connector's
 * [tech.intrador.tailterm.session.SshSessionConnector.seedQuery]; tests may pass a fake.
 */
fun interface SeedQuery {
    suspend fun statusJson(seed: Machine): String?
}

/** A Seed query failed because there was no VPN route to the tailnet. */
class SeedVpnOff : Exception()
/** The Seed named [seed] presented a host key other than the one pinned for it; its answer is not used. */
class HostKeyChangedException(val seed: String) : Exception("host key of $seed changed")

/** The outcome of asking the Seeds for the Machine list. */
sealed interface Discovery {
    data class NoSeeds(val machines: List<Machine>) : Discovery
    data class SeedsUnreadable(val machines: List<Machine>) : Discovery

    /**
     * The Seed named [seed] answered with [machines]: online Machines first, then offline ones,
     * each group sorted by name. [seedsWithChangedKey] lists the Seeds asked before it that were
     * skipped because they presented a host key other than their pinned one.
     */
    data class Found(
        val seed: String,
        val machines: List<Machine>,
        val seedsWithChangedKey: List<String> = emptyList(),
    ) : Discovery {
        val online: List<Machine> get() = machines.filter { it.online }
        val offline: List<Machine> get() = machines.filterNot { it.online }
    }

    /** No Seed answered and an attempt lacked a VPN route; retain the cached Machines. */
    data class VpnOff(
        val seedsTried: List<String>,
        val machines: List<Machine>,
        val seedsWithChangedKey: List<String> = emptyList(),
    ) : Discovery

    /**
     * No Seed answered with a usable Machine list; [seedsTried] lists them in the order asked,
     * [machines] holds the cached list, and [seedsWithChangedKey] the Seeds skipped because they
     * presented a host key other than their pinned one.
     */
    data class Failed(
        val seedsTried: List<String>,
        val machines: List<Machine> = emptyList(),
        val seedsWithChangedKey: List<String> = emptyList(),
    ) : Discovery
}

/**
 * Learns the owner's Machines from the first Seed that answers (ADR 0001).
 *
 * Pure Kotlin: no Android dependency. Seeds are asked one at a time in configured order; a Seed that
 * is unreachable, refuses the login, presents a changed host key, throws or returns unusable
 * output is skipped. The host keys the answering Seed publishes for each Machine are remembered
 * in [hostKeys], replacing earlier ones, so later Sessions and Seed queries verify against them;
 * share [hostKeys] with the Session connector that verifies them.
 *
 * The Machines the owner adds by hand ([manualMachines]) are merged into every list, marked
 * [Machine.manual]. A manual Machine a Seed also reports, by name, MagicDNS name or tailnet
 * address, is listed once, as the Seed reports it. Every per-Machine store is keyed by
 * [Machine.name]. Share [records] with whatever connects to Machines, so that nothing under way
 * brings back what a removal forgot.
 */
class MachineDirectory private constructor(
    private val loadSeeds: suspend () -> List<Machine>,
    private val seedQuery: SeedQuery,
    private val machineOptions: MachineOptionsStore? = null,
    private val cache: MachineCache? = null,
    private val hostKeys: HostKeyStore = InMemoryHostKeyStore(),
    private val manualMachines: ManualMachineStore = InMemoryManualMachineStore(),
    private val recentMachines: RecentMachineStore = InMemoryRecentMachineStore(),
    private val drafts: EditorDraftStore = InMemoryEditorDraftStore(),
    private val records: MachineRecords = MachineRecords(manualMachines),
    private val clock: () -> Long = System::currentTimeMillis,
    private val loginDefaults: suspend () -> MachineLoginDefaults = { MachineLoginDefaults(legacy = true) },
    private val loadSeedNames: suspend () -> List<String> = { loadSeeds().map(Machine::name) },
) {
    constructor(
        seeds: List<String> = emptyList(),
        seedQuery: SeedQuery,
        cache: MachineCache? = null,
        machineOptions: MachineOptionsStore? = null,
        hostKeys: HostKeyStore = InMemoryHostKeyStore(),
        manualMachines: ManualMachineStore = InMemoryManualMachineStore(),
        recentMachines: RecentMachineStore = InMemoryRecentMachineStore(),
        drafts: EditorDraftStore = InMemoryEditorDraftStore(),
        records: MachineRecords = MachineRecords(manualMachines),
        clock: () -> Long = System::currentTimeMillis,
        seedLoginUser: String = "",
    ) : this({ seeds.map { seedMachine(it).copy(loginUser = seedLoginUser) } }, seedQuery, machineOptions, cache, hostKeys, manualMachines, recentMachines, drafts, records, clock)

    constructor(
        seedStore: SeedStore,
        seedQuery: SeedQuery,
        cache: MachineCache? = null,
        machineOptions: MachineOptionsStore? = null,
        hostKeys: HostKeyStore = InMemoryHostKeyStore(),
        manualMachines: ManualMachineStore = InMemoryManualMachineStore(),
        recentMachines: RecentMachineStore = InMemoryRecentMachineStore(),
        drafts: EditorDraftStore = InMemoryEditorDraftStore(),
        records: MachineRecords = MachineRecords(manualMachines),
        clock: () -> Long = System::currentTimeMillis,
        loginDefaults: suspend () -> MachineLoginDefaults = { MachineLoginDefaults(legacy = true) },
    ) : this(
        seedStore::targets, seedQuery, machineOptions, cache, hostKeys, manualMachines,
        recentMachines, drafts, records, clock, loginDefaults, seedStore::load,
    )

    /**
     * Serialises every change to the list with its publication — cache reads, Seed answers, adds,
     * removals, saved options — so a slower change never publishes over a later one. Seeds are
     * asked outside it.
     */
    private val lock = Mutex()

    /** The last Seed answer, or the cached one, with its source; never includes manual Machines. Null until read. Guarded by [lock]. */
    private var reported: MachineList? = null

    private val _listed = MutableStateFlow(MachineList.EMPTY)

    /**
     * The list as last published: the last Seed answer (or the cached one) with the manual
     * Machines and their options, and the answer's [ListSource]. Every change — a cache read, a
     * Seed answer, an add, a removal, saved options — publishes a new value, so the newest value
     * reflects every change that has returned. Empty until the cache is read or a Seed answers.
     */
    val listed: StateFlow<MachineList> = _listed.asStateFlow()

    /** The current list: the last Seed answer (or cached list) and the manual Machines, without asking any Seed. */
    suspend fun machines(): List<Machine> = lock.withLock { publish().machines }

    /**
     * [machine] as the current list has it, matched by name: its Login user and auto-tmux options
     * and the host keys its Seed publishes now. A manual Machine a Seed now reports, by MagicDNS
     * name or tailnet address, resolves to that Seed's entry, as the list shows it. When a
     * Machine leaves the list, a new attempt keeps its address and keys and uses any account
     * currently configured for it or shared by the Seeds.
     */
    suspend fun current(machine: Machine): Machine {
        val machines = machines()
        val listed = machines.firstOrNull { it.name == machine.name }
            ?: machines.firstOrNull { machine.manual && it.isKnownAs(machine.name) }
        if (listed != null) return listed
        val options = readable(null) { optionsFor(machine) } ?: return machine.copy(loginUser = "")
        val sharedUser = readLoginDefaults().sharedUser
        return machine.copy(loginUser = options.loginUserOverride ?: sharedUser ?: machine.loginUser)
    }

    /**
     * Records that the owner opened [machine] in a Session, or resumed one: it becomes the most
     * recent Machine, and the list is published with it first in [MachineList.recent]. The
     * store keeps [RECENT_LIMIT] names, by [Machine.name]. A Machine no longer listed, such as
     * a manual one removed while this call waited for the lock, is not recorded.
     */
    suspend fun opened(machine: Machine) {
        lock.withLock {
            if (publish().machines.none { it.name == machine.name }) return
            val names = recentMachines.load()
            recentMachines.save((listOf(machine.name) + (names - machine.name)).take(RECENT_LIMIT))
            publish()
        }
    }

    /**
     * The listed Machine named [name], as the current list has it, without asking any Seed; the
     * cached list counts before any Seed answers. Null for a name no listed Machine has, such as
     * a launcher shortcut's Machine removed since.
     */
    suspend fun named(name: String): Machine? =
        if (name.isBlank()) null else machines().firstOrNull { it.name == name }

    /**
     * Adds the Machine the owner typed as [entry]: a tailnet name (MagicDNS short name or full
     * `.ts.net` name) or a tailnet IPv4 address (100.64.0.0/10). Null, with nothing stored, when
     * [entry] is neither. Adding a Machine already added changes nothing.
     */
    suspend fun addManual(entry: String): Machine? {
        val name = manualMachineName(entry) ?: return null
        return lock.withLock {
            val names = manualMachines.load()
            if (name !in names) manualMachines.save(names + name)
            val list = publish()
            list.machines.firstOrNull { it.manual && it.name == name }
                ?: withOptions(listOf(manualMachine(name))).single()
        }
    }

    /**
     * Removes a manual Machine and forgets its remembered host key, its options, its unsaved
     * editor drafts and that it was recent. False, with nothing changed, when [machine] is not a manual Machine or a Seed
     * reports it. Once it starts erasing, cancelling the caller no longer stops it. When a store cannot be
     * written it throws, and the Machine stays listed for the removal to be tried again.
     */
    suspend fun removeManual(machine: Machine): Boolean = lock.withLock {
        val names = manualMachines.load()
        if (!machine.manual || machine.name !in names || reported().machines.any { it.isKnownAs(machine.name) }) return@withLock false
        // Read before anything changes, so a Seed list that cannot be read leaves the Machine whole.
        val seedNames = loadSeedNames()
        withContext(NonCancellable) {
            records.removing(machine.name) {
                // The name goes last: a failure on the way leaves the Machine listed, to be removed again.
                drafts.removeAll(machine.name)
                // A Seed's key, remembered on first contact under the same name, stays pinned.
                if (machine.name !in seedNames) hostKeys.remember(machine.name, emptyList())
                machineOptions?.save(machine.name, MachineOptions())
                manualMachines.save(names - machine.name)
            }
            try {
                recentMachines.save(recentMachines.load() - machine.name)
            } catch (_: IOException) {
                // The Machine is removed all the same: it is no longer listed, so it is not recent
                // and opening it records nothing; the list below must show it gone.
            }
            publish()
        }
        true
    }

    /** The list as the cache holds it, read again: the last saved Seed answer and its source; publishes it. */
    suspend fun cachedMachines(): List<Machine> = lock.withLock {
        reported = cache?.load() ?: MachineList.EMPTY
        publish().machines
    }

    private suspend fun reported(): MachineList = reported ?: (cache?.load() ?: MachineList.EMPTY).also { reported = it }

    /** Builds the current [MachineList] from [reported] and the stores, and publishes it as [listed]. Hold [lock]. */
    private suspend fun publish(): MachineList {
        val reported = reported()
        val machines = withOptions(withManual(reported.machines))
        val recent = recentNames().mapNotNull { name -> machines.firstOrNull { it.name == name } }
        return MachineList(machines, reported.source, recent).also { _listed.value = it }
    }

    /**
     * The recent Machines' names for [publish]; none when their store cannot be read, so a
     * failing recents file never keeps the Machines themselves from being listed.
     */
    private suspend fun recentNames(): List<String> = readable(emptyList()) { recentMachines.load() }

    /**
     * What [read] returns, or [fallback] when its store file cannot be read: the list degrades
     * instead of failing. Only for reads that lead to no write of the same store.
     */
    private inline fun <T> readable(fallback: T, read: () -> T): T = try {
        read()
    } catch (_: IOException) {
        fallback
    }

    suspend fun discover(onQuerying: () -> Unit = {}): Discovery {
        val seeds = try {
            loadSeeds()
        } catch (_: IOException) {
            return Discovery.SeedsUnreadable(machines())
        }
        if (seeds.isEmpty()) return Discovery.NoSeeds(machines())
        onQuerying()
        var vpnOff = false
        val changedKey = mutableListOf<String>()
        for (seed in seeds) {
            val answer = try {
                ask(seed)
            } catch (_: SeedVpnOff) {
                vpnOff = true
                null
            } catch (_: HostKeyChangedException) {
                changedKey += seed.name
                null
            }
            val machines = answer?.let(TailscaleStatus::machines) ?: continue
            // The answer's time, taken before remembering its keys or saving it can take any.
            val answered = MachineList(arrange(machines), ListSource(seed.name, clock()))
            rememberPublishedKeys(machines)
            val listed = lock.withLock {
                cache?.save(answered)
                reported = answered
                publish().machines
            }
            return Discovery.Found(seed.name, listed, changedKey.toList())
        }
        val cached = cachedMachines()
        val seedsTried = seeds.map(Machine::name)
        return if (vpnOff) Discovery.VpnOff(seedsTried, cached, changedKey.toList())
        else Discovery.Failed(seedsTried, cached, changedKey.toList())
    }

    suspend fun optionsFor(machine: Machine): MachineOptions =
        machineOptions?.read()?.get(machine.name) ?: MachineOptions()

    /** Saves [machine]'s options; a manual Machine removed meanwhile has none to save. */
    suspend fun saveOptions(machine: Machine, options: MachineOptions) {
        val store = checkNotNull(machineOptions)
        lock.withLock {
            if (machine.manual && machine.name !in manualMachines.load()) return
            store.save(
                machine.name,
                options.copy(loginUserOverride = options.loginUserOverride?.trim()?.takeIf { it.isNotEmpty() }),
            )
            publish()
        }
    }

    private suspend fun readLoginDefaults(): MachineLoginDefaults =
        readable(MachineLoginDefaults()) { loginDefaults() }

    private suspend fun withOptions(machines: List<Machine>): List<Machine> {
        if (machines.isEmpty()) return machines
        val defaults = readLoginDefaults()
        val stored = machineOptions?.let { readable(null) { it.read() } }
        if (defaults.legacy && stored == null) return machines
        val optionsReadable = machineOptions == null || stored != null
        return machines.map { machine ->
            val options = stored?.get(machine.name)
            val defaultLoginUser = if (optionsReadable) defaults.forOs(machine.os) else null
            machine.copy(
                loginUser = options?.loginUserOverride ?: defaultLoginUser.orEmpty(),
                autoTmux = options?.autoTmux ?: if (stored == null) machine.autoTmux else false,
            )
        }
    }

    /** [machines] plus the manual Machines none of them is known as, arranged. */
    private suspend fun withManual(machines: List<Machine>): List<Machine> {
        val added = readable(emptyList()) { manualMachines.load() }
            .filter { name -> machines.none { it.isKnownAs(name) } }
            .map(::manualMachine)
        return if (added.isEmpty()) machines else arrange(machines + added)
    }

    private suspend fun ask(seed: Machine): String? =
        try {
            seedQuery.statusJson(seed)
        } catch (e: CancellationException) {
            throw e
        } catch (e: SeedVpnOff) {
            throw e
        } catch (e: HostKeyChangedException) {
            throw e
        } catch (_: Exception) {
            null
        }

    /** A Machine's published keys take over from any remembered for it, a Seed's first-contact key included. */
    private suspend fun rememberPublishedKeys(machines: List<Machine>) {
        for (machine in machines.filter { it.hostKeys.isNotEmpty() }) {
            try {
                hostKeys.remember(machine.name, machine.hostKeys)
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                // Not remembered this time; Sessions still verify against the published keys.
            }
        }
    }

    companion object {
        /** How many recent Machines the directory keeps: the launcher offers them all, the list shows fewer. */
        const val RECENT_LIMIT: Int = 4

        /** What a [SeedQuery] runs on the Seed. */
        const val STATUS_COMMAND: String = "tailscale status --json"

        /** The Seed's address for route checks; the saved settings supply the Login user for a query. */
        fun seedMachine(seed: String): Machine = Machine(seed, loginUser = "")

        /** A manual Machine named [name]: Login user `alex`, nothing else known until a Seed reports it. */
        private fun manualMachine(name: String): Machine = Machine(address = name, manual = true)

        private fun Machine.isKnownAs(name: String): Boolean =
            name == this.name || name == magicDnsName || name in tailnetAddresses

        /** Online Machines first, then offline ones; each group by name. */
        private fun arrange(machines: List<Machine>): List<Machine> =
            machines.sortedWith(compareByDescending<Machine> { it.online }.thenBy { it.name })
    }
}
