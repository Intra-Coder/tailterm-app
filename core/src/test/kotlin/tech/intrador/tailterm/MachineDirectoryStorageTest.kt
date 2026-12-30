package tech.intrador.tailterm

import java.io.IOException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.joinAll
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.yield
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import tech.intrador.tailterm.files.EditorDraft
import tech.intrador.tailterm.files.EditorDraftStore
import tech.intrador.tailterm.files.FileVersion
import tech.intrador.tailterm.files.InMemoryEditorDraftStore
import tech.intrador.tailterm.files.LineBreak
import tech.intrador.tailterm.files.TextFormat

/**
 * A store file the phone cannot read, as DataStore reports it: every read throws [IOException],
 * a corrupted file included. The Machine list degrades instead of failing.
 */
class MachineDirectoryStorageTest {
    private val status: String =
        checkNotNull(javaClass.getResource("/tailscale-status.json")) { "fixture missing" }.readText()

    private val unreadableManualMachines = object : ManualMachineStore {
        override suspend fun load(): List<String> = throw IOException("unreadable")
        override suspend fun save(machines: List<String>) = throw AssertionError("must not overwrite what it cannot read")
    }

    private val unreadableOptions = object : MachineOptionsStore {
        override suspend fun read(): Map<String, MachineOptions> = throw IOException("unreadable")
        override suspend fun save(machine: String, options: MachineOptions) = throw IOException("unwritable")
    }

    private val unreadableSeeds = object : SeedStore {
        override suspend fun load(): List<String> = throw IOException("unreadable")
        override suspend fun save(seeds: List<String>) = throw IOException("unwritable")
    }

    @Test
    fun unreadableManualMachinesStillListWhatTheSeedReports() = runBlocking {
        val directory = MachineDirectory(seedStore = savedSeeds("acorn"), seedQuery = SeedQuery { status }, manualMachines = unreadableManualMachines)

        val found = directory.discover() as Discovery.Found

        assertTrue(found.machines.any { it.name == "spruce" })
    }

    @Test
    fun unreadableOptionsStillListMachinesWithTheirDefaultLoginUser() = runBlocking {
        val directory = MachineDirectory(seedStore = savedSeeds("acorn"), seedQuery = SeedQuery { status }, machineOptions = unreadableOptions)

        val found = directory.discover() as Discovery.Found

        assertEquals("alex", found.machines.single { it.name == "spruce" }.loginUser)
    }

    @Test
    fun unreadableOptionsRequireAnAccountForListedMachinesAndOldSessions() = runBlocking {
        var readsFail = false
        val options = object : MachineOptionsStore by unreadableOptions {
            override suspend fun read(): Map<String, MachineOptions> =
                if (readsFail) unreadableOptions.read() else emptyMap()
        }
        val manualMachines = InMemoryManualMachineStore()
        val directory = MachineDirectory(
            seedStore = savedSeeds(),
            seedQuery = SeedQuery { error("Unexpected Seed query") },
            machineOptions = options,
            manualMachines = manualMachines,
            loginDefaults = { MachineLoginDefaults(sharedUser = "tester") },
        )
        val listed = checkNotNull(directory.addManual("homelab"))
        val oldSession = checkNotNull(directory.addManual("spruce"))
        manualMachines.save(listOf(listed.name))

        assertEquals("tester", directory.current(listed).loginUser)
        assertEquals("tester", directory.current(oldSession).loginUser)

        readsFail = true

        assertEquals(
            mapOf("list" to "", "listed Machine" to "", "old Session" to ""),
            mapOf(
                "list" to directory.machines().single().loginUser,
                "listed Machine" to directory.current(listed).loginUser,
                "old Session" to directory.current(oldSession).loginUser,
            ),
        )

        readsFail = false

        assertEquals("tester", directory.current(listed).loginUser)
        assertEquals("tester", directory.current(oldSession).loginUser)
    }

    @Test
    fun anUnreadableSeedListReportsItsOwnFailureAndAsksNobody() = runBlocking {
        var readsFail = true
        val saved = savedSeeds("acorn", loginUser = "tester")
        val recovering = object : SeedStore by saved {
            override suspend fun targets(): List<Machine> =
                if (readsFail) unreadableSeeds.targets() else saved.targets()
        }
        val queried = mutableListOf<String>()
        val directory = MachineDirectory(seedStore = recovering, seedQuery = SeedQuery { seed ->
            queried += seed.name
            status
        })
        val manual = checkNotNull(directory.addManual("homelab"))

        val discovery = directory.discover { error("Started a query") }

        assertEquals(Discovery.SeedsUnreadable(listOf(manual)), discovery)
        assertTrue(queried.isEmpty())

        readsFail = false
        assertEquals("acorn", (directory.discover() as Discovery.Found).seed)
        assertEquals(listOf("acorn"), queried)
    }

    @Test
    fun addingToUnreadableManualMachinesStillReportsTheFailure() {
        val directory = MachineDirectory(seedQuery = SeedQuery { status }, manualMachines = unreadableManualMachines)

        val failure = runCatching { runBlocking { directory.addManual("new-box") } }.exceptionOrNull()

        assertTrue("Expected IOException but got $failure", failure is IOException)
    }

    @Test
    fun aRemovalThatCannotForgetTheHostKeyCanBeTriedAgain() = runBlocking {
        val remembered = InMemoryHostKeyStore()
        var writable = false
        val hostKeys = object : HostKeyStore by remembered {
            override suspend fun remember(machine: String, keys: List<String>) {
                if (!writable) throw IOException("unwritable")
                remembered.remember(machine, keys)
            }
        }
        val directory = MachineDirectory(seedStore = savedSeeds("acorn"), seedQuery = SeedQuery { status }, hostKeys = hostKeys)
        val machine = checkNotNull(directory.addManual("new-box"))
        remembered.remember("new-box", listOf("ssh-ed25519 AAAA"))
        assertTrue(runCatching { directory.removeManual(machine) }.exceptionOrNull() is IOException)

        writable = true

        assertTrue(directory.removeManual(machine))
        assertEquals(emptyList<String>(), remembered.remembered("new-box"))
    }

    @Test
    fun aRemovalThatCannotReadTheSeedsChangesNothing() = runBlocking {
        val manualMachines = InMemoryManualMachineStore()
        val hostKeys = InMemoryHostKeyStore()
        val directory = MachineDirectory(
            seedStore = unreadableSeeds,
            seedQuery = SeedQuery { status },
            hostKeys = hostKeys,
            manualMachines = manualMachines,
        )
        val machine = checkNotNull(directory.addManual("new-box"))
        hostKeys.remember("new-box", listOf("ssh-ed25519 AAAA"))

        val failure = runCatching { directory.removeManual(machine) }.exceptionOrNull()

        assertTrue("Expected IOException but got $failure", failure is IOException)
        // Still there with its key, so the owner can try again and the key is then forgotten.
        assertEquals(listOf("new-box"), manualMachines.load())
        assertEquals(listOf("ssh-ed25519 AAAA"), hostKeys.remembered("new-box"))
    }

    @Test
    fun aRemovalCancelledWhileErasingDraftsStillForgetsTheMachine() = assertCancelledRemovalFinishes { gate ->
        copy(drafts = object : EditorDraftStore by drafts {
            override suspend fun removeAll(machine: String) {
                gate.pass()
                drafts.removeAll(machine)
            }
        })
    }

    @Test
    fun aRemovalCancelledWhileForgettingTheHostKeyStillForgetsTheMachine() = assertCancelledRemovalFinishes { gate ->
        copy(hostKeys = object : HostKeyStore by hostKeys {
            override suspend fun remember(machine: String, keys: List<String>) {
                if (keys.isEmpty()) gate.pass()
                hostKeys.remember(machine, keys)
            }
        })
    }

    @Test
    fun aRemovalCancelledWhileTheNameIsErasedStillPublishesTheListWithoutIt() = assertCancelledRemovalFinishes { gate ->
        copy(manualMachines = object : ManualMachineStore by manualMachines {
            override suspend fun save(machines: List<String>) {
                if (machines.isEmpty()) gate.pass()
                manualMachines.save(machines)
            }
        })
    }

    @Test
    fun aRemovalCancelledBeforeItsTurnChangesNothing() = runBlocking {
        val stores = Stores()
        val gate = Gate()
        val directory = stores.copy(options = object : MachineOptionsStore by stores.options {
            override suspend fun save(machine: String, options: MachineOptions) {
                gate.pass()
                stores.options.save(machine, options)
            }
        }).directory()
        val machine = stores.remember(directory)

        val saving = launch { directory.saveOptions(machine, MachineOptions(autoTmux = true)) }
        gate.reached.await()
        val removing = launch { directory.removeManual(machine) }
        repeat(5) { yield() }
        removing.cancelAndJoin()
        gate.open.complete(Unit)
        saving.join()

        assertEquals(listOf("new-box"), stores.manualMachines.load())
        assertEquals(listOf("ssh-ed25519 AAAA"), stores.hostKeys.remembered("new-box"))
        assertTrue(directory.listed.value.machines.any { it.name == "new-box" })
    }

    @Test
    fun aCancelledRemovalThatAlsoFailsCanBeTriedAgain() = runBlocking {
        val stores = Stores()
        val gate = Gate()
        var writable = false
        val directory = stores.copy(hostKeys = object : HostKeyStore by stores.hostKeys {
            override suspend fun remember(machine: String, keys: List<String>) {
                if (!writable) {
                    gate.pass()
                    throw IOException("unwritable")
                }
                stores.hostKeys.remember(machine, keys)
            }
        }).directory()
        val machine = stores.remember(directory)

        val removing = async { runCatching { directory.removeManual(machine) } }
        gate.reached.await()
        removing.cancel()
        gate.open.complete(Unit)
        joinAll(removing)

        assertEquals(listOf("new-box"), stores.manualMachines.load())
        writable = true
        assertTrue(directory.removeManual(machine))
        assertEquals(emptyList<String>(), stores.hostKeys.remembered("new-box"))
    }

    /** Cancels a removal held inside the store [gated] replaces, then expects everything of the Machine gone. */
    private fun assertCancelledRemovalFinishes(gated: Stores.(Gate) -> Stores) = runBlocking {
        val stores = Stores()
        val gate = Gate()
        val directory = stores.gated(gate).directory()
        val machine = stores.remember(directory)

        val removing = launch { directory.removeManual(machine) }
        gate.reached.await()
        removing.cancel()
        gate.open.complete(Unit)
        removing.join()

        assertEquals(emptyList<String>(), stores.hostKeys.remembered("new-box"))
        assertEquals(emptyList<String>(), stores.manualMachines.load())
        assertEquals(null, stores.drafts.load("new-box", "/notes.md"))
        assertEquals(null, stores.options.read()["new-box"]?.loginUserOverride)
        assertEquals(emptyList<String>(), stores.recentMachines.load())
        assertFalse(directory.listed.value.machines.any { it.name == "new-box" })
    }

    /** Every store a removal writes to; a test replaces one to hold or fail its write. */
    private data class Stores(
        val hostKeys: HostKeyStore = InMemoryHostKeyStore(),
        val manualMachines: ManualMachineStore = InMemoryManualMachineStore(),
        val recentMachines: RecentMachineStore = InMemoryRecentMachineStore(),
        val drafts: EditorDraftStore = InMemoryEditorDraftStore(),
        val options: MachineOptionsStore = MemoryOptions(),
    ) {
        fun directory() = MachineDirectory(
            seeds = emptyList(),
            seedQuery = SeedQuery { null },
            machineOptions = options,
            hostKeys = hostKeys,
            manualMachines = manualMachines,
            recentMachines = recentMachines,
            drafts = drafts,
        )

        /** Adds `new-box` with a key, a Login user, a draft and a recent opening, all of which a removal forgets. */
        suspend fun remember(directory: MachineDirectory): Machine {
            val machine = checkNotNull(directory.addManual("new-box"))
            hostKeys.remember("new-box", listOf("ssh-ed25519 AAAA"))
            options.save("new-box", MachineOptions(loginUserOverride = "root"))
            drafts.save("new-box", "/notes.md", EditorDraft("text", FileVersion(4, null, "0"), TextFormat(LineBreak.LF, true)))
            directory.opened(machine)
            return machine
        }
    }

    private class MemoryOptions : MachineOptionsStore {
        private val stored = mutableMapOf<String, MachineOptions>()
        override suspend fun read(): Map<String, MachineOptions> = stored.toMap()
        override suspend fun save(machine: String, options: MachineOptions) {
            stored[machine] = options
        }
    }

    /** Holds a store call until [open]; [reached] tells the test the call is there. */
    private class Gate {
        val reached = CompletableDeferred<Unit>()
        val open = CompletableDeferred<Unit>()

        suspend fun pass() {
            reached.complete(Unit)
            open.await()
        }
    }
}
