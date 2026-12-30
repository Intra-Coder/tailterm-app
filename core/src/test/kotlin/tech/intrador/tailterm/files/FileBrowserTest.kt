package tech.intrador.tailterm.files

import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.nio.file.Path
import java.nio.file.attribute.PosixFilePermissions
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.coroutines.CoroutineContext
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import org.apache.sshd.server.session.ServerSession
import org.apache.sshd.sftp.common.SftpConstants
import org.apache.sshd.sftp.server.AbstractSftpEventListenerAdapter
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assume.assumeFalse
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import tech.intrador.tailterm.InMemoryHostKeyStore
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.fakessh.AuthAttempt
import tech.intrador.tailterm.fakessh.FakeTailscaleSshServer
import tech.intrador.tailterm.session.CloseReason
import tech.intrador.tailterm.session.FakeTailnet

class FileBrowserTest {
    @get:Rule
    val temporary = TemporaryFolder()

    private val hostKeys = InMemoryHostKeyStore()
    private val servers = mutableListOf<FakeTailscaleSshServer>()

    @Before
    fun createHome() {
        temporary.newFolder("home")
    }

    @After
    fun stopServers() {
        servers.forEach { it.close() }
    }

    @Test
    fun openingAMachineListsTheLoginUsersHome() = runBlocking {
        homeFile("notes.md").writeText("hello")
        val machine = server()
        val browser = browser(machine)
        browser.dispatch(FileBrowserEvent.Start)
        val home = browser.awaitState { !it.loading }

        assertEquals("lab", home.machine.name)
        assertEquals("/home", home.path)
        assertEquals(listOf("notes.md"), home.entries.map { it.name })
        assertEquals(listOf(AuthAttempt("alex", "none")), machine.authAttempts)
    }

    @Test
    fun acceptingAFirstUseKeyRemembersItAndOpensTheListing() = runBlocking {
        val machine = server()
        val browser = browser(machine, manual = true)
        browser.dispatch(FileBrowserEvent.Start)
        val prompt = browser.awaitState { it.hostKeyToConfirm != null }

        assertEquals(machine.hostKeyFingerprint, prompt.hostKeyToConfirm?.fingerprint)
        assertEquals(emptyList<AuthAttempt>(), machine.authAttempts)
        browser.dispatch(FileBrowserEvent.AcceptHostKey)

        val home = browser.awaitState { !it.loading }
        assertEquals("/home", home.path)
        assertEquals(null, home.hostKeyToConfirm)
        assertEquals(listOf(machine.hostKeyLine), hostKeys.remembered("lab"))
        assertEquals(listOf(AuthAttempt("alex", "none")), machine.authAttempts)
    }

    @Test
    fun decliningAFirstUseKeyEndsTheAttemptWithoutLoggingInOrRememberingIt() = runBlocking {
        val machine = server()
        val browser = browser(machine, manual = true)
        browser.dispatch(FileBrowserEvent.Start)
        browser.awaitState { it.hostKeyToConfirm != null }
        browser.dispatch(FileBrowserEvent.DeclineHostKey)

        val declined = browser.awaitState { !it.loading }
        assertEquals(FilesAccessProblem.Login(CloseReason.HostKeyDeclined), declined.accessProblem)
        assertEquals(null, declined.hostKeyToConfirm)
        assertEquals(emptyList<String>(), hostKeys.remembered("lab"))
        assertEquals(emptyList<AuthAttempt>(), machine.authAttempts)
    }

    @Test
    fun aChangedHostKeyEndsBrowsingAndIdentifiesTheRequestedFolder() = runBlocking {
        homeFile("docs").mkdir()
        val machine = server()
        val browser = browser(machine)
        val home = browser.openHome()

        machine.changeHostKey(FakeTailscaleSshServer.generateHostKey())
        machine.rekey()
        withContext(Dispatchers.IO) { machine.awaitSftpSessionClosed(15.seconds) }
        browser.dispatch(FileBrowserEvent.Open(home.entries.single()))

        val failed = browser.awaitState { !it.loading }
        val mismatch = (failed.accessProblem as FilesAccessProblem.Login).reason as CloseReason.HostKeyMismatch
        assertEquals(machine.hostKeyFingerprint, mismatch.presented.fingerprint)
        assertEquals(FileBrowserTarget("/home/docs", FileBrowserTargetKind.FOLDER), failed.accessTarget)
        assertEquals(home.path, failed.path)
        assertEquals(null, failed.hostKeyToConfirm)
        assertFalse(browser.dispatch(FileBrowserEvent.RetryListing))
        assertEquals(listOf(AuthAttempt("alex", "none")), machine.authAttempts)
    }

    @Test
    fun openingTheApprovalAndGrantingItContinuesTheSameLogin() = runBlocking {
        homeFile("notes.md").writeText("hello")
        val machine = server(approvalRequired = true)
        val browser = browser(machine)

        browser.dispatch(FileBrowserEvent.Start)
        val waiting = browser.awaitState { it.approval != null }
        assertEquals(FilesApproval(APPROVAL_URL), waiting.approval)
        assertEquals("", waiting.path)

        browser.dispatch(FileBrowserEvent.ApprovalOpened)
        assertEquals(FilesApproval(APPROVAL_URL, browserOpened = true), browser.state.value.approval)
        machine.awaitHeldLogin(15.seconds).grant()

        val home = browser.awaitState { !it.loading }
        assertEquals(null, home.approval)
        assertEquals(listOf("notes.md"), home.entries.map { it.name })
        assertEquals(listOf(AuthAttempt("alex", "none")), machine.authAttempts)
    }

    @Test
    fun leavingWhileWaitingForApprovalEndsTheLogin() = runBlocking {
        val machine = server(approvalRequired = true)
        val browser = browser(machine)
        browser.dispatch(FileBrowserEvent.Start)
        browser.awaitState { it.approval != null }
        val login = machine.awaitHeldLogin(15.seconds)

        browser.dispatch(FileBrowserEvent.Close)

        assertEquals(null, browser.state.value.approval)
        withContext(Dispatchers.IO) { login.awaitClientGone(15.seconds) }
    }

    @Test
    fun aRefusedLoginShowsTheSameReasonAsASession() = runBlocking {
        val machine = server(acceptedUsers = emptySet())
        val browser = browser(machine)

        browser.dispatch(FileBrowserEvent.Start)

        val failed = browser.awaitState { !it.loading }
        assertEquals(FilesAccessProblem.Login(CloseReason.LoginRefused), failed.accessProblem)
        assertEquals(listOf(AuthAttempt("alex", "none")), machine.authAttempts)
    }

    @Test
    fun aMachineWithoutSftpShowsThatFilesAreUnavailable() = runBlocking {
        val browser = browser(server(sftp = false))

        browser.dispatch(FileBrowserEvent.Start)

        val failed = browser.awaitState { !it.loading }
        assertEquals(FilesAccessProblem.SftpUnavailable, failed.accessProblem)
    }

    @Test
    fun openingAFolderShowsItsListing() = runBlocking {
        homeFile("docs").mkdir()
        homeFile("docs/readme.md").writeText("hello")
        val browser = browser(server())
        val home = browser.openHome()

        browser.dispatch(FileBrowserEvent.Open(home.entries.single()))

        val folder = browser.awaitState { !it.loading }
        assertEquals("/home/docs", folder.path)
        assertEquals(listOf("readme.md"), folder.entries.map { it.name })
    }

    @Test
    fun openingALinkToAFolderShowsTheTargetListing() = runBlocking {
        homeFile("docs").mkdir()
        homeFile("docs/readme.md").writeText("hello")
        Files.createSymbolicLink(homeFile("docs-link").toPath(), Path.of("docs"))
        val browser = browser(server())
        val home = browser.openHome()

        browser.dispatch(FileBrowserEvent.Open(home.entries.single { it.name == "docs-link" }))

        val folder = browser.awaitState { !it.loading }
        assertEquals("/home/docs", folder.path)
        assertEquals(listOf("readme.md"), folder.entries.map { it.name })
    }

    @Test
    fun jumpingToATypedPathOpensTheFolder() = runBlocking {
        homeFile("docs/nested").mkdirs()
        homeFile("docs/nested/readme.md").writeText("hello")
        val browser = browser(server())
        browser.openHome()

        browser.dispatch(FileBrowserEvent.JumpTo("docs/nested"))

        val folder = browser.awaitState { !it.loading }
        assertEquals("/home/docs/nested", folder.path)
        assertEquals(listOf("readme.md"), folder.entries.map { it.name })
    }

    @Test
    fun aMissingTypedPathKeepsTheFolderAndListing() = runBlocking {
        homeFile("notes.md").writeText("hello")
        val browser = browser(server())
        val home = browser.openHome()

        browser.dispatch(FileBrowserEvent.JumpTo("missing"))

        val failed = browser.awaitState { !it.loading }
        assertEquals(RemoteFilesError.NotFound, failed.listingFailure?.error)
        assertEquals(home.path, failed.path)
        assertEquals(home.entries, failed.entries)
    }

    @Test
    fun aQueuedListingFailureCannotInterruptNewerNavigation() = runBlocking {
        homeFile("docs").mkdir()
        homeFile("docs/readme.md").writeText("hello")
        val heldListing = HeldListing()
        val machine = server(sftpListener = heldListing)
        withScheduledBrowser(machine) { browser, dispatcher ->
            browser.dispatch(FileBrowserEvent.Start)
            dispatcher.runUntil { !browser.state.value.loading }
            val home = browser.state.value
            assertEquals("/home", home.path)

            heldListing.hold()
            browser.dispatch(FileBrowserEvent.GoTo("/home/missing"))
            dispatcher.next().run()
            heldListing.release()
            // Wait for the fake's missing-folder reply to reach the browser dispatcher.
            val staleReply = dispatcher.next()
            browser.dispatch(FileBrowserEvent.GoTo("/home/docs"))
            staleReply.run()

            assertEquals(home.copy(loading = true), browser.state.value)
            dispatcher.runUntil { !browser.state.value.loading }
            val docs = browser.state.value
            assertEquals("/home/docs", docs.path)
            assertEquals(listOf("readme.md"), docs.entries.map { it.name })
            assertEquals(null, docs.listingFailure)
            assertEquals(listOf(AuthAttempt("alex", "none")), machine.authAttempts)
        }
        withContext(Dispatchers.IO) { machine.awaitSftpSessionClosed(10.seconds) }
    }

    @Test
    fun reconnectKeepsTheLastShownFolderWhenAnOlderListingIsQueued() = runBlocking {
        homeFile("docs").mkdir()
        val heldListing = HeldListing()
        val machine = server(sftpListener = heldListing)
        withScheduledBrowser(machine) { browser, dispatcher ->
            browser.dispatch(FileBrowserEvent.Start)
            dispatcher.runUntil { !browser.state.value.loading }
            val home = browser.state.value
            assertEquals("/home", home.path)
            val originalConnection = machine.sftpConnections.single()

            heldListing.hold()
            browser.dispatch(FileBrowserEvent.GoTo("/home/docs"))
            dispatcher.next().run()
            heldListing.release()
            val staleReply = dispatcher.next()

            browser.dispatch(FileBrowserEvent.Reconnect)
            browser.dispatch(FileBrowserEvent.Reconnect)
            // Start the replacement before letting the previous listing unwind.
            dispatcher.next().run()
            dispatcher.next().run()
            assertEquals(listOf(originalConnection), machine.sftpConnections)
            staleReply.run()

            assertEquals(home.copy(loading = true, connecting = true), browser.state.value)
            dispatcher.runUntil { !browser.state.value.loading }
            assertEquals(home, browser.state.value)
            assertEquals(listOf(AuthAttempt("alex", "none"), AuthAttempt("alex", "none")), machine.authAttempts)
            assertEquals(2, machine.sftpConnections.size)
            assertEquals(2, machine.sftpConnections.toSet().size)
            assertEquals(originalConnection, machine.sftpConnections.first())
            withContext(Dispatchers.IO) { machine.awaitSftpSessionClosed(10.seconds) }
        }
        withContext(Dispatchers.IO) { machine.awaitSftpSessionClosed(10.seconds) }
    }

    @Test
    fun aFolderTheLoginUserCannotReadLeavesThePreviousListing() = runBlocking {
        assumeFalse(System.getProperty("user.name") == "root")
        val restricted = homeFile("restricted").apply { mkdir() }.toPath()
        Files.setPosixFilePermissions(restricted, emptySet())
        try {
            val browser = browser(server())
            val home = browser.openHome()

            browser.dispatch(FileBrowserEvent.Open(home.entries.single()))

            val failed = browser.awaitState { !it.loading }
            assertEquals(RemoteFilesError.PermissionDenied, failed.listingFailure?.error)
            assertEquals(home.path, failed.path)
            assertEquals(home.entries, failed.entries)
        } finally {
            Files.setPosixFilePermissions(restricted, PosixFilePermissions.fromString("rwx------"))
        }
    }

    @Test
    fun togglingHiddenFilesShowsAndHidesThemInTheCurrentFolder() = runBlocking {
        homeFile("notes.md").writeText("hello")
        homeFile(".draft.md").writeText("draft")
        val browser = browser(server())
        val home = browser.openHome()
        assertEquals(listOf("notes.md"), home.entries.map { it.name })

        browser.dispatch(FileBrowserEvent.ToggleHidden)

        val showing = browser.awaitState { !it.loading }
        assertEquals(true, showing.showHidden)
        assertEquals(home.path, showing.path)
        assertEquals(setOf(".draft.md", "notes.md"), showing.entries.map { it.name }.toSet())

        browser.dispatch(FileBrowserEvent.ToggleHidden)

        val hiding = browser.awaitState { !it.loading }
        assertEquals(false, hiding.showHidden)
        assertEquals(home.entries, hiding.entries)
    }

    @Test
    fun refreshingListsAFileCreatedOnTheMachine() = runBlocking {
        val machine = server()
        val browser = browser(machine)
        val home = browser.openHome()
        assertEquals(emptyList<FileEntry>(), home.entries)
        homeFile("new.md").writeText("hello")

        browser.dispatch(FileBrowserEvent.Refresh)

        val refreshed = browser.awaitState { !it.refreshing }
        assertEquals(home.path, refreshed.path)
        assertEquals(listOf("new.md"), refreshed.entries.map { it.name })
        assertEquals(listOf(AuthAttempt("alex", "none")), machine.authAttempts)
    }

    @Test
    fun leavingClosesTheSshConnection() = runBlocking {
        val machine = server()
        val browser = browser(machine)
        browser.openHome()

        browser.dispatch(FileBrowserEvent.Close)

        withContext(Dispatchers.IO) { machine.awaitSftpSessionClosed(10.seconds) }
    }

    @Test
    fun startingAgainForRotationDoesNotOpenAnotherConnection() = runBlocking {
        val machine = server()
        val browser = browser(machine)
        val home = browser.openHome()

        browser.dispatch(FileBrowserEvent.Start)

        assertEquals(home, browser.state.value)
        assertEquals(listOf(AuthAttempt("alex", "none")), machine.authAttempts)
    }

    private fun homeFile(path: String) = File(temporary.root, "home/$path")

    private suspend fun FileBrowser.openHome(): FileBrowserState {
        dispatch(FileBrowserEvent.Start)
        return awaitState { !it.loading }.also { assertEquals("/home", it.path) }
    }

    private fun server(
        approvalRequired: Boolean = false,
        acceptedUsers: Set<String> = setOf("alex"),
        sftp: Boolean = true,
        sftpListener: HeldListing? = null,
    ) = FakeTailscaleSshServer(
        acceptedUsers = acceptedUsers,
        sftpRoot = if (sftp) temporary.root.toPath() else null,
        sftpHome = "/home",
        checkModeBanners = if (approvalRequired) mapOf("alex" to "To authenticate, visit: $APPROVAL_URL\n") else emptyMap(),
        sftpListener = sftpListener,
    ).also { servers += it }

    private fun CoroutineScope.browser(server: FakeTailscaleSshServer, manual: Boolean = false) = FileBrowser(
        connector = RemoteFilesConnector(
            port = server.port,
            resolver = FakeTailnet.default.resolver,
            dial = FakeTailnet.default.dial,
            hostKeys = hostKeys,
        ),
        machine = Machine(
            server.host,
            loginUser = "alex",
            name = "lab",
            hostKeys = if (manual) emptyList() else listOf(server.hostKeyLine),
            manual = manual,
        ),
        scope = this,
    )

    private suspend fun FileBrowser.awaitState(predicate: (FileBrowserState) -> Boolean): FileBrowserState =
        withTimeout(15_000) { state.first(predicate) }

    private suspend fun withScheduledBrowser(
        machine: FakeTailscaleSshServer,
        test: suspend (FileBrowser, BrowserDispatcher) -> Unit,
    ) {
        val dispatcher = BrowserDispatcher()
        val job = Job()
        val browser = CoroutineScope(job + dispatcher).browser(machine)
        try {
            test(browser, dispatcher)
        } finally {
            browser.dispatch(FileBrowserEvent.Close)
            job.invokeOnCompletion { dispatcher.wake() }
            job.cancel()
            dispatcher.runUntil { job.isCompleted }
        }
    }

    /**
     * Holds the Machine's answer to the next folder listing until [release]. A listing whose
     * answer arrives while the dispatch that started it is still running resumes in that same
     * dispatch (`withContext` skips the dispatch when its block already finished), so a test that
     * awaits the answer as a separate dispatch releases it only after that dispatch returned.
     */
    private class HeldListing : AbstractSftpEventListenerAdapter() {
        private val holding = AtomicBoolean(false)
        private val released = CountDownLatch(1)

        fun hold() = holding.set(true)

        fun release() = released.countDown()

        override fun received(session: ServerSession, type: Int, id: Int) {
            if (type != SftpConstants.SSH_FXP_OPENDIR || !holding.compareAndSet(true, false)) return
            if (!released.await(15, TimeUnit.SECONDS)) throw IOException("The held listing was never released")
        }
    }

    private class BrowserDispatcher : CoroutineDispatcher() {
        private val pending = Channel<Runnable>(Channel.UNLIMITED)

        override fun dispatch(context: CoroutineContext, block: Runnable) {
            check(pending.trySend(block).isSuccess)
        }

        fun wake() {
            check(pending.trySend(Runnable {}).isSuccess)
        }

        suspend fun next(): Runnable = withTimeout(15_000) { pending.receive() }

        suspend fun runUntil(done: () -> Boolean) {
            while (!done()) next().run()
        }
    }

    private companion object {
        const val APPROVAL_URL = "https://login.tailscale.com/a/abcdef1234567890"
    }
}
