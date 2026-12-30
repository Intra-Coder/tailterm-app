package tech.intrador.tailterm

import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Fed with `tailscale status --json` captured on acorn and sanitised. */
class MachineDirectoryTest {
    private val status: String =
        checkNotNull(javaClass.getResource("/tailscale-status.json")) { "fixture missing" }.readText()

    /** Answers each Seed by name from [answers]; a Seed without an answer fails like an unreachable one. */
    private class FakeSeeds(
        private val answers: Map<String, String?>,
    ) : SeedQuery {
        val asked = mutableListOf<Machine>()

        override suspend fun statusJson(seed: Machine): String? {
            asked += seed
            return answers[seed.name]
        }
    }

    private fun discover(answers: Map<String, String?>): Pair<Discovery, FakeSeeds> = runBlocking {
        val seeds = FakeSeeds(answers)
        MachineDirectory(seedStore = savedSeeds("acorn", "pine", "elm", loginUser = "alex"), seedQuery = seeds).discover() to seeds
    }

    private fun found(): Discovery.Found {
        val (discovery, _) = discover(mapOf("acorn" to status))
        assertTrue("Expected Found but got $discovery", discovery is Discovery.Found)
        return discovery as Discovery.Found
    }

    private fun Discovery.Found.machine(name: String): Machine =
        machines.singleOrNull { it.name == name } ?: throw AssertionError("$name not in ${machines.map { it.name }}")

    @Test
    fun savingAndClearingOptionsChangesTheNextDiscoveryOnLinuxAndMac() = runBlocking {
        val store = FakeMachineOptionsStore()
        suspend fun directory() = MachineDirectory(seedStore = savedSeeds("acorn"), seedQuery = SeedQuery { status }, machineOptions = store)
        val initial = directory().discover() as Discovery.Found
        val linux = initial.machine("spruce")
        val mac = initial.machine("cedar")
        assertEquals("alex", linux.loginUser)
        assertEquals("macuser", mac.loginUser)

        directory().saveOptions(linux, MachineOptions("operator", autoTmux = true))
        directory().saveOptions(mac, MachineOptions("localadmin"))

        val refreshed = directory().discover() as Discovery.Found
        assertEquals("operator", refreshed.machine(linux.name).loginUser)
        assertTrue(refreshed.machine(linux.name).autoTmux)
        assertEquals("localadmin", refreshed.machine(mac.name).loginUser)
        assertEquals("alex", refreshed.machine("pine").loginUser)

        directory().saveOptions(linux, MachineOptions("   ", autoTmux = true))
        directory().saveOptions(mac, MachineOptions(""))

        val cleared = directory().discover() as Discovery.Found
        assertEquals("alex", cleared.machine(linux.name).loginUser)
        assertTrue(cleared.machine(linux.name).autoTmux)
        assertEquals("macuser", cleared.machine(mac.name).loginUser)
        assertFalse(cleared.machine(mac.name).autoTmux)
    }

    @Test
    fun aMachineIsResolvedAgainWithItsCurrentOptionsAndPublishedKeys() = runBlocking {
        var answer = status
        val directory = MachineDirectory(seedStore = savedSeeds("acorn"), seedQuery = SeedQuery { answer }, machineOptions = FakeMachineOptionsStore())
        val opened = (directory.discover() as Discovery.Found).machine("spruce")

        directory.saveOptions(opened, MachineOptions("operator", autoTmux = true))
        val newKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIReinstalledKeyReinstalledKeyReinstalledKe"
        answer = withHostKeys("spruce", listOf(newKey))
        directory.discover()

        val current = directory.current(opened)
        assertEquals("operator", current.loginUser)
        assertTrue(current.autoTmux)
        assertEquals(listOf(newKey), current.hostKeys)
        val gone = Machine("gone", name = "gone", loginUser = "someone")
        assertEquals(gone, directory.current(gone))
    }

    /** [status] with the host keys of the peer named [name] replaced by [keys]. */
    private fun withHostKeys(name: String, keys: List<String>): String {
        val root = Json.parseToJsonElement(status).jsonObject
        val peers = root.getValue("Peer").jsonObject.mapValues { (_, peer) ->
            val node = peer.jsonObject
            if (node["DNSName"]?.jsonPrimitive?.content?.substringBefore('.') == name) {
                JsonObject(node + ("sshHostKeys" to kotlinx.serialization.json.JsonArray(keys.map(::JsonPrimitive))))
            } else {
                node
            }
        }
        return JsonObject(root + ("Peer" to JsonObject(peers))).toString()
    }

    private class FakeMachineOptionsStore : MachineOptionsStore {
        private val saved = mutableMapOf<String, MachineOptions>()

        override suspend fun read(): Map<String, MachineOptions> = saved.toMap()

        override suspend fun save(machine: String, options: MachineOptions) {
            saved[machine] = options
        }
    }

    @Test
    fun listsLinuxAndMacPeersWithSshPlusTheAnsweringSeed() {
        val names = found().machines.map { it.name }.sorted()

        assertEquals(
            listOf(
                "acorn",
                "cedar",
                "frost",
                "pine",
                "spruce",
                "willow",
            ),
            names,
        )
    }

    @Test
    fun excludesWindowsPhonesTabletsAndFunnelNodes() {
        val machines = found().machines

        assertTrue(machines.none { it.name in setOf("orchid", "clover", "dahlia") })
        assertTrue(machines.none { it.name.isBlank() || it.name.startsWith("funnel-ingress-node") })
        assertTrue(machines.all { it.os == MachineOs.LINUX || it.os == MachineOs.MACOS })
    }

    @Test
    fun theAnsweringSeedIsListedFromItsSelfEntryWithoutHostKeys() {
        val discovery = found()
        val seed = discovery.machine("acorn")

        assertEquals("acorn", discovery.seed)
        assertEquals(MachineOs.LINUX, seed.os)
        assertTrue(seed.online)
        assertEquals("acorn.example.ts.net", seed.magicDnsName)
        assertEquals(listOf("100.65.0.1", "fd7a:115c:a1e0::101"), seed.tailnetAddresses)
        assertEquals(emptyList<String>(), seed.hostKeys)
    }

    @Test
    fun machinesAreNamedAndAddressedByTheFirstLabelOfTheirMagicDnsName() {
        val discovery = found()

        // HostName is "violet", "iris", "moss", "fern" respectively.
        for (name in listOf("spruce", "cedar", "frost", "willow")) {
            val machine = discovery.machine(name)
            assertEquals(name, machine.address)
            assertEquals("$name.example.ts.net", machine.magicDnsName)
        }
        assertTrue(discovery.machines.none { it.name in setOf("violet", "iris", "moss", "fern") })
    }

    @Test
    fun onlineMachinesComeFirstAndExpiredKeyMachinesAreOffline() {
        val discovery = found()

        assertEquals(
            listOf("frost", "willow"),
            discovery.offline.map { it.name },
        )
        assertTrue(discovery.online.all { it.online })
        assertTrue(discovery.offline.none { it.online })
        assertEquals(discovery.online + discovery.offline, discovery.machines)
        assertEquals(discovery.online.map { it.name }.sorted(), discovery.online.map { it.name })
    }

    @Test
    fun aMachineWithAnExpiredKeyIsOfflineEvenWhenReportedOnline() {
        val root = Json.parseToJsonElement(status).jsonObject
        val peers = root.getValue("Peer").jsonObject.mapValues { (_, peer) ->
            val fields = peer.jsonObject
            if (fields["DNSName"]?.jsonPrimitive?.content == "frost.example.ts.net.") {
                JsonObject(fields + ("Online" to JsonPrimitive(true)) + ("Expired" to JsonPrimitive(true)))
            } else {
                fields
            }
        }
        val edited = JsonObject(root + ("Peer" to JsonObject(peers))).toString()

        val (discovery, _) = discover(mapOf("acorn" to edited))

        assertFalse((discovery as Discovery.Found).machine("frost").online)
    }

    @Test
    fun loginUserIsMacuserOnMacOsAndAlexOnLinux() {
        val discovery = found()

        for (mac in listOf("cedar", "willow")) {
            assertEquals(MachineOs.MACOS, discovery.machine(mac).os)
            assertEquals("macuser", discovery.machine(mac).loginUser)
        }
        for (linux in listOf("acorn", "pine", "spruce", "frost")) {
            assertEquals(MachineOs.LINUX, discovery.machine(linux).os)
            assertEquals("alex", discovery.machine(linux).loginUser)
        }
    }

    @Test
    fun eachPeerMachineCarriesItsHostKeys() {
        val discovery = found()
        val pine = discovery.machine("pine")

        assertEquals(3, pine.hostKeys.size)
        assertEquals(
            setOf("ecdsa-sha2-nistp256", "ssh-ed25519", "ssh-rsa"),
            pine.hostKeys.map { it.substringBefore(' ') }.toSet(),
        )
        assertTrue(discovery.machines.filter { it.name != "acorn" }.all { it.hostKeys.size == 3 })
        assertTrue(discovery.machines.none { it.manual })
    }

    @Test
    fun machineShowsNameOsTailnetAddressAndOnlineState() {
        val mini = found().machine("willow")

        assertEquals(MachineOs.MACOS, mini.os)
        assertFalse(mini.online)
        assertTrue(mini.tailnetAddresses.first().startsWith("100."))
    }

    @Test
    fun seedsAreQueriedInSavedOrderAsTheirLoginUser() {
        val (_, seeds) = discover(emptyMap())

        assertEquals(listOf("acorn", "pine", "elm"), seeds.asked.map { it.name })
        assertTrue(seeds.asked.all { it.loginUser == "alex" })
    }

    @Test
    fun fallsBackToTheNextSeedWhenOneFailsOrAnswersGarbage() {
        val (discovery, seeds) = discover(
            mapOf("acorn" to null, "pine" to "tailscale: command not found", "elm" to status),
        )

        assertTrue("Expected Found but got $discovery", discovery is Discovery.Found)
        assertEquals("elm", (discovery as Discovery.Found).seed)
        assertEquals(listOf("acorn", "pine", "elm"), seeds.asked.map { it.name })
    }

    @Test
    fun fallsBackInTheEditedOrder() = runBlocking {
        val store = InMemorySeedStore()
        val seeds = FakeSeeds(mapOf("acorn" to status))
        val directory = MachineDirectory(seedStore = store, seedQuery = seeds)
        store.save(listOf("elm", "acorn", "pine"))

        val discovery = directory.discover()

        assertEquals("acorn", (discovery as Discovery.Found).seed)
        assertEquals(listOf("elm", "acorn"), seeds.asked.map { it.name })
    }

    @Test
    fun neverQueriesARemovedSeed() = runBlocking {
        val store = InMemorySeedStore()
        val seeds = FakeSeeds(mapOf("acorn" to status))
        val directory = MachineDirectory(seedStore = store, seedQuery = seeds)
        store.save(listOf("acorn", "pine", "elm"))
        directory.discover()
        assertEquals(listOf("acorn"), seeds.asked.map { it.name })
        seeds.asked.clear()
        store.save(listOf("pine", "elm"))

        assertEquals(Discovery.Failed(listOf("pine", "elm")), directory.discover())
        assertEquals(listOf("pine", "elm"), seeds.asked.map { it.name })
    }

    @Test
    fun reportsNoSeedsWithoutQueryingAnyMachine() = runBlocking {
        val store = InMemorySeedStore()
        store.save(emptyList())
        val seeds = FakeSeeds(mapOf("acorn" to status))

        val directory = MachineDirectory(seedStore = store, seedQuery = seeds)
        repeat(2) {
            assertEquals(Discovery.NoSeeds(emptyList()), directory.discover { error("Started a query") })
        }
        assertTrue(seeds.asked.isEmpty())
    }

    @Test
    fun aDirectoryWithoutASeedListStartsDiscoveryOnlyAfterSavingNames() = runBlocking {
        val seeds = FakeSeeds(mapOf("acorn" to status))
        val store = InMemorySeedStore(loginUser = "tester")
        val directory = MachineDirectory(seedStore = store, seedQuery = seeds)

        assertEquals(Discovery.NoSeeds(emptyList()), MachineDirectory(seedQuery = seeds).discover { error("Started a query") })
        assertEquals(Discovery.NoSeeds(emptyList()), directory.discover { error("Started a query") })
        assertTrue(seeds.asked.isEmpty())

        store.save(listOf("acorn", "pine", "elm"))
        var queriesStarted = 0
        assertEquals("acorn", (directory.discover { queriesStarted++ } as Discovery.Found).seed)
        assertEquals(1, queriesStarted)
        assertEquals(listOf("acorn"), seeds.asked.map { it.name })
        assertEquals("tester", seeds.asked.single().loginUser)
    }

    @Test
    fun requiringExplicitLoginKeepsSavedUserAndTmuxChoicesWithoutInventingAccounts() = runBlocking {
        val options = FakeMachineOptionsStore()
        val directory = MachineDirectory(
            seedStore = InMemorySeedStore(),
            machineOptions = options,
            seedQuery = SeedQuery { error("Queried a Seed") },
            loginDefaults = { MachineLoginDefaults() },
        )
        val withUser = checkNotNull(directory.addManual("cedar"))
        val withTmux = checkNotNull(directory.addManual("homelab"))
        directory.saveOptions(withUser, MachineOptions(loginUserOverride = "tester"))
        directory.saveOptions(withTmux, MachineOptions(autoTmux = true))

        val listed = (directory.discover() as Discovery.NoSeeds).machines.associateBy { it.name }
        assertEquals("tester", listed.getValue("cedar").loginUser)
        assertFalse(listed.getValue("cedar").autoTmux)
        assertEquals("", listed.getValue("homelab").loginUser)
        assertTrue(listed.getValue("homelab").autoTmux)
    }

    @Test
    fun anUpgradedSeedListKeepsItsAccountsUntilASharedUserIsSaved() = runBlocking {
        val setup = LoginScenario()
        assertEquals("macuser", setup.directory.named("cedar")?.loginUser)
        assertEquals("alex", setup.directory.addManual("homelab")?.let { setup.directory.current(it).loginUser })

        setup.save(listOf("acorn"), "tester")

        assertEquals("tester", setup.directory.named("cedar")?.loginUser)
        assertEquals("tester", setup.directory.named("homelab")?.loginUser)
    }

    @Test
    fun addingASeedAppliesTheSharedUserBeforeAnySeedAnswers() = runBlocking {
        val setup = LoginScenario()
        setup.directory.addManual("homelab")

        setup.save(listOf("acorn", "pine"), "tester")

        assertEquals("tester", setup.directory.named("homelab")?.loginUser)
        assertEquals("tester", setup.directory.named("cedar")?.loginUser)
        assertEquals("tester", setup.directory.addManual("elm")?.loginUser)
        assertTrue(setup.queried.isEmpty())
        setup.directory.discover()
        assertEquals(listOf("acorn" to "tester", "pine" to "tester"), setup.queried)
    }

    @Test
    fun aReconnectResolvesTheLatestAccountForASessionOpenedBeforeTheChange() = runBlocking {
        val setup = LoginScenario()
        val opened = checkNotNull(setup.directory.named("cedar"))
        assertEquals("macuser", opened.loginUser)

        setup.save(listOf("acorn", "pine"), "tester")
        assertEquals("tester", setup.directory.current(opened).loginUser)

        setup.discoverReplacement()
        assertEquals(null, setup.directory.named("cedar"))
        assertEquals(opened.copy(loginUser = "tester"), setup.directory.current(opened))
    }

    @Test
    fun emptyingTheOrderPreservesBothSharedAndLegacyLoginDefaults() = runBlocking {
        val setup = LoginScenario()
        setup.directory.addManual("homelab")
        setup.save(emptyList(), "")

        assertTrue(setup.directory.discover() is Discovery.NoSeeds)
        assertEquals("alex", setup.directory.named("homelab")?.loginUser)
        assertEquals("macuser", setup.directory.named("cedar")?.loginUser)

        setup.save(listOf("acorn"), "tester")
        setup.save(emptyList(), "  ")

        assertTrue(setup.directory.discover() is Discovery.NoSeeds)
        assertEquals("tester", setup.directory.named("homelab")?.loginUser)
        assertEquals("tester", setup.directory.named("cedar")?.loginUser)
        assertEquals("tester", setup.directory.addManual("elm")?.loginUser)
        assertTrue(setup.queried.isEmpty())
    }

    @Test
    fun aMachinesOwnAccountWinsUntilTheOverrideIsCleared() = runBlocking {
        val setup = LoginScenario()
        val cedar = checkNotNull(setup.directory.named("cedar"))
        setup.directory.saveOptions(cedar, MachineOptions("operator", autoTmux = true))
        setup.save(listOf("acorn", "pine"), "tester")
        setup.save(emptyList(), "")

        assertEquals("operator", setup.directory.current(cedar).loginUser)
        assertTrue(setup.directory.current(cedar).autoTmux)
        setup.directory.saveOptions(cedar, MachineOptions(autoTmux = true))
        assertEquals("tester", setup.directory.current(cedar).loginUser)
        assertTrue(setup.directory.current(cedar).autoTmux)
    }

    private class LoginScenario {
        private var settings = SeedSettings(listOf("acorn"), loginUser = null)
        private var reply: String? = null
        val queried = mutableListOf<Pair<String, String>>()
        private val store = object : SeedStore {
            override suspend fun load(): List<String> = settings.names
            override suspend fun targets(): List<Machine> =
                settings.names.map { Machine(it, loginUser = settings.loginDefaults.forOs(null).orEmpty()) }
            override suspend fun save(seeds: List<String>) {
                settings = settings.saving(seeds)
            }
        }
        private val cache = object : MachineCache {
            private var list = MachineList(listOf(Machine("cedar", os = MachineOs.MACOS)))
            override suspend fun load() = list
            override suspend fun save(list: MachineList) { this.list = list }
        }
        val directory = MachineDirectory(
            seedStore = store,
            seedQuery = SeedQuery { seed ->
                queried += seed.name to seed.loginUser
                reply
            },
            cache = cache,
            machineOptions = FakeMachineOptionsStore(),
            loginDefaults = { settings.loginDefaults },
        )

        fun save(names: List<String>, user: String?) {
            settings = settings.saving(names, user)
        }

        suspend fun discoverReplacement() {
            reply = """{"Self":{"DNSName":"acorn.example.ts.net.","OS":"linux","TailscaleIPs":["100.64.0.1"]}}"""
            assertTrue(directory.discover() is Discovery.Found)
        }
    }

    @Test
    fun stopsAtTheFirstSeedThatAnswers() {
        val (_, seeds) = discover(mapOf("acorn" to status, "pine" to status))

        assertEquals(listOf("acorn"), seeds.asked.map { it.name })
    }

    @Test
    fun failsWhenNoSeedAnswers() {
        val (discovery, _) = discover(mapOf("acorn" to null, "pine" to "{}", "elm" to ""))

        assertEquals(Discovery.Failed(listOf("acorn", "pine", "elm")), discovery)
    }

    @Test
    fun aSeedQueryThatThrowsIsSkipped() = runBlocking {
        val discovery = MachineDirectory(
            seeds = listOf("broken", "acorn"),
            seedQuery = SeedQuery { seed -> if (seed.name == "broken") error("boom") else status },
        ).discover()

        assertTrue("Expected Found but got $discovery", discovery is Discovery.Found)
    }
}
