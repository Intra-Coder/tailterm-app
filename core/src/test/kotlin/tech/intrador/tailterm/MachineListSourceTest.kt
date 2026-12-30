package tech.intrador.tailterm

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.async
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.yield
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The Machine list as the directory publishes it: its rows and their source — the
 * Seed that last answered and when — as one value. The cache stands in for the phone's file and
 * outlives every directory built on it, as across app restarts. Gates hold a store or a Seed
 * mid-call so concurrent changes interleave the same way on every run.
 */
class MachineListSourceTest {
    private val status: String =
        checkNotNull(javaClass.getResource("/tailscale-status.json")) { "fixture missing" }.readText()

    private val cache = MemoryCache()

    @Test
    fun aSeedAnswerIsPublishedWithItsSeedAndTheMomentItAnswered() = runBlocking {
        val directory = MachineDirectory(
            seeds = listOf("pine", "acorn"),
            seedQuery = SeedQuery { if (it.name == "acorn") status else null },
            cache = cache,
            clock = { 1_000L },
        )

        val found = directory.discover() as Discovery.Found

        assertEquals(MachineList(found.machines, ListSource("acorn", 1_000L)), directory.listed.value)
        assertEquals(directory.listed.value, cache.load().copy(machines = found.machines))
    }

    @Test
    fun theAnswerTimeIsTakenBeforeItsHostKeysAreRemembered() = runBlocking {
        var now = 1_000L
        val slowKeys = object : HostKeyStore {
            private val keys = InMemoryHostKeyStore()
            override suspend fun remembered(machine: String) = keys.remembered(machine)
            override suspend fun remember(machine: String, keys: List<String>) {
                now += 60_000L
                this.keys.remember(machine, keys)
            }
        }
        val directory = MachineDirectory(seedStore = savedSeeds("acorn"), seedQuery = SeedQuery { status }, cache = cache, hostKeys = slowKeys, clock = { now })

        directory.discover()

        assertTrue(now > 1_000L)
        assertEquals(ListSource("acorn", 1_000L), directory.listed.value.source)
    }

    @Test
    fun theSourceOutlivesARestartWhenNoSeedAnswers() = runBlocking {
        val answered = MachineDirectory(seedStore = savedSeeds("acorn"), seedQuery = SeedQuery { status }, cache = cache, clock = { 1_000L }).discover()
        val restarted = MachineDirectory(seedStore = savedSeeds("acorn"), seedQuery = SeedQuery { null }, cache = cache, clock = { 9_000L })

        restarted.cachedMachines()
        assertEquals(MachineList((answered as Discovery.Found).machines, ListSource("acorn", 1_000L)), restarted.listed.value)
        restarted.discover()
        assertEquals(MachineList(answered.machines, ListSource("acorn", 1_000L)), restarted.listed.value)
    }

    @Test
    fun aFailedOrVpnOffDiscoveryKeepsTheLastAnswer() = runBlocking {
        var answer: () -> String? = { status }
        var now = 1_000L
        val directory = MachineDirectory(seedStore = savedSeeds("acorn"), seedQuery = SeedQuery { answer() }, cache = cache, clock = { now })
        val answered = (directory.discover() as Discovery.Found).machines

        now = 5_000L
        answer = { throw SeedVpnOff() }
        directory.discover()
        assertEquals(MachineList(answered, ListSource("acorn", 1_000L)), directory.listed.value)

        answer = { null }
        directory.discover()
        assertEquals(MachineList(answered, ListSource("acorn", 1_000L)), directory.listed.value)
    }

    @Test
    fun cachedRowsWithoutASourceStayListedWithoutOneWhenNoSeedAnswers() = runBlocking {
        val rows = listOf(Machine("100.64.0.8", name = "old"), Machine("100.64.0.9", name = "older", online = false))
        cache.save(MachineList(rows))

        val vpnOff = MachineDirectory(seedStore = savedSeeds("acorn"), seedQuery = SeedQuery { throw SeedVpnOff() }, cache = cache).discover()
        val failed = MachineDirectory(seedStore = savedSeeds("acorn"), seedQuery = SeedQuery { null }, cache = cache)

        assertEquals(rows, (vpnOff as Discovery.VpnOff).machines)
        assertEquals(rows, (failed.discover() as Discovery.Failed).machines)
        assertEquals(MachineList(rows), failed.listed.value)
        assertEquals(MachineList(rows), cache.load())
    }

    @Test
    fun aListNoSeedEverAnsweredHasNoSource() = runBlocking {
        val directory = MachineDirectory(seedStore = savedSeeds("acorn"), seedQuery = SeedQuery { null }, cache = cache)

        directory.discover()

        assertNull(directory.listed.value.source)
    }

    @Test
    fun aCacheReadThatEndsAfterASeedAnsweredDoesNotReplaceTheAnswer() = runBlocking {
        cache.save(MachineList(listOf(Machine("100.64.0.8", name = "stale")), ListSource("pine", 1L)))
        val gate = CompletableDeferred<Unit>()
        cache.gate = gate
        val directory = MachineDirectory(seedStore = savedSeeds("acorn"), seedQuery = SeedQuery { status }, cache = cache, clock = { 2_000L })

        val startup = launch { directory.cachedMachines() }
        cache.reading.await()
        val discovery = async { directory.discover() }
        repeat(5) { yield() }
        gate.complete(Unit)
        startup.join()
        val found = discovery.await() as Discovery.Found

        assertEquals(MachineList(found.machines, ListSource("acorn", 2_000L)), directory.listed.value)
        assertFalse(directory.listed.value.machines.any { it.name == "stale" })
    }

    @Test
    fun aMachineAddedWhileADiscoveryPublishesStaysListed() = runBlocking {
        val manual = GatedManualMachines()
        val directory = MachineDirectory(seedStore = savedSeeds("acorn"), seedQuery = SeedQuery { status }, cache = cache, manualMachines = manual, clock = { 3_000L })

        val gate = CompletableDeferred<Unit>()
        manual.gate = gate
        val adding = async { directory.addManual("homelab") }
        manual.saving.await()
        val discovery = async { directory.discover() }
        repeat(5) { yield() }
        gate.complete(Unit)
        adding.await()
        val afterAdd = directory.listed.value
        val found = discovery.await() as Discovery.Found

        assertTrue(afterAdd.machines.any { it.name == "homelab" && it.manual })
        assertTrue(found.machines.any { it.name == "homelab" && it.manual })
        assertTrue(directory.listed.value.machines.any { it.name == "homelab" && it.manual })
        assertEquals(ListSource("acorn", 3_000L), directory.listed.value.source)
    }

    @Test
    fun aMachineRemovedWhileADiscoveryPublishesStaysRemoved() = runBlocking {
        val manual = GatedManualMachines()
        val directory = MachineDirectory(seedStore = savedSeeds("acorn"), seedQuery = SeedQuery { status }, cache = cache, manualMachines = manual, clock = { 3_000L })
        val added = checkNotNull(directory.addManual("homelab"))

        val gate = CompletableDeferred<Unit>()
        manual.gate = gate
        val removing = async { directory.removeManual(added) }
        manual.saving.await()
        val discovery = async { directory.discover() }
        repeat(5) { yield() }
        gate.complete(Unit)
        assertTrue(removing.await())
        val found = discovery.await() as Discovery.Found

        assertFalse(found.machines.any { it.name == "homelab" })
        assertFalse(directory.listed.value.machines.any { it.name == "homelab" })
    }

    @Test
    fun noSeedsKeepsTheCachedSourceManualMachinesAndRecents() = runBlocking {
        val cached = Machine("100.64.0.8", name = "cedar")
        val source = ListSource("acorn", 1_000L)
        cache.save(MachineList(listOf(cached), source))
        val directory = MachineDirectory(seedQuery = SeedQuery { error("Queried a Seed") }, cache = cache)
        val manual = checkNotNull(directory.addManual("homelab"))
        directory.opened(manual)

        val expected = listOf(cached, manual)
        assertEquals(Discovery.NoSeeds(expected), directory.discover { error("Started a query") })
        assertEquals(MachineList(expected, source, listOf(manual)), directory.listed.value)
    }

    /** A cache whose next load, once [gate] is set, returns what it held when the load began, after the gate opens. */
    private class MemoryCache : MachineCache {
        private var saved = MachineList.EMPTY
        var gate: CompletableDeferred<Unit>? = null
        val reading = CompletableDeferred<Unit>()

        override suspend fun load(): MachineList {
            val snapshot = saved
            gate?.let {
                gate = null
                reading.complete(Unit)
                it.await()
            }
            return snapshot
        }

        override suspend fun save(list: MachineList) {
            saved = list
        }
    }

    /** Manual Machines whose next save, once [gate] is set, waits for the gate after reading the names to keep. */
    private class GatedManualMachines : ManualMachineStore {
        private var names = emptyList<String>()
        var gate: CompletableDeferred<Unit>? = null
        val saving = CompletableDeferred<Unit>()

        override suspend fun load(): List<String> = names

        override suspend fun save(machines: List<String>) {
            gate?.let {
                gate = null
                saving.complete(Unit)
                it.await()
            }
            names = machines
        }
    }
}
