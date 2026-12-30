package tech.intrador.tailterm

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Test

class MachineCacheTest {
    @Test
    fun successfulRefreshReplacesCacheAndReloadPreservesEveryField() = runBlocking {
        val status = checkNotNull(javaClass.getResource("/tailscale-status.json")).readText()
        val cache = MemoryCache().apply { save(listOf(Machine("obsolete"))) }
        val directory = MachineDirectory(seedStore = savedSeeds("acorn"), seedQuery = SeedQuery { status }, cache = cache)

        val refreshed = directory.discover() as Discovery.Found
        val restarted = MachineDirectory(seedStore = savedSeeds("acorn", "pine", "elm"), seedQuery = SeedQuery { null }, cache = cache)

        assertEquals(refreshed.machines, restarted.cachedMachines())
        assertEquals(false, restarted.cachedMachines().any { it.address == "obsolete" })
    }

    @Test
    fun cachedManualMachinePreservesNonDefaultFields() = runBlocking {
        val machine = Machine(
            address = "100.64.0.8", loginUser = "tester", name = "mac",
            os = MachineOs.MACOS, magicDnsName = "mac.example.ts.net",
            tailnetAddresses = listOf("100.64.0.8", "fd7a::8"), online = false,
            hostKeys = listOf("ssh-ed25519 dGVzdA=="), manual = true,
        )
        val cache = MemoryCache().apply { save(listOf(machine)) }
        assertEquals(listOf(machine), MachineDirectory(seedStore = savedSeeds("acorn", "pine", "elm"), seedQuery = SeedQuery { null }, cache = cache).cachedMachines())
    }
    @Test
    fun failedDiscoveryReturnsCachedMachines() = runBlocking {
        val machine = Machine("offline", online = false)
        val cache = MemoryCache().apply { save(listOf(machine)) }
        val directory = MachineDirectory(seedStore = savedSeeds("acorn", "pine", "elm"), seedQuery = SeedQuery { null }, cache = cache)

        assertEquals(Discovery.Failed(listOf("acorn", "pine", "elm"), listOf(machine)), directory.discover())
    }

    @Test
    fun vpnOffDiscoveryReturnsCachedMachinesWithoutOverwritingThem() = runBlocking {
        val cached = listOf(Machine("100.64.0.8"), Machine("100.64.0.9", online = false))
        val cache = MemoryCache().apply { save(cached) }
        val directory = MachineDirectory(seedStore = savedSeeds("acorn", "pine", "elm"), seedQuery = SeedQuery { throw SeedVpnOff() }, cache = cache)

        assertEquals(Discovery.VpnOff(listOf("acorn", "pine", "elm"), cached), directory.discover())
        assertEquals(cached, directory.cachedMachines())
    }

    private class MemoryCache : MachineCache {
        private var payload = "[]"
        private var source: ListSource? = null
        override suspend fun load() = MachineList(MachineCacheJson.decode(payload), source)
        override suspend fun save(list: MachineList) {
            payload = MachineCacheJson.encode(list.machines)
            source = list.source
        }
        fun save(machines: List<Machine>) { payload = MachineCacheJson.encode(machines) }
    }
}
