package tech.intrador.tailterm

import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import tech.intrador.tailterm.fakessh.AuthAttempt
import tech.intrador.tailterm.fakessh.FakeTailscaleSshServer
import tech.intrador.tailterm.session.CloseReason
import tech.intrador.tailterm.session.FakeTailnet
import tech.intrador.tailterm.session.SessionEvent
import tech.intrador.tailterm.session.SshSessionConnector

/**
 * Trust on first use for a manually added Machine through the Session connector,
 * against a fake Tailscale SSH server on 127.0.0.1. [hostKeys] stands in for the phone's
 * remembered keys and outlives every connector built on it, as across app restarts.
 */
class ManualMachineTrustTest {
    private val hostKeys = InMemoryHostKeyStore()
    private val server = FakeTailscaleSshServer()

    @After
    fun stopServer() = server.close()

    /** The manual Machine "homelab", served by [server]. */
    private val homelab = Machine(server.host, name = "homelab", manual = true)

    private fun connector() = SshSessionConnector(resolver = FakeTailnet.default.resolver, dial = FakeTailnet.default.dial, port = server.port, hostKeys = hostKeys)

    @Test
    fun confirmingTheFirstKeyConnectsAndRemembersOnlyThatPublicKey() = runBlocking {
        val session = connector().open(homelab)
        val events = Events(session, this)

        val shown = events.next<SessionEvent.HostKeyReceived>().hostKey
        assertEquals(server.hostKeyFingerprint, shown.fingerprint)
        assertEquals(emptyList<AuthAttempt>(), server.authAttempts)
        session.acceptHostKey()
        events.next<SessionEvent.Connected>()

        assertEquals(listOf(server.hostKeyLine), hostKeys.remembered("homelab"))
        session.close()
        events.cancel()
    }

    @Test
    fun laterSessionsProceedWithoutAPrompt() = runBlocking {
        val first = connector().open(homelab)
        val firstEvents = Events(first, this)
        firstEvents.next<SessionEvent.HostKeyReceived>()
        first.acceptHostKey()
        firstEvents.next<SessionEvent.Connected>()
        first.close()
        firstEvents.cancel()

        val second = connector().open(homelab)
        val secondEvents = Events(second, this)

        secondEvents.next<SessionEvent.Connected>()
        second.close()
        secondEvents.cancel()
    }

    @Test
    fun aDifferentKeyAfterConfirmationIsRefusedAsMismatchBeforeAnyLogin() = runBlocking {
        val first = connector().open(homelab)
        val firstEvents = Events(first, this)
        firstEvents.next<SessionEvent.HostKeyReceived>()
        first.acceptHostKey()
        firstEvents.next<SessionEvent.Connected>()
        first.close()
        firstEvents.cancel()
        val confirmed = server.hostKeyLine
        server.changeHostKey(FakeTailscaleSshServer.generateHostKey())
        val attemptsBefore = server.authAttempts

        val second = connector().open(homelab)
        val events = Events(second, this)

        val presented = events.next<SessionEvent.HostKeyMismatch>().hostKey
        assertEquals(CloseReason.HostKeyMismatch(presented), events.next<SessionEvent.Closed>().reason)
        events.awaitEnd()
        assertEquals(server.hostKeyFingerprint, presented.fingerprint)
        assertEquals(attemptsBefore, server.authAttempts)
        assertEquals(listOf(confirmed), hostKeys.remembered("homelab"))
    }

    @Test
    fun decliningClosesWithoutLoginAndRemembersNothing() = runBlocking {
        val session = connector().open(homelab)
        val events = Events(session, this)
        events.next<SessionEvent.HostKeyReceived>()

        session.declineHostKey()

        assertEquals(CloseReason.HostKeyDeclined, events.next<SessionEvent.Closed>().reason)
        events.awaitEnd()
        assertEquals(emptyList<AuthAttempt>(), server.authAttempts)
        assertTrue(server.noShellStarted())
        assertEquals(emptyList<String>(), hostKeys.remembered("homelab"))

        val again = connector().open(homelab)
        val againEvents = Events(again, this)
        againEvents.next<SessionEvent.HostKeyReceived>()
        again.close()
        againEvents.cancel()
    }
}
