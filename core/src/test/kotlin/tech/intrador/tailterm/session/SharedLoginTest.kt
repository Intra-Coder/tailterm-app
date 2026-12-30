package tech.intrador.tailterm.session

import java.util.concurrent.CopyOnWriteArrayList
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import tech.intrador.tailterm.InMemoryHostKeyStore
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.fakessh.AuthAttempt
import tech.intrador.tailterm.fakessh.FakeTailscaleSshServer

/**
 * The credential-free login through the Session connector, used without a terminal: it ends in a
 * logged-in connection on which the caller opens the channels it needs, or in a close reason.
 */
class SharedLoginTest {
    private val hostKeys = InMemoryHostKeyStore()
    private val server = FakeTailscaleSshServer(commandOutputs = mapOf("hostname" to "pine\n", "whoami" to "alex\n"))

    @After
    fun stopServer() = server.close()

    private fun connector(target: FakeTailscaleSshServer = server) = SshSessionConnector(
        resolver = FakeTailnet.default.resolver,
        dial = FakeTailnet.default.dial,
        port = target.port,
        hostKeys = hostKeys,
    )

    /** A Machine Tailscale publishes [server]'s key for. */
    private fun pinned(target: FakeTailscaleSshServer = server) =
        Machine(target.host, name = "pine", hostKeys = listOf(target.hostKeyLine))

    /** For a Machine with pins: the owner must never be asked. */
    private val neverAsked = FirstContact.AskOwner { throw AssertionError("The owner was asked about $it") }

    @Test
    fun oneLoginServesSeveralCommandsWithoutATerminal() = runBlocking {
        val login = (connector().logIn(pinned(), neverAsked) as LoginResult.LoggedIn).login
        try {
            assertEquals(CommandResult.Completed(0, "pine\n"), login.runCommand("hostname"))
            assertEquals(CommandResult.Completed(0, "alex\n"), login.runCommand("whoami"))
        } finally {
            login.close()
        }
        assertEquals(listOf(AuthAttempt("alex", "none")), server.authAttempts)
    }

    @Test
    fun aMachineWithNoPinsIsConfirmedByTheOwnerBeforeAnyLoginAndRemembered() = runBlocking {
        val shown = CopyOnWriteArrayList<HostKey>()
        val attemptsWhenShown = CopyOnWriteArrayList<List<AuthAttempt>>()
        val askOwner = FirstContact.AskOwner { key ->
            shown += key
            attemptsWhenShown += server.authAttempts
            true
        }

        val result = connector().logIn(Machine(server.host, name = "homelab", manual = true), askOwner)

        (result as LoginResult.LoggedIn).login.close()
        assertEquals(listOf(server.hostKeyFingerprint), shown.map { it.fingerprint })
        assertEquals(listOf(emptyList<AuthAttempt>()), attemptsWhenShown)
        assertEquals(listOf(server.hostKeyLine), hostKeys.remembered("homelab"))
        assertEquals(listOf(AuthAttempt("alex", "none")), server.authAttempts)
    }

    @Test
    fun aDeclinedKeyEndsTheLoginWithoutAttemptOrMemory() = runBlocking {
        val result = connector().logIn(Machine(server.host, name = "homelab", manual = true), FirstContact.AskOwner { false })

        assertEquals(LoginResult.Failed(CloseReason.HostKeyDeclined), result)
        assertEquals(emptyList<AuthAttempt>(), server.authAttempts)
        assertEquals(emptyList<String>(), hostKeys.remembered("homelab"))
    }

    @Test
    fun aSeedOnFirstContactIsTrustedWithoutAskingAndRemembered() = runBlocking {
        val result = connector().logIn(Machine(server.host, name = "acorn"), FirstContact.Trust)

        (result as LoginResult.LoggedIn).login.close()
        assertEquals(listOf(server.hostKeyLine), hostKeys.remembered("acorn"))
    }

    @Test
    fun aKeyMatchingNoPinIsReportedAndEndsTheLoginBeforeAnyAttempt() = runBlocking {
        val published = FakeTailscaleSshServer.hostKeyLine(FakeTailscaleSshServer.generateHostKey())
        val reported = CopyOnWriteArrayList<HostKey>()

        val result = connector().logIn(
            Machine(server.host, name = "pine", hostKeys = listOf(published)),
            neverAsked,
            onHostKeyMismatch = { reported += it },
        )

        assertEquals(listOf(server.hostKeyFingerprint), reported.map { it.fingerprint })
        assertEquals(LoginResult.Failed(CloseReason.HostKeyMismatch(reported.single())), result)
        assertEquals(emptyList<AuthAttempt>(), server.authAttempts)
    }

    @Test
    fun aKeyChangedAtARekeyEndsAChannelOfTheLoginAsMismatch() = runBlocking {
        val reported = CopyOnWriteArrayList<HostKey>()
        val login = (connector().logIn(pinned(), neverAsked, onHostKeyMismatch = { reported += it }) as LoginResult.LoggedIn).login
        try {
            val command = async(Dispatchers.IO) { login.runCommand("sleep 60") }
            server.awaitShell()

            server.changeHostKey(FakeTailscaleSshServer.generateHostKey())
            server.rekey()

            val reason = login.closeReason((command.await() as CommandResult.Failed).reason)
            assertEquals(listOf(server.hostKeyFingerprint), reported.map { it.fingerprint })
            assertEquals(CloseReason.HostKeyMismatch(reported.single()), reason)
        } finally {
            login.close()
        }
    }

    @Test
    fun anApprovalIsReportedAndTheLoginCompletesOnceGranted() = runBlocking {
        val url = "https://login.tailscale.com/a/abcdef1234567890"
        FakeTailscaleSshServer(
            commandOutputs = mapOf("hostname" to "acorn\n"),
            checkModeBanners = mapOf("macuser" to "# To authenticate, visit: $url\n"),
        ).use { checking ->
            val reported = CopyOnWriteArrayList<String>()
            val login = async(Dispatchers.IO) {
                connector(checking).logIn(
                    Machine(checking.host, "macuser", name = "acorn", hostKeys = listOf(checking.hostKeyLine)),
                    neverAsked,
                    onApprovalRequired = { reported += it },
                )
            }

            checking.awaitHeldLogin().grant()

            val loggedIn = (login.await() as LoginResult.LoggedIn).login
            try {
                assertEquals(listOf(url), reported)
                assertEquals(CommandResult.Completed(0, "acorn\n"), loggedIn.runCommand("hostname"))
            } finally {
                loggedIn.close()
            }
        }
    }

    @Test
    fun aDeniedApprovalEndsTheLoginAsApprovalDenied() = runBlocking {
        FakeTailscaleSshServer(
            checkModeBanners = mapOf("macuser" to "# To authenticate, visit: https://login.tailscale.com/a/abcdef1234567890\n"),
        ).use { checking ->
            val login = async(Dispatchers.IO) {
                connector(checking).logIn(Machine(checking.host, "macuser", name = "acorn", hostKeys = listOf(checking.hostKeyLine)), neverAsked)
            }

            checking.awaitHeldLogin().deny("tailscale: access denied")

            assertEquals(LoginResult.Failed(CloseReason.ApprovalDenied), login.await())
        }
    }

    @Test
    fun aRefusedLoginTriesNoOtherMethod() = runBlocking {
        FakeTailscaleSshServer(acceptedUsers = emptySet()).use { refusing ->
            val result = connector(refusing).logIn(pinned(refusing), neverAsked)

            assertEquals(LoginResult.Failed(CloseReason.LoginRefused), result)
            assertEquals(listOf(AuthAttempt("alex", "none")), refusing.authAttempts)
        }
    }

    @Test
    fun aPolicyRefusalEndsTheLoginAsPolicyDenied() = runBlocking {
        val banner = "tailscale: tailnet policy does not permit you to SSH as user \"alex\"\n"
        FakeTailscaleSshServer(refusalBanners = mapOf("alex" to banner)).use { refusing ->
            assertEquals(LoginResult.Failed(CloseReason.PolicyDenied), connector(refusing).logIn(pinned(refusing), neverAsked))
        }
    }

    @Test
    fun withoutATailnetRouteAnUnreachableMachineIsVpnOff() = runBlocking {
        val machine = pinned()
        server.close()
        val connector = SshSessionConnector(
            resolver = FakeTailnet.default.resolver,
            dial = FakeTailnet.default.dial,
            port = server.port,
            routeObservation = { VpnRoute.Absent },
        )

        assertEquals(LoginResult.Failed(CloseReason.VpnOff), connector.logIn(machine, neverAsked))
    }

    @Test
    fun aNameOutsideTheTailnetIsRefusedBeforeAnyConnection() = runBlocking {
        val tailnet = FakeTailnet { listOf(java.net.InetAddress.getByName("203.0.113.7")) }
        val connector = SshSessionConnector(
            resolver = tailnet.resolver,
            dial = tailnet.dial,
            port = server.port,
            routeObservation = { VpnRoute.Present },
        )

        assertEquals(LoginResult.Failed(CloseReason.OutsideTailnet), connector.logIn(pinned(), neverAsked))
        assertTrue(tailnet.dialed.isEmpty())
    }
}
