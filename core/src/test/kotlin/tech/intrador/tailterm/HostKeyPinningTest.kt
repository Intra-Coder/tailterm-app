package tech.intrador.tailterm

import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.produceIn
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import tech.intrador.tailterm.fakessh.AuthAttempt
import tech.intrador.tailterm.fakessh.FakeTailscaleSshServer
import tech.intrador.tailterm.session.CloseReason
import tech.intrador.tailterm.session.FakeTailnet
import tech.intrador.tailterm.session.CommandResult
import tech.intrador.tailterm.session.Session
import tech.intrador.tailterm.session.SessionEvent
import tech.intrador.tailterm.session.SshSessionConnector

/**
 * Host key pinning (ADR 0001) through the Session connector and the Machine directory,
 * against fake Tailscale SSH servers on 127.0.0.1. Each Seed is its own server; [hostKeys] stands
 * in for the phone's remembered keys and outlives every connector and directory built on it.
 */
class HostKeyPinningTest {
    private val hostKeys = InMemoryHostKeyStore()
    private val servers = mutableListOf<FakeTailscaleSshServer>()

    @After
    fun stopServers() = servers.forEach { it.close() }

    private fun server(answer: String? = null): FakeTailscaleSshServer =
        FakeTailscaleSshServer(commandOutputs = answer?.let { mapOf(MachineDirectory.STATUS_COMMAND to it) }.orEmpty())
            .also { servers += it }

    private fun connector(server: FakeTailscaleSshServer) = SshSessionConnector(resolver = FakeTailnet.default.resolver, dial = FakeTailnet.default.dial, port = server.port, hostKeys = hostKeys)

    /** Asks the Seeds in [seeds] order; each name is served by its fake server. */
    private fun discover(vararg seeds: Pair<String, FakeTailscaleSshServer>): Discovery = runBlocking {
        val byName = seeds.toMap()
        MachineDirectory(
            seeds = seeds.map { it.first },
            seedLoginUser = "alex",
            seedQuery = SeedQuery { seed ->
                val server = byName.getValue(seed.name)
                connector(server).seedQuery.statusJson(seed.copy(address = server.host))
            },
            hostKeys = hostKeys,
        ).discover()
    }

    @Test
    fun aMachineWhoseKeyIsPublishedConnectsWithoutAnyPrompt() = runBlocking {
        val machine = server()
        val other = FakeTailscaleSshServer.hostKeyLine(FakeTailscaleSshServer.generateHostKey())
        val session = connector(machine).open(
            Machine(machine.host, name = "pine", hostKeys = listOf(other, machine.hostKeyLine)),
        )
        val events = Events(session, this)

        events.next<SessionEvent.Connected>()

        assertEquals(listOf(AuthAttempt("alex", "none")), machine.authAttempts)
        session.close()
        events.cancel()
    }

    @Test
    fun aMachineOfferingSeveralKeyTypesPresentsThePinnedOne() = runBlocking {
        val p384 = FakeTailscaleSshServer.generateEcKey(384)
        val machine = FakeTailscaleSshServer(extraHostKeys = listOf(p384)).also { servers += it }
        val session = connector(machine).open(
            Machine(machine.host, name = "pine", hostKeys = listOf(FakeTailscaleSshServer.hostKeyLine(p384))),
        )
        val events = Events(session, this)

        events.next<SessionEvent.Connected>()

        session.close()
        events.cancel()
    }

    @Test
    fun aKeyMatchingNoPublishedKeyIsRefusedBeforeAnyLogin() = runBlocking {
        val impostor = server()
        val published = FakeTailscaleSshServer.hostKeyLine(FakeTailscaleSshServer.generateHostKey())
        val session = connector(impostor).open(Machine(impostor.host, name = "pine", hostKeys = listOf(published)))
        val events = Events(session, this)

        val presented = events.next<SessionEvent.HostKeyMismatch>().hostKey
        val reason = events.next<SessionEvent.Closed>().reason

        assertEquals(impostor.hostKeyFingerprint, presented.fingerprint)
        assertEquals(CloseReason.HostKeyMismatch(presented), reason)
        events.awaitEnd()
        assertEquals(emptyList<AuthAttempt>(), impostor.authAttempts)
        assertTrue(impostor.noShellStarted())
    }

    @Test
    fun aSeedIsTrustedSilentlyOnFirstContactAndRemembered() {
        val seed = server(answer = status(self = "acorn"))

        val discovery = discover("acorn" to seed)

        assertEquals("acorn", (discovery as Discovery.Found).seed)
        assertEquals(listOf(seed.hostKeyLine), runBlocking { hostKeys.remembered("acorn") })
    }

    @Test
    fun aSeedPresentingADifferentKeyIsSkippedForTheNextAndReported() {
        val first = server(answer = status(self = "acorn"))
        val second = server(answer = status(self = "pine"))
        discover("acorn" to first)
        val remembered = first.hostKeyLine
        first.changeHostKey(FakeTailscaleSshServer.generateHostKey())

        val discovery = discover("acorn" to first, "pine" to second)

        assertTrue("Expected Found but got $discovery", discovery is Discovery.Found)
        assertEquals("pine", (discovery as Discovery.Found).seed)
        assertEquals(listOf("acorn"), discovery.seedsWithChangedKey)
        assertEquals(listOf(AuthAttempt("alex", "none")), first.authAttempts)
        assertEquals(listOf(remembered), runBlocking { hostKeys.remembered("acorn") })
    }

    @Test
    fun whenEverySeedHasAChangedKeyDiscoveryFailsAndReportsThem() {
        val seed = server(answer = status(self = "acorn"))
        discover("acorn" to seed)
        seed.changeHostKey(FakeTailscaleSshServer.generateHostKey())

        val discovery = discover("acorn" to seed)

        assertEquals(Discovery.Failed(listOf("acorn"), seedsWithChangedKey = listOf("acorn")), discovery)
    }

    @Test
    fun aSessionToTheAnsweringSeedIsVerifiedAgainstItsRememberedKey() = runBlocking {
        val seedServer = server(answer = status(self = "acorn"))
        val listed = (discover("acorn" to seedServer) as Discovery.Found).machines.single { it.name == "acorn" }
        val seed = listed.copy(address = seedServer.host)

        val trusted = connector(seedServer).open(seed)
        val trustedEvents = Events(trusted, this)
        trustedEvents.next<SessionEvent.Connected>()
        trusted.close()
        trustedEvents.cancel()

        seedServer.changeHostKey(FakeTailscaleSshServer.generateHostKey())
        val attemptsBefore = seedServer.authAttempts
        val changed = connector(seedServer).open(seed)
        val changedEvents = Events(changed, this)
        changedEvents.next<SessionEvent.HostKeyMismatch>()
        assertTrue(changedEvents.next<SessionEvent.Closed>().reason is CloseReason.HostKeyMismatch)
        changedEvents.awaitEnd()
        assertEquals(attemptsBefore, seedServer.authAttempts)
    }

    @Test
    fun publishedKeysReplaceAKeyRememberedForTheSameMachine() = runBlocking {
        val pine = server(answer = status(self = "pine"))
        discover("pine" to pine)
        pine.changeHostKey(FakeTailscaleSshServer.generateHostKey())
        val acorn = server(answer = status(self = "acorn", peers = mapOf("pine" to listOf(pine.hostKeyLine))))

        discover("acorn" to acorn)

        assertEquals(listOf(pine.hostKeyLine), hostKeys.remembered("pine"))
        assertEquals("pine", (discover("pine" to pine) as Discovery.Found).seed)
        val session = connector(pine).open(Machine(pine.host, name = "pine"))
        val events = Events(session, this)
        events.next<SessionEvent.Connected>()
        session.close()
        events.cancel()
    }

    @Test
    fun aRekeyWithTheConfirmedKeyKeepsTheSessionWithoutAskingAgain() = runBlocking {
        val machine = server()
        val session = connector(machine).open(Machine(machine.host))
        val events = Events(session, this)
        events.next<SessionEvent.HostKeyReceived>()
        session.acceptHostKey()
        events.next<SessionEvent.Connected>()
        val shell = machine.awaitShell(HANG_BOUND)

        machine.rekey()
        shell.send("after rekey\r\n")

        events.awaitOutput("after rekey\r\n")
        session.close()
        assertEquals(CloseReason.ClosedByOwner, events.next<SessionEvent.Closed>().reason)
        events.awaitEnd()
    }

    @Test
    fun aRekeyPresentingAnotherKeyEndsTheSessionAsMismatch() = runBlocking {
        val machine = server()
        val session = connector(machine).open(Machine(machine.host, name = "pine", hostKeys = listOf(machine.hostKeyLine)))
        val events = Events(session, this)
        events.next<SessionEvent.Connected>()
        machine.awaitShell(HANG_BOUND)

        machine.changeHostKey(FakeTailscaleSshServer.generateHostKey())
        machine.rekey()

        val presented = events.next<SessionEvent.HostKeyMismatch>().hostKey
        assertEquals(machine.hostKeyFingerprint, presented.fingerprint)
        assertEquals(CloseReason.HostKeyMismatch(presented), events.next<SessionEvent.Closed>().reason)
        events.awaitEnd()
        assertEquals(listOf(AuthAttempt("alex", "none")), machine.authAttempts)
    }

    @Test
    fun aRekeyPresentingAnotherKeyThanTheConfirmedOneEndsTheSessionAsMismatch() = runBlocking {
        val machine = server()
        val session = connector(machine).open(Machine(machine.host))
        val events = Events(session, this)
        events.next<SessionEvent.HostKeyReceived>()
        session.acceptHostKey()
        events.next<SessionEvent.Connected>()
        machine.awaitShell(HANG_BOUND)

        machine.changeHostKey(FakeTailscaleSshServer.generateHostKey())
        machine.rekey()

        val presented = events.next<SessionEvent.HostKeyMismatch>().hostKey
        assertEquals(machine.hostKeyFingerprint, presented.fingerprint)
        assertEquals(CloseReason.HostKeyMismatch(presented), events.next<SessionEvent.Closed>().reason)
        events.awaitEnd()
    }

    @Test
    fun aCommandOnAMachineWithAChangedKeyFailsAsMismatch() = runBlocking {
        val impostor = server(answer = "{}")
        val published = FakeTailscaleSshServer.hostKeyLine(FakeTailscaleSshServer.generateHostKey())

        val result = connector(impostor).runCommand(
            Machine(impostor.host, name = "pine", hostKeys = listOf(published)),
            MachineDirectory.STATUS_COMMAND,
        )

        assertTrue("Expected HostKeyMismatch but got $result", (result as? CommandResult.Failed)?.reason is CloseReason.HostKeyMismatch)
        assertEquals(emptyList<AuthAttempt>(), impostor.authAttempts)
    }

    /** A `tailscale status --json` document answered by [self], listing [peers] with their host keys. */
    private fun status(self: String, peers: Map<String, List<String>> = emptyMap()): String {
        fun node(name: String, hostKeys: List<String>?) = JsonObject(
            buildMap {
                put("DNSName", JsonPrimitive("$name.tail0000.ts.net."))
                put("OS", JsonPrimitive("linux"))
                put("TailscaleIPs", JsonArray(listOf(JsonPrimitive("100.64.0.${name.length}"))))
                put("Online", JsonPrimitive(true))
                hostKeys?.let { keys -> put("sshHostKeys", JsonArray(keys.map(::JsonPrimitive))) }
            },
        )
        return JsonObject(
            mapOf(
                "Self" to node(self, hostKeys = null),
                "Peer" to JsonObject(peers.mapKeys { "nodekey:${it.key}" }.mapValues { (key, keys) -> node(key.removePrefix("nodekey:"), keys) }),
            ),
        ).toString()
    }
}

/** Bounds a hang without failing a slow one: a loaded machine only makes the events late. */
internal val HANG_BOUND = 60.seconds

/** Reads a Session's events one at a time; [HANG_BOUND] only bounds a hang. */
internal class Events(session: Session, scope: CoroutineScope) {
    private val channel = session.events.produceIn(scope)

    suspend inline fun <reified T : SessionEvent> next(): T {
        val event = withTimeout(HANG_BOUND) { channel.receive() }
        assertTrue("Expected ${T::class.simpleName} but got $event", event is T)
        return event as T
    }

    suspend fun awaitOutput(text: String) {
        val received = java.io.ByteArrayOutputStream()
        while (!String(received.toByteArray(), Charsets.UTF_8).contains(text)) {
            received.write(next<SessionEvent.Output>().bytes)
        }
    }

    suspend fun awaitEnd() {
        assertEquals(null, withTimeout(HANG_BOUND) { channel.receiveCatching().getOrNull() })
    }

    fun cancel() = channel.cancel()
}
