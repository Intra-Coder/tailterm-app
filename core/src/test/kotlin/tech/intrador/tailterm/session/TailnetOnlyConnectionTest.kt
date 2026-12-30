package tech.intrador.tailterm.session

import java.net.InetAddress
import java.net.UnknownHostException
import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import tech.intrador.tailterm.Discovery
import tech.intrador.tailterm.InMemoryHostKeyStore
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.MachineDirectory
import tech.intrador.tailterm.fakessh.AuthAttempt
import tech.intrador.tailterm.fakessh.FakeTailscaleSshServer

/**
 * Sessions and Seed queries reach a Machine only at a tailnet address (100.64.0.0/10 or
 * fd7a:115c:a1e0::/48): its name is resolved once, through the connector's resolver, and SSH
 * connects to that address. The resolver stands in for DNS, the fake server for the Machine.
 */
class TailnetOnlyConnectionTest {
    private val server = FakeTailscaleSshServer(commandOutputs = mapOf(MachineDirectory.STATUS_COMMAND to "{}"))
    private val hostKeys = InMemoryHostKeyStore()

    @After
    fun stopServer() = server.close()

    private fun connector(
        tailnet: FakeTailnet,
        route: VpnRoute = VpnRoute.Present,
        target: FakeTailscaleSshServer = server,
        handshakeTimeout: Duration = 30.seconds,
    ) = SshSessionConnector(
        port = target.port,
        handshakeTimeout = handshakeTimeout,
        hostKeys = hostKeys,
        routeObservation = { route },
        resolver = tailnet.resolver,
        dial = tailnet.dial,
    )

    private fun resolving(vararg addresses: String, refusing: Set<String> = emptySet(), silent: Set<String> = emptySet()) =
        FakeTailnet(
            refusing = refusing.mapTo(HashSet(), InetAddress::getByName),
            silent = silent.mapTo(HashSet(), InetAddress::getByName),
        ) { addresses.map(InetAddress::getByName) }

    private fun ip(address: String): InetAddress = InetAddress.getByName(address)

    @Test
    fun aSessionTriesTheNextTailnetAddressWhenTheFirstRefusesTheConnection() = runBlocking {
        val tailnet = resolving("fd7a:115c:a1e0::1", "203.0.113.7", "100.101.102.103", refusing = setOf("fd7a:115c:a1e0::1"))
        val session = connector(tailnet).open(Machine("acorn"))
        val events = EventProbe(session, this)

        events.next<SessionEvent.HostKeyReceived>()
        session.acceptHostKey()
        events.next<SessionEvent.Connected>()
        session.close()
        events.cancel()

        assertEquals(listOf("acorn"), tailnet.lookups)
        assertEquals(listOf(ip("fd7a:115c:a1e0::1"), ip("100.101.102.103")), tailnet.dialed)
    }

    @Test
    fun aSeedQueryTriesTheNextTailnetAddressWhenTheFirstNeverAnswers() = runBlocking {
        val tailnet = resolving("fd7a:115c:a1e0::1", "100.101.102.103", silent = setOf("fd7a:115c:a1e0::1"))

        val result = connector(tailnet, handshakeTimeout = 5.seconds).runCommand(Machine("pine"), MachineDirectory.STATUS_COMMAND)

        assertEquals(CommandResult.Completed(0, "{}"), result)
        assertEquals(listOf("pine"), tailnet.lookups)
        assertEquals(listOf(ip("fd7a:115c:a1e0::1"), ip("100.101.102.103")), tailnet.dialed)
    }

    @Test
    fun whenNoTailnetAddressAnswersTheSessionEndsUnreachableWithinTheHandshakeLimit() = runBlocking {
        val tailnet = resolving(
            "fd7a:115c:a1e0::1", "100.101.102.103",
            refusing = setOf("fd7a:115c:a1e0::1"), silent = setOf("100.101.102.103"),
        )
        val events = EventProbe(connector(tailnet, handshakeTimeout = 2.seconds).open(Machine("acorn")), this)

        val reason = events.next<SessionEvent.Closed>().reason
        assertTrue("Expected Unreachable but got $reason", reason is CloseReason.Unreachable)
        events.awaitEnd()
        assertEquals(listOf(ip("fd7a:115c:a1e0::1"), ip("100.101.102.103")), tailnet.dialed)
        assertEquals(emptyList<AuthAttempt>(), server.authAttempts)
    }

    @Test
    fun aHostKeyMismatchAtTheFirstTailnetAddressDoesNotTryTheNext() = runBlocking {
        val tailnet = resolving("100.101.102.103", "fd7a:115c:a1e0::1")
        val published = FakeTailscaleSshServer.hostKeyLine(FakeTailscaleSshServer.generateHostKey())
        val events = EventProbe(connector(tailnet).open(Machine("pine", hostKeys = listOf(published))), this)

        events.next<SessionEvent.HostKeyMismatch>()
        assertTrue(events.next<SessionEvent.Closed>().reason is CloseReason.HostKeyMismatch)
        events.awaitEnd()
        assertEquals(listOf(ip("100.101.102.103")), tailnet.dialed)
        assertEquals(emptyList<AuthAttempt>(), server.authAttempts)
    }

    @Test
    fun aRefusedLoginAtTheFirstTailnetAddressDoesNotTryTheNext() = runBlocking {
        FakeTailscaleSshServer(acceptedUsers = emptySet()).use { refusing ->
            val tailnet = resolving("100.101.102.103", "fd7a:115c:a1e0::1")

            val result = connector(tailnet, target = refusing).runCommand(Machine("pine"), MachineDirectory.STATUS_COMMAND)

            assertEquals(CommandResult.Failed(CloseReason.LoginRefused), result)
            assertEquals(listOf(ip("100.101.102.103")), tailnet.dialed)
        }
    }

    @Test
    fun aDeniedApprovalAtTheFirstTailnetAddressDoesNotTryTheNext() = runBlocking {
        val approvalUrl = "https://login.tailscale.com/a/abcdef1234567890"
        FakeTailscaleSshServer(
            checkModeBanners = mapOf("macuser" to "# Tailscale SSH requires an additional check.\n# To authenticate, visit: $approvalUrl\n"),
        ).use { checking ->
            val tailnet = resolving("100.101.102.103", "fd7a:115c:a1e0::1")
            val session = connector(tailnet, target = checking).open(Machine("acorn", "macuser"))
            val events = EventProbe(session, this)
            events.next<SessionEvent.HostKeyReceived>()
            session.acceptHostKey()
            events.next<SessionEvent.ApprovalRequired>()

            checking.awaitHeldLogin().deny("tailscale: access denied")

            assertEquals(CloseReason.ApprovalDenied, events.next<SessionEvent.Closed>().reason)
            events.awaitEnd()
            assertEquals(listOf(ip("100.101.102.103")), tailnet.dialed)
        }
    }

    @Test
    fun aSessionConnectsToTheTailnetAddressItsNameResolvesToAndResolvesItOnce() = runBlocking {
        val tailnet = resolving("203.0.113.7", "100.101.102.103", "fd7a:115c:a1e0::1")
        val session = connector(tailnet).open(Machine("acorn"))
        val events = EventProbe(session, this)

        events.next<SessionEvent.HostKeyReceived>()
        session.acceptHostKey()
        events.next<SessionEvent.Connected>()
        session.close()
        events.cancel()

        assertEquals(listOf("acorn"), tailnet.lookups)
        assertEquals(listOf(InetAddress.getByName("100.101.102.103")), tailnet.dialed)
    }

    @Test
    fun aSeedQueryConnectsToTheTailnetIpv6AddressItsNameResolvesTo() = runBlocking {
        val tailnet = resolving("2001:db8::7", "fd7a:115c:a1e0::1")

        val result = connector(tailnet).runCommand(Machine("pine"), MachineDirectory.STATUS_COMMAND)

        assertEquals(CommandResult.Completed(0, "{}"), result)
        assertEquals(listOf("pine"), tailnet.lookups)
        assertEquals(listOf(InetAddress.getByName("fd7a:115c:a1e0::1")), tailnet.dialed)
    }

    @Test
    fun aSessionToANameOutsideTheTailnetIsRefusedBeforeAnyHandshake() = runBlocking {
        val tailnet = resolving("203.0.113.7", "192.168.1.10")
        val events = EventProbe(connector(tailnet).open(Machine("acorn")), this)

        assertEquals(CloseReason.OutsideTailnet, events.next<SessionEvent.Closed>().reason)
        events.awaitEnd()
        assertEquals(emptyList<InetAddress>(), tailnet.dialed)
        assertEquals(emptyList<AuthAttempt>(), server.authAttempts)
    }

    @Test
    fun aManualMachineWhoseNameResolvesOutsideTheTailnetIsRefused() = runBlocking {
        val tailnet = resolving("192.168.1.10")
        val homelab = Machine("homelab.example.ts.net", manual = true)
        val events = EventProbe(connector(tailnet).open(homelab), this)

        assertEquals(CloseReason.OutsideTailnet, events.next<SessionEvent.Closed>().reason)
        events.awaitEnd()
        assertEquals(emptyList<InetAddress>(), tailnet.dialed)
    }

    @Test
    fun withoutATailnetRouteANameResolvingElsewhereIsVpnOff() = runBlocking {
        val tailnet = resolving("203.0.113.7")
        val connector = connector(tailnet, route = VpnRoute.Absent)
        val events = EventProbe(connector.open(Machine("acorn")), this)

        assertEquals(CloseReason.VpnOff, events.next<SessionEvent.Closed>().reason)
        events.awaitEnd()
        assertEquals(
            CommandResult.Failed(CloseReason.VpnOff),
            connector.runCommand(Machine("acorn"), MachineDirectory.STATUS_COMMAND),
        )
        assertEquals(emptyList<InetAddress>(), tailnet.dialed)
    }

    @Test
    fun aSeedResolvingOutsideTheTailnetIsSkippedAndItsKeyNeverTrusted() = runBlocking {
        val tailnet = resolving("203.0.113.7")
        val directory = MachineDirectory(
            seeds = listOf("acorn"),
            seedQuery = connector(tailnet).seedQuery,
            hostKeys = hostKeys,
        )

        val discovery = directory.discover()

        assertEquals(Discovery.Failed(listOf("acorn")), discovery)
        assertEquals(emptyList<String>(), hostKeys.remembered("acorn"))
        assertEquals(emptyList<InetAddress>(), tailnet.dialed)
    }

    @Test
    fun withoutATailnetRouteASeedResolvingElsewhereReportsVpnOff() = runBlocking {
        val tailnet = resolving("203.0.113.7")
        val directory = MachineDirectory(
            seeds = listOf("acorn"),
            seedQuery = connector(tailnet, route = VpnRoute.Absent).seedQuery,
            hostKeys = hostKeys,
        )

        assertTrue(directory.discover() is Discovery.VpnOff)
        assertEquals(emptyList<InetAddress>(), tailnet.dialed)
    }

    @Test
    fun aNameThatDoesNotResolveIsUnreachableOrVpnOffWithoutATailnetRoute() = runBlocking {
        val tailnet = FakeTailnet { throw UnknownHostException(it) }

        val withRoute = EventProbe(connector(tailnet).open(Machine("gone")), this)
        val reason = withRoute.next<SessionEvent.Closed>().reason
        assertTrue("Expected Unreachable but got $reason", reason is CloseReason.Unreachable)
        withRoute.awaitEnd()

        val withoutRoute = EventProbe(connector(tailnet, route = VpnRoute.Absent).open(Machine("gone")), this)
        assertEquals(CloseReason.VpnOff, withoutRoute.next<SessionEvent.Closed>().reason)
        withoutRoute.awaitEnd()
        assertEquals(emptyList<InetAddress>(), tailnet.dialed)
    }

    @Test
    fun theHostKeyIsRememberedUnderTheMachineNameNotItsAddress() = runBlocking {
        val tailnet = resolving("100.101.102.103")
        val homelab = Machine("homelab", manual = true)
        val session = connector(tailnet).open(homelab)
        val events = EventProbe(session, this)

        events.next<SessionEvent.HostKeyReceived>()
        session.acceptHostKey()
        events.next<SessionEvent.Connected>()
        session.close()
        events.cancel()

        assertEquals(listOf(server.hostKeyLine), hostKeys.remembered("homelab"))
        assertEquals(emptyList<String>(), hostKeys.remembered("100.101.102.103"))
    }
}
