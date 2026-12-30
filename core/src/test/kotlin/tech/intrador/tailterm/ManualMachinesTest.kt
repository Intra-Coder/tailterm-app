package tech.intrador.tailterm

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Manually added Machines through the Machine directory. The stores stand in for the
 * phone's files and outlive every directory built on them, as across app restarts.
 */
class ManualMachinesTest {
    private val status: String =
        checkNotNull(javaClass.getResource("/tailscale-status.json")) { "fixture missing" }.readText()

    private val manual = InMemoryManualMachineStore()
    private val hostKeys = InMemoryHostKeyStore()
    private val options = InMemoryOptions()
    private val cache = InMemoryCache()

    private class InMemoryCache : MachineCache {
        private var saved = MachineList.EMPTY

        override suspend fun load(): MachineList = saved

        override suspend fun save(list: MachineList) {
            saved = list
        }
    }

    private class InMemoryOptions : MachineOptionsStore {
        private val saved = mutableMapOf<String, MachineOptions>()

        override suspend fun read(): Map<String, MachineOptions> = saved.toMap()

        override suspend fun save(machine: String, options: MachineOptions) {
            saved[machine] = options
        }
    }

    /** A directory as the app builds one at startup; [answer] is what every Seed replies, null for none. */
    private suspend fun directory(answer: String? = status) = MachineDirectory(
        seedStore = savedSeeds("acorn", "pine", "elm"),
        seedQuery = SeedQuery { answer },
        cache = cache,
        machineOptions = options,
        hostKeys = hostKeys,
        manualMachines = manual,
    )

    private fun List<Machine>.named(name: String): List<Machine> = filter { it.name == name }

    @Test
    fun aMachineAddedByTailnetNameIsListedAsManualWithTheDefaultLoginUser() = runBlocking {
        val added = directory().addManual("  homelab ")

        assertEquals("homelab", added?.name)
        val listed = (directory().discover() as Discovery.Found).machines.named("homelab").single()
        assertTrue(listed.manual)
        assertEquals("homelab", listed.address)
        assertEquals("alex", listed.loginUser)
        assertEquals(emptyList<String>(), listed.hostKeys)
    }

    @Test
    fun aMachineAddedByTailnetAddressSurvivesARestartEvenWhenNoSeedAnswers() = runBlocking {
        directory().addManual("100.100.1.2")

        val restarted = directory(answer = null)
        val failed = restarted.discover() as Discovery.Failed

        val listed = failed.machines.single()
        assertEquals("100.100.1.2", listed.address)
        assertTrue(listed.manual)
        assertEquals(listOf(listed), restarted.cachedMachines())
    }

    @Test
    fun onlyTailnetNamesAndAddressesCanBeAdded() = runBlocking {
        for (entry in listOf("", "  ", "two words", "example.com", "192.168.0.1", "198.51.100.3", "100.64.0.256", "user@host", "100", "-bad")) {
            assertNull("accepted \"$entry\"", directory().addManual(entry))
        }
        assertEquals("box.example.ts.net", directory().addManual("Box.example.ts.net.")?.name)
        assertEquals("100.64.0.1", directory().addManual("100.64.0.1")?.name)
        assertEquals(listOf("box.example.ts.net", "100.64.0.1"), manual.load())
    }

    @Test
    fun addingTheSameMachineTwiceKeepsOneEntry() = runBlocking {
        directory().addManual("homelab")
        directory().addManual("HOMELAB")

        assertEquals(1, (directory().discover() as Discovery.Found).machines.named("homelab").size)
    }

    @Test
    fun aManualMachineASeedReportsIsListedOnceWithTheSeedsDataAndKeys() = runBlocking {
        directory().addManual("pine")
        directory().addManual("100.65.0.11")
        directory().addManual("spruce.example.ts.net")

        val machines = (directory().discover() as Discovery.Found).machines

        for (name in listOf("pine", "cedar", "spruce")) {
            val entry = machines.named(name).single()
            assertFalse(entry.manual)
            assertEquals(3, entry.hostKeys.size)
        }
        assertTrue(machines.none { it.manual })
        assertEquals(6, machines.size)
    }

    @Test
    fun reconnectingAManualMachineAddedByTailnetAddressUsesTheEntryASeedNowReports() = runBlocking {
        // The Session holds the manual Machine as it was opened, before any Seed reported it.
        val opened = checkNotNull(directory(answer = null).addManual("100.65.0.11"))
        directory().discover()

        val current = directory().current(opened)

        assertEquals("cedar", current.name)
        assertEquals("macuser", current.loginUser)
        assertEquals(3, current.hostKeys.size)
        assertFalse(current.manual)
    }

    @Test
    fun reconnectingAManualMachineAddedByFullMagicDnsNameUsesTheEntryASeedNowReports() = runBlocking {
        val opened = checkNotNull(directory(answer = null).addManual("willow.example.ts.net"))
        directory().discover()

        val current = directory().current(opened)

        assertEquals("willow", current.name)
        assertEquals("macuser", current.loginUser)
        assertEquals(3, current.hostKeys.size)
        assertFalse(current.manual)
    }

    @Test
    fun aManualMachineUsesAlexUnlessASeedReportsItAsMacOs() = runBlocking {
        directory().addManual("cedar")
        directory().addManual("homelab")

        val machines = (directory().discover() as Discovery.Found).machines

        assertEquals("macuser", machines.named("cedar").single().loginUser)
        assertEquals("alex", machines.named("homelab").single().loginUser)
        assertEquals("macuser", directory(answer = null).cachedMachines().named("cedar").single().loginUser)
    }

    @Test
    fun removingAManualMachineForgetsItsHostKeyAndOptions() = runBlocking {
        val added = checkNotNull(directory().addManual("homelab"))
        hostKeys.remember("homelab", listOf("ssh-ed25519 AAAAkey"))
        directory().saveOptions(added, MachineOptions("root", autoTmux = true))
        val listed = (directory().discover() as Discovery.Found).machines.named("homelab").single()

        assertTrue(directory().removeManual(listed))

        assertTrue((directory().discover() as Discovery.Found).machines.named("homelab").isEmpty())
        assertEquals(emptyList<String>(), hostKeys.remembered("homelab"))
        assertEquals(MachineOptions(), directory().optionsFor(added))
        val readded = checkNotNull(directory().addManual("homelab"))
        assertEquals("alex", (directory().discover() as Discovery.Found).machines.named(readded.name).single().loginUser)
    }

    @Test
    fun removingAManualMachineNamedLikeASeedKeepsTheSeedsRememberedKey() = runBlocking {
        val seedKey = listOf("ssh-ed25519 AAAAseed")
        val seeds = MachineDirectory(
            seeds = listOf("homelab"),
            seedQuery = SeedQuery { null },
            machineOptions = options,
            hostKeys = hostKeys,
            manualMachines = manual,
        )
        hostKeys.remember("homelab", seedKey)
        hostKeys.remember("other", listOf("ssh-ed25519 AAAAother"))
        val added = checkNotNull(seeds.addManual("homelab"))
        val other = checkNotNull(seeds.addManual("other"))
        seeds.saveOptions(other, MachineOptions("root", autoTmux = true))

        assertTrue(seeds.removeManual(seeds.machines().named(added.name).single()))
        assertTrue(seeds.removeManual(seeds.machines().named(other.name).single()))

        assertEquals(seedKey, hostKeys.remembered("homelab"))
        assertEquals(emptyList<String>(), hostKeys.remembered("other"))
        assertEquals(MachineOptions(), seeds.optionsFor(other))
        assertTrue(seeds.machines().isEmpty())
    }

    @Test
    fun aMachineReportedByASeedCannotBeRemoved() = runBlocking {
        directory().addManual("pine")
        val pine = (directory().discover() as Discovery.Found).machines.named("pine").single()
        val published = hostKeys.remembered("pine")

        assertFalse(directory().removeManual(pine))
        assertFalse(directory().removeManual(pine.copy(manual = true)))

        assertEquals(published, hostKeys.remembered("pine"))
        assertEquals(1, (directory().discover() as Discovery.Found).machines.named("pine").size)
    }

    @Test
    fun theCurrentListReflectsAddsAndRemovalsWithoutAskingTheSeedsAgain() = runBlocking {
        var asked = 0
        val directory = MachineDirectory(
            seedStore = savedSeeds("acorn"),
            seedQuery = SeedQuery { asked++; status },
            hostKeys = hostKeys,
            manualMachines = manual,
        )
        directory.discover()

        val added = checkNotNull(directory.addManual("homelab"))
        assertEquals(7, directory.machines().size)
        assertTrue(directory.machines().named("homelab").single().manual)

        directory.removeManual(directory.machines().named(added.name).single())
        assertEquals(6, directory.machines().size)
        assertEquals(1, asked)
    }
}
