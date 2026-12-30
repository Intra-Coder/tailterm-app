package tech.intrador.tailterm.files

import java.io.File
import java.net.InetAddress
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import tech.intrador.tailterm.InMemoryHostKeyStore
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.fakessh.AuthAttempt
import tech.intrador.tailterm.fakessh.FakeTailscaleSshServer
import tech.intrador.tailterm.session.CloseReason
import tech.intrador.tailterm.session.EventProbe
import tech.intrador.tailterm.session.FakeTailnet
import tech.intrador.tailterm.session.HostKey
import tech.intrador.tailterm.session.SessionEvent
import tech.intrador.tailterm.session.SshSessionConnector
import tech.intrador.tailterm.session.VpnRoute

private const val APPROVAL_URL = "https://login.tailscale.com/a/abcdef1234567890"
private const val CHECK_MODE_BANNER =
    "# Tailscale SSH requires an additional check.\n# To authenticate, visit: $APPROVAL_URL\n"

/**
 * Opening the file browser in every access case a Session handles: check-mode Approval,
 * first-use host key, VPN off, refused logins and a Machine that does not serve files. Only
 * through the Remote files seam.
 */
class RemoteFilesAccessTest {
    @get:Rule
    val temporary = TemporaryFolder()

    private lateinit var root: File
    private val hostKeys = InMemoryHostKeyStore()
    private val servers = mutableListOf<FakeTailscaleSshServer>()

    @Before
    fun createHome() {
        root = temporary.newFolder("home")
    }

    @After
    fun stopServers() {
        servers.forEach { it.close() }
    }

    private fun server(
        checkMode: Boolean = false,
        refusalBanner: String? = null,
        acceptedUsers: Set<String> = setOf("alex"),
        sftp: Boolean = true,
    ) = FakeTailscaleSshServer(
        acceptedUsers = acceptedUsers,
        sftpRoot = if (sftp) root.toPath() else null,
        checkModeBanners = if (checkMode) mapOf("alex" to CHECK_MODE_BANNER) else emptyMap(),
        refusalBanners = refusalBanner?.let { mapOf("alex" to it) } ?: emptyMap(),
    ).also { servers += it }

    private fun connector(
        server: FakeTailscaleSshServer,
        tailnet: FakeTailnet = FakeTailnet.default,
        route: VpnRoute = VpnRoute.Unknown,
    ) = RemoteFilesConnector(
        port = server.port,
        resolver = tailnet.resolver,
        dial = tailnet.dial,
        hostKeys = hostKeys,
        routeObservation = { route },
    )

    /** Sessions sharing the file browser's remembered host keys, as the app wires them. */
    private fun sessions(server: FakeTailscaleSshServer) = SshSessionConnector(
        port = server.port,
        resolver = FakeTailnet.default.resolver,
        dial = FakeTailnet.default.dial,
        hostKeys = hostKeys,
    )

    private fun pinned(server: FakeTailscaleSshServer) =
        Machine(server.host, loginUser = "alex", name = "pine", hostKeys = listOf(server.hostKeyLine))

    private fun manual(server: FakeTailscaleSshServer) =
        Machine(server.host, loginUser = "alex", name = "homelab", manual = true)

    @Test
    fun anApprovalIsReportedAndTheHomeFolderIsListedOnceGranted() = runBlocking {
        File(root, "notes.md").writeText("hello")
        val checking = server(checkMode = true)
        val urls = LinkedBlockingQueue<String>()

        val opening = async(Dispatchers.IO) {
            connector(checking).open(pinned(checking), approvalAccess = ApprovalAccess.Wait { urls += it })
        }
        assertEquals(APPROVAL_URL, urls.poll(5, TimeUnit.SECONDS))
        checking.awaitHeldLogin().grant()

        val files = (withTimeout(10_000) { opening.await() } as RemoteFilesOpenResult.Opened).files
        try {
            assertEquals(listOf("notes.md"), files.list(files.home()).map { it.name })
            assertEquals(listOf(AuthAttempt("alex", "none")), checking.authAttempts)
        } finally {
            files.close()
        }
    }

    @Test
    fun cancellingWhileWaitingForTheApprovalClosesTheConnection() = runBlocking {
        val checking = server(checkMode = true)
        val required = CompletableDeferred<String>()

        val opening = async(Dispatchers.IO) {
            connector(checking).open(pinned(checking), approvalAccess = ApprovalAccess.Wait { required.complete(it) })
        }
        withTimeout(5_000) { required.await() }
        val held = checking.awaitHeldLogin()

        opening.cancel()

        held.awaitClientGone()
        assertTrue(opening.isCancelled)
    }

    @Test
    fun aDeniedApprovalFailsAsApprovalDenied() = runBlocking {
        val checking = server(checkMode = true)
        val opening = async(Dispatchers.IO) {
            connector(checking).open(pinned(checking), approvalAccess = ApprovalAccess.Wait())
        }

        checking.awaitHeldLogin().deny("tailscale: access denied")

        assertEquals(RemoteFilesOpenResult.Failed(CloseReason.ApprovalDenied), withTimeout(10_000) { opening.await() })
    }

    @Test
    fun anApprovalThatTimesOutOnTailscaleFailsAsApprovalExpired() = runBlocking {
        val checking = server(checkMode = true)
        val opening = async(Dispatchers.IO) {
            connector(checking).open(pinned(checking), approvalAccess = ApprovalAccess.Wait())
        }

        checking.awaitHeldLogin().deny("tailscale: failed to fetch next SSH action\n")

        assertEquals(RemoteFilesOpenResult.Failed(CloseReason.ApprovalExpired), withTimeout(10_000) { opening.await() })
    }

    @Test
    fun aFirstUseKeyConfirmedOnceIsRememberedAndNotAskedAgain() = runBlocking {
        val machine = server()
        val shown = mutableListOf<HostKey>()
        val asking = HostKeyAccess.Confirm { shown += it; true }

        (connector(machine).open(manual(machine), asking) as RemoteFilesOpenResult.Opened).files.close()
        (connector(machine).open(manual(machine), asking) as RemoteFilesOpenResult.Opened).files.close()

        assertEquals(listOf(machine.hostKeyFingerprint), shown.map { it.fingerprint })
        assertEquals(listOf(machine.hostKeyLine), hostKeys.remembered("homelab"))
    }

    @Test
    fun aKeyConfirmedInTheFileBrowserIsUsedByLaterSessionsWithoutAsking() = runBlocking<Unit> {
        val machine = server()
        (connector(machine).open(manual(machine), HostKeyAccess.Confirm { true }) as RemoteFilesOpenResult.Opened).files.close()

        val session = sessions(machine).open(manual(machine))
        val events = EventProbe(session, this)
        try {
            events.next<SessionEvent.Connected>()
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun aKeyConfirmedInASessionIsUsedByLaterFileBrowsersWithoutAsking() = runBlocking {
        val machine = server()
        val session = sessions(machine).open(manual(machine))
        val events = EventProbe(session, this)
        events.next<SessionEvent.HostKeyReceived>()
        session.acceptHostKey()
        events.next<SessionEvent.Connected>()
        session.close()
        events.cancel()

        val result = connector(machine).open(manual(machine), HostKeyAccess.Confirm { throw AssertionError("Asked again for $it") })

        (result as RemoteFilesOpenResult.Opened).files.close()
    }

    @Test
    fun aRememberedKeyIsEnforcedWhenTheMachinePresentsAnotherOne() = runBlocking {
        val machine = server()
        val asked = mutableListOf<HostKey>()
        (connector(machine).open(manual(machine), HostKeyAccess.Confirm { true }) as RemoteFilesOpenResult.Opened).files.close()
        machine.changeHostKey(FakeTailscaleSshServer.generateHostKey())
        val reported = mutableListOf<HostKey>()

        val result = connector(machine).open(
            manual(machine),
            HostKeyAccess.Confirm { asked += it; true },
            onHostKeyMismatch = { reported += it },
        )

        assertEquals(RemoteFilesOpenResult.Failed(CloseReason.HostKeyMismatch(reported.single())), result)
        assertEquals(machine.hostKeyFingerprint, reported.single().fingerprint)
        assertEquals(emptyList<HostKey>(), asked)
        assertEquals(listOf(AuthAttempt("alex", "none")), machine.authAttempts)
    }

    @Test
    fun aDeclinedFirstUseKeyMakesNoLoginAndIsAskedAgainNextTime() = runBlocking {
        val machine = server()
        var asked = 0

        val declined = connector(machine).open(manual(machine), HostKeyAccess.Confirm { asked++; false })
        val again = connector(machine).open(manual(machine), HostKeyAccess.Confirm { asked++; false })

        assertEquals(RemoteFilesOpenResult.Failed(CloseReason.HostKeyDeclined), declined)
        assertEquals(RemoteFilesOpenResult.Failed(CloseReason.HostKeyDeclined), again)
        assertEquals(2, asked)
        assertEquals(emptyList<String>(), hostKeys.remembered("homelab"))
        assertEquals(emptyList<AuthAttempt>(), machine.authAttempts)
    }

    @Test
    fun withNoTailnetRouteTheOpeningFailsAsVpnOffWithoutConnecting() = runBlocking {
        val machine = server()
        val offline = FakeTailnet(answer = { emptyList<InetAddress>() })

        val result = connector(machine, offline, VpnRoute.Absent).open(pinned(machine))

        assertEquals(RemoteFilesOpenResult.Failed(CloseReason.VpnOff), result)
        assertEquals(emptyList<InetAddress>(), offline.dialed)
        assertEquals(emptyList<AuthAttempt>(), machine.authAttempts)
    }

    @Test
    fun aMachineThatCannotBeReachedWithoutARouteIsVpnOff() = runBlocking {
        val machine = server()
        val stopped = pinned(machine)
        val port = machine.port
        machine.close()

        val result = RemoteFilesConnector(
            port = port,
            resolver = FakeTailnet.default.resolver,
            dial = FakeTailnet.default.dial,
            hostKeys = hostKeys,
            routeObservation = { VpnRoute.Absent },
        ).open(stopped)

        assertEquals(RemoteFilesOpenResult.Failed(CloseReason.VpnOff), result)
    }

    @Test
    fun aLoginThePolicyDeniesFailsAsPolicyDenied() = assertRefusal(
        server(refusalBanner = "tailscale: tailnet policy does not permit you to SSH as user \"alex\"\n"),
        CloseReason.PolicyDenied,
    )

    @Test
    fun aLoginUserThatDoesNotExistFailsAsUnknownLoginUser() = assertRefusal(
        server(refusalBanner = "tailscale: failed to look up local user \"alex\" \n"),
        CloseReason.UnknownLoginUser,
    )

    @Test
    fun aRefusedLoginFailsAsLoginRefused() = assertRefusal(
        server(acceptedUsers = emptySet()),
        CloseReason.LoginRefused,
    )

    @Test
    fun aMachineThatRefusesTheSftpSubsystemDoesNotServeFiles() = runBlocking<Unit> {
        val noSftp = server(sftp = false)

        val result = connector(noSftp).open(pinned(noSftp))

        assertEquals(RemoteFilesOpenResult.SftpUnavailable, result)
        assertEquals(listOf(AuthAttempt("alex", "none")), noSftp.authAttempts)
    }

    @Test
    fun aKeyChangedAtAReExchangeWhileBrowsingIsAMismatch() = runBlocking {
        val machine = server()
        val reported = mutableListOf<HostKey>()
        val files = (connector(machine).open(pinned(machine), onHostKeyMismatch = { reported += it }) as RemoteFilesOpenResult.Opened).files
        try {
            files.list(files.home())

            machine.changeHostKey(FakeTailscaleSshServer.generateHostKey())
            machine.rekey()

            val error = withTimeout(10_000) { failureOf { files.list(files.home()) } }
            assertEquals(RemoteFilesError.HostKeyMismatch(reported.single()), error)
            assertEquals(machine.hostKeyFingerprint, reported.single().fingerprint)
        } finally {
            files.close()
        }
    }

    private fun assertRefusal(machine: FakeTailscaleSshServer, expected: CloseReason) = runBlocking {
        val result = connector(machine).open(pinned(machine))

        assertEquals(RemoteFilesOpenResult.Failed(expected), result)
        assertEquals(listOf(AuthAttempt("alex", "none")), machine.authAttempts)
    }

    /** Lists until the connection is seen broken; the re-exchange runs asynchronously. */
    private suspend fun failureOf(block: suspend () -> Unit): RemoteFilesError {
        while (true) {
            try {
                block()
            } catch (e: RemoteFilesException) {
                return e.error
            }
            kotlinx.coroutines.delay(50)
        }
    }
}
