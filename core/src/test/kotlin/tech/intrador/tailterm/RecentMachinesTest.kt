package tech.intrador.tailterm

import java.io.IOException
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Recent Machines, search and the Machine a launcher shortcut names, through the
 * Machine directory. The stores stand in for the phone's files and outlive every directory built
 * on them, as across app restarts.
 */
class RecentMachinesTest {
    private val cache = MemoryCache()
    private val manual = InMemoryManualMachineStore()
    private val recents = InMemoryRecentMachineStore()
    private val options = MemoryOptions()

    private class MemoryCache : MachineCache {
        private var saved = MachineList.EMPTY
        override suspend fun load(): MachineList = saved
        override suspend fun save(list: MachineList) {
            saved = list
        }
    }

    private class MemoryOptions : MachineOptionsStore {
        private val saved = mutableMapOf<String, MachineOptions>()
        override suspend fun read(): Map<String, MachineOptions> = saved.toMap()
        override suspend fun save(machine: String, options: MachineOptions) {
            saved[machine] = options
        }
    }

    /** A directory as the app builds one at startup, over a cached list of [names]. */
    private suspend fun directory(vararg names: String, seedReports: List<String> = emptyList()): MachineDirectory {
        if (names.isNotEmpty()) cache.save(MachineList(names.map { Machine(it) }, ListSource("acorn", 1L)))
        return MachineDirectory(
            seedStore = savedSeeds("acorn"),
            seedQuery = SeedQuery { seedStatus(seedReports) },
            cache = cache,
            machineOptions = options,
            manualMachines = manual,
            recentMachines = recents,
        ).also { it.cachedMachines() }
    }

    /** A Seed answer listing [names] as online Linux Machines, or null for none. */
    private fun seedStatus(names: List<String>): String? = names.takeIf { it.isNotEmpty() }?.joinToString(
        prefix = """{"Self":{"HostName":"acorn","DNSName":"acorn.t.ts.net.","OS":"linux","Online":true,"TailscaleIPs":["100.64.0.1"],"sshHostKeys":["ssh-ed25519 AAAA"]},"Peer":{""",
        postfix = "}}",
    ) { name ->
        """"$name":{"HostName":"$name","DNSName":"$name.t.ts.net.","OS":"linux","Online":true,"TailscaleIPs":["100.64.0.9"],"sshHostKeys":["ssh-ed25519 AAAA"]}"""
    }

    private fun MachineDirectory.recentNames() = listed.value.recent.map { it.name }

    @Test
    fun theMachinesOpenedMostRecentlyComeFirstNewestFirst() = runBlocking {
        val directory = directory("a", "b", "c", "d", "e")

        for (name in listOf("a", "b", "c", "d", "e")) directory.opened(Machine(name))

        assertEquals(listOf("e", "d", "c", "b"), directory.recentNames())
    }

    @Test
    fun reopeningAMachineMovesItToTheFrontWithoutRepeatingIt() = runBlocking {
        val directory = directory("a", "b", "c")

        directory.opened(Machine("a"))
        directory.opened(Machine("b"))
        directory.opened(Machine("a"))

        assertEquals(listOf("a", "b"), directory.recentNames())
    }

    @Test
    fun recentMachinesAreKeptAcrossARestart() = runBlocking {
        val first = directory("a", "b", "c")
        first.opened(Machine("b"))
        first.opened(Machine("c"))

        val restarted = directory()

        assertEquals(listOf("c", "b"), restarted.recentNames())
    }

    @Test
    fun aRecentMachineNoLongerListedIsSkippedAndComesBackWhenListedAgain() = runBlocking {
        val first = directory("a", "b")
        first.opened(Machine("a"))
        first.opened(Machine("b"))

        val restarted = directory("a", seedReports = listOf("c"))
        assertEquals(listOf("a"), restarted.recentNames())

        restarted.discover()
        assertEquals(emptyList<String>(), restarted.recentNames())

        directory("a", "b")
        assertEquals(listOf("b", "a"), directory().recentNames())
    }

    @Test
    fun aRecentMachineIsTheListedOneWithItsCurrentOptions() = runBlocking {
        val directory = directory("a")
        directory.opened(Machine("a"))

        directory.saveOptions(Machine("a"), MachineOptions(loginUserOverride = "root"))

        assertEquals("root", directory.listed.value.recent.single().loginUser)
    }

    @Test
    fun removingAManualMachineDropsItFromTheRecentMachinesForGood() = runBlocking {
        val directory = directory("a")
        val added = checkNotNull(directory.addManual("homelab"))
        directory.opened(added)
        directory.opened(Machine("a"))

        assertTrue(directory.removeManual(added))

        assertEquals(listOf("a"), directory.recentNames())
        directory.addManual("homelab")
        assertEquals(listOf("a"), directory().recentNames())
    }

    @Test
    fun aRemovalThatFailsKeepsTheMachineRecent() = runBlocking {
        val directory = directory("a", seedReports = listOf("homelab"))
        val added = checkNotNull(directory.addManual("homelab"))
        directory.opened(added)
        directory.discover()

        assertFalse(directory.removeManual(added))

        assertEquals(listOf("homelab"), directory.recentNames())
    }

    @Test
    fun aShortcutsMachineNameResolvesToTheListedMachineOrToNothing() = runBlocking {
        val directory = directory("a")
        val added = checkNotNull(directory.addManual("homelab"))

        assertEquals(Machine("a"), directory.named("a"))
        assertEquals(added, directory.named("homelab"))
        assertNull(directory.named("gone"))
        assertNull(directory.named(""))

        directory.removeManual(added)
        assertNull(directory.named("homelab"))
    }

    @Test
    fun aShortcutsMachineResolvesAfterARestartBeforeAnySeedAnswers() = runBlocking {
        directory("a")

        val restarted = MachineDirectory(seedQuery = SeedQuery { null }, cache = cache, recentMachines = recents)

        assertEquals("a", restarted.named("a")?.name)
    }

    @Test
    fun searchMatchesPartOfTheNameIgnoringCaseAndAccents() = runBlocking {
        val directory = directory("Pátio-Mac", "macbook", "acorn", "joão-pc")
        val list = directory.listed.value

        assertEquals(listOf("Pátio-Mac", "macbook"), list.matching("MAC").map { it.name })
        assertEquals(listOf("Pátio-Mac"), list.matching("patio").map { it.name })
        assertEquals(listOf("joão-pc"), list.matching("JOAO").map { it.name })
        assertEquals(listOf("macbook"), list.matching("  mácb ").map { it.name })
        assertEquals(emptyList<Machine>(), list.matching("nada"))
        assertEquals(list.machines, list.matching(" "))
    }

    @Test
    fun aRecentMachinesStoreThatCannotBeReadLeavesTheListWithoutRecents() = runBlocking {
        cache.save(MachineList(listOf(Machine("a"), Machine("b")), ListSource("acorn", 1L)))
        val unreadable = object : RecentMachineStore {
            override suspend fun load(): List<String> = throw IOException("unreadable")
            override suspend fun save(machines: List<String>) = throw IOException("unwritable")
        }
        val directory = MachineDirectory(seedQuery = SeedQuery { null }, cache = cache, recentMachines = unreadable)

        assertEquals(listOf("a", "b"), directory.cachedMachines().map { it.name })
        assertEquals(emptyList<Machine>(), directory.listed.value.recent)
        assertEquals(listOf("a", "b"), directory.listed.value.machines.map { it.name })
    }

    @Test
    fun openingAMachineAlreadyRemovedRecordsNothing() = runBlocking {
        val directory = directory("a")
        val added = checkNotNull(directory.addManual("homelab"))
        assertTrue(directory.removeManual(added))

        // A recording that lands after the removal, as when the two race.
        directory.opened(added)
        directory.addManual("homelab")

        assertEquals(emptyList<String>(), directory.recentNames())
    }
}
