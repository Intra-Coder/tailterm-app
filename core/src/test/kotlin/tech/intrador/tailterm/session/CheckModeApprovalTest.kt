package tech.intrador.tailterm.session

import kotlin.time.Duration.Companion.minutes
import kotlin.time.Duration.Companion.seconds
import kotlin.time.TimeSource
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import tech.intrador.tailterm.HANG_BOUND
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.fakessh.AuthAttempt
import tech.intrador.tailterm.fakessh.FakeTailscaleSshServer
import tech.intrador.tailterm.fakessh.HeldLogin

private const val APPROVAL_URL = "https://login.tailscale.com/a/abcdef1234567890"
private const val SECOND_APPROVAL_URL = "https://login.tailscale.com/a/0987654321fedcba"

/** The check-mode banner as Tailscale's documentation shows it. */
private const val CHECK_MODE_BANNER =
    "# Tailscale SSH requires an additional check.\n# To authenticate, visit: $APPROVAL_URL\n"

/** Sessions to a Machine in Tailscale SSH check mode, against the fake server. */
class CheckModeApprovalTest {
    @Test
    fun approvalRequiredThenConnectedOnceGranted() = withCheckMode { server ->
        // The grant lands only once the handshake limit passed twice over, whenever it did, so the
        // wait for the Approval provably outlasts it; a loaded machine is just further along.
        val handshakeTimeout = 1.seconds
        val loginStarted = TimeSource.Monotonic.markNow()
        val session = SshSessionConnector(resolver = FakeTailnet.default.resolver, dial = FakeTailnet.default.dial, port = server.port, handshakeTimeout = handshakeTimeout)
            .open(Machine(server.host, "macuser"))
        val events = EventProbe(session, this)
        events.next<SessionEvent.HostKeyReceived>()
        session.acceptHostKey()

        assertEquals(SessionEvent.ApprovalRequired(APPROVAL_URL), events.next<SessionEvent.ApprovalRequired>())
        val held = server.heldLogin()
        val left = handshakeTimeout * 2 - loginStarted.elapsedNow()
        if (left.isPositive()) delay(left)
        held.grant()

        events.next<SessionEvent.Connected>()
        server.awaitShell(HANG_BOUND)
        assertEquals(listOf(AuthAttempt("macuser", "none")), server.authAttempts)
        session.close()
        events.cancel()
    }

    @Test
    fun cancellingWhileWaitingClosesTheConnection() = withCheckMode { server ->
        val (session, events) = waitingForApproval(server)
        val held = server.heldLogin()

        session.close()

        assertEquals(CloseReason.ClosedByOwner, events.next<SessionEvent.Closed>().reason)
        events.awaitEnd()
        held.awaitClientGone(HANG_BOUND)
        assertTrue(server.noShellStarted())
    }

    @Test
    fun deniedApprovalClosesAsApprovalDenied() = withCheckMode { server ->
        val (_, events) = waitingForApproval(server)

        server.heldLogin().deny("tailscale: access denied")

        assertEquals(CloseReason.ApprovalDenied, events.next<SessionEvent.Closed>().reason)
        events.awaitEnd()
        assertTrue(server.noShellStarted())
    }

    @Test
    fun denialWithAControlPlaneMessageClosesAsApprovalDenied() = withCheckMode { server ->
        val (_, events) = waitingForApproval(server)

        server.heldLogin().deny("Access request was denied by an administrator.\n")

        assertEquals(CloseReason.ApprovalDenied, events.next<SessionEvent.Closed>().reason)
        events.awaitEnd()
    }

    @Test
    fun approvalCheckTimingOutOnTailscaleClosesAsApprovalExpired() = withCheckMode { server ->
        val (_, events) = waitingForApproval(server)

        server.heldLogin().deny("tailscale: failed to fetch next SSH action\n")

        assertEquals(CloseReason.ApprovalExpired, events.next<SessionEvent.Closed>().reason)
        events.awaitEnd()
    }

    @Test
    fun aSecondBannerWithAnotherApprovalUrlRequiresThatApproval() = withCheckMode { server ->
        val (_, events) = waitingForApproval(server)
        val held = server.heldLogin()

        held.sendBanner("# Tailscale SSH requires an additional check.\n# To authenticate, visit: $SECOND_APPROVAL_URL\n")

        assertEquals(SessionEvent.ApprovalRequired(SECOND_APPROVAL_URL), events.next<SessionEvent.ApprovalRequired>())
        held.grant()
        events.next<SessionEvent.Connected>()
        events.cancel()
    }

    @Test
    fun aDropWithoutABannerAfterASecondApprovalIsADroppedSession() = withCheckMode { server ->
        val (_, events) = waitingForApproval(server)
        val held = server.heldLogin()
        held.sendBanner("# Tailscale SSH requires an additional check.\n# To authenticate, visit: $SECOND_APPROVAL_URL\n")
        assertEquals(SessionEvent.ApprovalRequired(SECOND_APPROVAL_URL), events.next<SessionEvent.ApprovalRequired>())

        held.drop()

        val reason = events.next<SessionEvent.Closed>().reason
        assertTrue("Expected a dropped Session but got $reason", reason is CloseReason.Dropped)
        events.awaitEnd()
    }

    @Test
    fun aBannerWithAnApprovalUrlBeforeTheTransportClosesEndsAsApprovalDenied() = withCheckMode { server ->
        val (_, events) = waitingForApproval(server)

        server.heldLogin().deny("Access denied. Ask again at $SECOND_APPROVAL_URL\n")

        assertEquals(CloseReason.ApprovalDenied, events.next<SessionEvent.Closed>().reason)
        events.awaitEnd()
    }

    @Test
    fun aBannerWithAnApprovalUrlBeforeARefusalEndsAsApprovalDenied() = withCheckMode { server ->
        val (_, events) = waitingForApproval(server)

        server.heldLogin().refuse("Access denied. Ask again at $SECOND_APPROVAL_URL\n")

        assertEquals(CloseReason.ApprovalDenied, events.next<SessionEvent.Closed>().reason)
        events.awaitEnd()
        assertEquals(listOf(AuthAttempt("macuser", "none")), server.authAttempts)
    }

    @Test
    fun aDropWithoutABannerWhileWaitingIsADroppedSession() = withCheckMode { server ->
        val (_, events) = waitingForApproval(server)

        server.heldLogin().drop()

        val reason = events.next<SessionEvent.Closed>().reason
        assertTrue("Expected a dropped Session but got $reason", reason is CloseReason.Dropped)
        events.awaitEnd()
    }

    @Test
    fun approvalNotGrantedInTimeClosesAsApprovalExpired() = withCheckMode { server ->
        val connector = SshSessionConnector(resolver = FakeTailnet.default.resolver, dial = FakeTailnet.default.dial, port = server.port, approvalTimeout = 2.seconds)
        val (_, events) = waitingForApproval(server, connector)
        val held = server.heldLogin()

        assertEquals(CloseReason.ApprovalExpired, events.next<SessionEvent.Closed>().reason)
        events.awaitEnd()
        held.awaitClientGone(HANG_BOUND)
    }

    @Test
    fun defaultWaitCoversTailscaleCheckMode() {
        assertTrue(SshSessionConnector.DEFAULT_APPROVAL_TIMEOUT >= 30.minutes)
    }

    @Test
    fun approvalUrlIsFoundInOtherWordings() {
        val banners = mapOf(
            "Visit $APPROVAL_URL to approve." to APPROVAL_URL,
            "Approve at <$APPROVAL_URL>\r\n" to APPROVAL_URL,
            "(https://login.tailscale.com/a/xyz?ref=ssh), then wait" to "https://login.tailscale.com/a/xyz?ref=ssh",
            "https://login.tailscale.com/admin/machines/approve/abc123" to
                "https://login.tailscale.com/admin/machines/approve/abc123",
        )
        for ((banner, expected) in banners) {
            assertEquals("Banner: $banner", SessionEvent.ApprovalRequired(expected), firstEventAfterLogin(banner))
        }
    }

    @Test
    fun bannerWithoutAnApprovalUrlDoesNotRequireApproval() {
        val banners = listOf(
            "Welcome to this Machine.\n",
            "http://login.tailscale.com/a/abcdef1234567890",
            "https://login.tailscale.com.evil.example/a/abcdef1234567890",
            "https://evil.example/login.tailscale.com/a/abcdef1234567890",
            "https://login.tailscale.com@evil.example/a/abcdef1234567890",
            "https://evil.example@login.tailscale.com/a/abcdef1234567890",
            "https://login.tailscale.com:8443/a/abcdef1234567890",
            "https://tailscale.com/a/abcdef1234567890",
            "https://login.tailscale.com/a/\u001b]8;;https://evil.example\u0007x",
            "intent://login.tailscale.com/a/abcdef1234567890#Intent;scheme=https;end",
        )
        for (banner in banners) {
            assertEquals("Banner: $banner", SessionEvent.Connected, firstEventAfterLogin(banner))
        }
    }

    @Test
    fun approvalRequiredCannotCarryAnotherUrl() {
        for (url in listOf("https://evil.example/a/x", "http://login.tailscale.com/a/x", "$APPROVAL_URL extra")) {
            assertThrows(IllegalArgumentException::class.java) { SessionEvent.ApprovalRequired(url) }
        }
    }

    /** Opens a Session whose login gets [banner] and is then granted; returns the first event after the host key. */
    private fun firstEventAfterLogin(banner: String): SessionEvent = runBlocking {
        FakeTailscaleSshServer(acceptedUsers = emptySet(), checkModeBanners = mapOf("macuser" to banner)).use { server ->
            val session = SshSessionConnector(resolver = FakeTailnet.default.resolver, dial = FakeTailnet.default.dial, port = server.port).open(Machine(server.host, "macuser"))
            try {
                val events = EventProbe(session, this)
                events.next<SessionEvent.HostKeyReceived>()
                session.acceptHostKey()
                server.heldLogin().grant()
                events.nextAny().also { events.cancel() }
            } finally {
                session.close()
            }
        }
    }

    private suspend fun CoroutineScope.waitingForApproval(
        server: FakeTailscaleSshServer,
        connector: SshSessionConnector = SshSessionConnector(resolver = FakeTailnet.default.resolver, dial = FakeTailnet.default.dial, port = server.port),
    ): Pair<Session, EventProbe> {
        val session = connector.open(Machine(server.host, "macuser"))
        val events = EventProbe(session, this)
        events.next<SessionEvent.HostKeyReceived>()
        session.acceptHostKey()
        events.next<SessionEvent.ApprovalRequired>()
        return session to events
    }

    private fun withCheckMode(test: suspend CoroutineScope.(FakeTailscaleSshServer) -> Unit) = runBlocking {
        FakeTailscaleSshServer(
            acceptedUsers = setOf("alex"),
            checkModeBanners = mapOf("macuser" to CHECK_MODE_BANNER),
        ).use { test(it) }
    }
}

/** The login the server holds, awaited with [HANG_BOUND] so a loaded machine only makes it late. */
private fun FakeTailscaleSshServer.heldLogin(): HeldLogin = awaitHeldLogin(HANG_BOUND)
