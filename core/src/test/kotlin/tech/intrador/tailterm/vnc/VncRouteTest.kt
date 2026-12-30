package tech.intrador.tailterm.vnc

import java.net.UnknownHostException
import java.util.concurrent.CopyOnWriteArrayList
import kotlin.time.Duration.Companion.milliseconds
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import tech.intrador.tailterm.HANG_BOUND
import tech.intrador.tailterm.session.MachineAddressResolver
import tech.intrador.tailterm.session.VpnRoute

class VncRouteTest {
    private val servers = CopyOnWriteArrayList<FakeVncServer>()

    @After
    fun stopServers() {
        servers.forEach { it.close() }
        servers.forEach { it.throwIfFailed() }
    }

    private fun newServer(handler: (FakeRfbConnection, Int) -> Unit): FakeVncServer =
        FakeVncServer(handler).also { servers += it }

    private fun resolverFor(vararg addresses: String) = RecordingResolver(addresses.map(::ip))

    private suspend fun VncEventProbe.authenticate(session: VncSession) {
        next<VncEvent.PasswordRequired>()
        session.providePassword("password".toCharArray())
        next<VncEvent.Connected>()
    }

    @Test
    fun absentRouteClosesRouteUnavailableBeforeResolvingOrDialing() = runBlocking {
        val resolver = resolverFor("100.64.0.10")
        val dialer = FakeVncDialer(port = { 1 })
        val session = vncConnector(dialer, resolver, route = { VpnRoute.Absent }).open(VncDestination(VNC_MACHINE))
        val events = VncEventProbe(session, this)
        try {
            assertEquals(VncCloseReason.RouteUnavailable, events.next<VncEvent.Closed>().reason)
            events.awaitEnd()
            assertEquals(emptyList<String>(), resolver.lookups)
            assertEquals(emptyList<VncPeer>(), dialer.dialed)
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun unknownRouteClosesRouteUnverifiedBeforeResolvingOrDialing() = runBlocking {
        val resolver = resolverFor("100.64.0.10")
        val dialer = FakeVncDialer(port = { 1 })
        val session = vncConnector(dialer, resolver, route = { VpnRoute.Unknown }).open(VncDestination(VNC_MACHINE))
        val events = VncEventProbe(session, this)
        try {
            assertEquals(VncCloseReason.RouteUnverified, events.next<VncEvent.Closed>().reason)
            events.awaitEnd()
            assertEquals(emptyList<String>(), resolver.lookups)
            assertEquals(emptyList<VncPeer>(), dialer.dialed)
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun resolutionRunsOnceFiltersTailnetDeduplicatesAndKeepsOrder() = runBlocking {
        val tailnet = listOf(
            ip("fd7a:115c:a1e0::1"),
            ip("100.64.0.1"),
            ip("100.101.102.103"),
        )
        val resolver = resolverFor(
            "fd7a:115c:a1e0::1",
            "203.0.113.7",
            "100.64.0.1",
            "fd7a:115c:a1e0::1",
            "100.101.102.103",
            "192.168.1.10",
        )
        val dialer = FakeVncDialer(port = { 1 }, refusing = tailnet.toSet())
        val session = vncConnector(dialer, resolver).open(VncDestination(VNC_MACHINE, 5901))
        val events = VncEventProbe(session, this)
        try {
            val closed = events.next<VncEvent.Closed>()
            assertTrue("Expected Unreachable but got ${closed.reason}", closed.reason is VncCloseReason.Unreachable)
            events.awaitEnd()
            assertEquals(listOf("mac"), resolver.lookups)
            assertEquals(tailnet.map { VncPeer(it, 5901) }, dialer.dialed)
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun emptyResolutionIsUnreachableWithoutDialing() = runBlocking {
        val resolver = RecordingResolver(emptyList())
        val dialer = FakeVncDialer(port = { 1 })
        val session = vncConnector(dialer, resolver).open(VncDestination(VNC_MACHINE))
        val events = VncEventProbe(session, this)
        try {
            val closed = events.next<VncEvent.Closed>()
            assertTrue("Expected Unreachable but got ${closed.reason}", closed.reason is VncCloseReason.Unreachable)
            events.awaitEnd()
            assertEquals(emptyList<VncPeer>(), dialer.dialed)
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun resolverFailureIsUnreachableWithoutDialing() = runBlocking {
        val resolver = MachineAddressResolver { throw UnknownHostException("nowhere.invalid") }
        val dialer = FakeVncDialer(port = { 1 })
        val session = vncConnector(dialer, resolver).open(VncDestination(VNC_MACHINE))
        val events = VncEventProbe(session, this)
        try {
            val closed = events.next<VncEvent.Closed>()
            assertTrue("Expected Unreachable but got ${closed.reason}", closed.reason is VncCloseReason.Unreachable)
            events.awaitEnd()
            assertEquals(emptyList<VncPeer>(), dialer.dialed)
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun onlyOutsideTailnetAddressesIsOutsideTailnetWithoutDialing() = runBlocking {
        val resolver = resolverFor("203.0.113.7", "192.168.1.10")
        val dialer = FakeVncDialer(port = { 1 })
        val session = vncConnector(dialer, resolver).open(VncDestination(VNC_MACHINE))
        val events = VncEventProbe(session, this)
        try {
            assertEquals(VncCloseReason.OutsideTailnet, events.next<VncEvent.Closed>().reason)
            events.awaitEnd()
            assertEquals(emptyList<VncPeer>(), dialer.dialed)
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun aDialerRouteRefusalOnTheFirstAddressTriesTheNextAddress() = runBlocking {
        val first = ip("fd7a:115c:a1e0::1")
        val second = ip("100.64.0.2")
        val server = newServer { conn, _ ->
            conn.handshake38()
            conn.awaitEof()
        }
        val dialer = FakeVncDialer(
            port = { server.port },
            routeRefusals = mapOf(first to { VncRouteRefusal.Unavailable() }),
        )
        val resolver = RecordingResolver(listOf(first, second))
        val session = vncConnector(dialer, resolver).open(VncDestination(VNC_MACHINE, 5901))
        val events = VncEventProbe(session, this)
        try {
            events.authenticate(session)
            session.close()
            assertEquals(VncCloseReason.ClosedByOwner, events.next<VncEvent.Closed>().reason)
            events.awaitEnd()
            assertEquals(listOf(VncPeer(first, 5901), VncPeer(second, 5901)), dialer.dialed)
            assertEquals(1, dialer.links.size)
            assertTrue(dialer.links.single().isClosed)
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun everyAddressRefusedByDialerRouteClosesRouteUnavailable() = runBlocking {
        val first = ip("100.64.0.10")
        val dialer = FakeVncDialer(
            port = { 1 },
            routeRefusals = mapOf(first to { VncRouteRefusal.Unavailable() }),
        )
        val session = vncConnector(dialer, RecordingResolver(listOf(first))).open(VncDestination(VNC_MACHINE))
        val events = VncEventProbe(session, this)
        try {
            assertEquals(VncCloseReason.RouteUnavailable, events.next<VncEvent.Closed>().reason)
            events.awaitEnd()
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun anUnverifiedRouteRefusalClosesRouteUnverified() = runBlocking {
        val first = ip("100.64.0.10")
        val dialer = FakeVncDialer(
            port = { 1 },
            routeRefusals = mapOf(first to { VncRouteRefusal.Unverified() }),
        )
        val session = vncConnector(dialer, RecordingResolver(listOf(first))).open(VncDestination(VNC_MACHINE))
        val events = VncEventProbe(session, this)
        try {
            assertEquals(VncCloseReason.RouteUnverified, events.next<VncEvent.Closed>().reason)
            events.awaitEnd()
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun aFirstAddressThatClosesBeforeAnyRfbByteFallsBackToTheSecond() = runBlocking {
        val first = ip("100.64.0.10")
        val second = ip("100.64.0.11")
        val server = newServer { conn, index ->
            if (index == 0) return@newServer // Closes the accepted TCP socket before any RFB byte.
            conn.handshake38()
            conn.awaitEof()
        }
        val dialer = FakeVncDialer(port = { server.port })
        val resolver = RecordingResolver(listOf(first, second))
        val session = vncConnector(dialer, resolver).open(VncDestination(VNC_MACHINE))
        val events = VncEventProbe(session, this)
        try {
            events.authenticate(session)
            session.close()
            assertEquals(VncCloseReason.ClosedByOwner, events.next<VncEvent.Closed>().reason)
            events.awaitEnd()
            assertEquals(listOf(VncPeer(first, 5900), VncPeer(second, 5900)), dialer.dialed)
            assertTrue(dialer.links.first().isClosed)
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun aFirstAddressSilentConsumesTheTotalBudgetWithoutTryingTheSecond() = runBlocking {
        val first = ip("100.64.0.10")
        val second = ip("100.64.0.11")
        val dialer = FakeVncDialer(
            port = { 1 },
            hanging = setOf(first),
        )
        val resolver = RecordingResolver(listOf(first, second))
        val session = vncConnector(
            dialer,
            resolver,
            handshakeTimeout = 300.milliseconds,
        ).open(VncDestination(VNC_MACHINE))
        val events = VncEventProbe(session, this)
        try {
            val closed = events.next<VncEvent.Closed>()
            assertTrue("Expected Unreachable but got ${closed.reason}", closed.reason is VncCloseReason.Unreachable)
            events.awaitEnd()
            assertEquals(listOf(VncPeer(first, 5900)), dialer.dialed)
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun aStalledServerAfterRfbStartsTimesOutWithinTheTotalBudgetAndClosesTheLink() = runBlocking {
        val first = ip("100.64.0.10")
        val second = ip("100.64.0.11")
        val eof = CompletableDeferred<Boolean>()
        val server = newServer { conn, index ->
            if (index == 0) {
                conn.sendVersion(VNC_VERSION_38)
                conn.expectVersion(VNC_VERSION_38)
                eof.complete(conn.awaitEof(5_000))
            } else {
                conn.handshake38()
                conn.awaitEof()
            }
        }
        val dialer = FakeVncDialer(port = { server.port })
        val resolver = RecordingResolver(listOf(first, second))
        val session = vncConnector(
            dialer,
            resolver,
            handshakeTimeout = 500.milliseconds,
        ).open(VncDestination(VNC_MACHINE))
        val events = VncEventProbe(session, this)
        try {
            val closed = events.next<VncEvent.Closed>()
            assertTrue("Expected Unreachable but got ${closed.reason}", closed.reason is VncCloseReason.Unreachable)
            events.awaitEnd()
            assertEquals(listOf(VncPeer(first, 5900)), dialer.dialed)
            assertTrue("link was not closed", dialer.links.single().isClosed)
            assertTrue("server did not see the link close", withTimeout(HANG_BOUND) { eof.await() })
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun aFirstAddressThatSendsVersionThenDropsDoesNotTryTheSecond() = runBlocking {
        val first = ip("100.64.0.10")
        val second = ip("100.64.0.11")
        val server = newServer { conn, index ->
            if (index == 0) {
                conn.sendVersion(VNC_VERSION_38)
                return@newServer
            }
            conn.handshake38()
            conn.awaitEof()
        }
        val dialer = FakeVncDialer(port = { server.port })
        val resolver = RecordingResolver(listOf(first, second))
        val session = vncConnector(dialer, resolver).open(VncDestination(VNC_MACHINE))
        val events = VncEventProbe(session, this)
        try {
            val closed = events.next<VncEvent.Closed>()
            assertTrue("Expected Dropped but got ${closed.reason}", closed.reason is VncCloseReason.Dropped)
            events.awaitEnd()
            assertEquals(listOf(VncPeer(first, 5900)), dialer.dialed)
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun aFirstAddressThatRefusesAuthenticationDoesNotTryTheSecond() = runBlocking {
        val first = ip("100.64.0.10")
        val second = ip("100.64.0.11")
        val server = newServer { conn, index ->
            if (index == 0) {
                conn.sendVersion(VNC_VERSION_38)
                conn.expectVersion(VNC_VERSION_38)
                conn.sendSecurityList(1)
                conn.awaitEof()
                return@newServer
            }
            conn.handshake38()
            conn.awaitEof()
        }
        val dialer = FakeVncDialer(port = { server.port })
        val resolver = RecordingResolver(listOf(first, second))
        val session = vncConnector(dialer, resolver).open(VncDestination(VNC_MACHINE))
        val events = VncEventProbe(session, this)
        try {
            assertEquals(VncCloseReason.UnauthenticatedRefused, events.next<VncEvent.Closed>().reason)
            events.awaitEnd()
            assertEquals(listOf(VncPeer(first, 5900)), dialer.dialed)
        } finally {
            session.close()
            events.cancel()
        }
    }
}
