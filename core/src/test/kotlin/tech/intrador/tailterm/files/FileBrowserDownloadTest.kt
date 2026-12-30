package tech.intrador.tailterm.files

import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.nio.file.attribute.PosixFilePermissions
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.random.Random
import kotlin.time.Duration
import kotlin.time.Duration.Companion.milliseconds
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.mapNotNull
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import org.apache.sshd.server.session.ServerSession
import org.apache.sshd.sftp.server.AbstractSftpEventListenerAdapter
import org.apache.sshd.sftp.server.FileHandle
import org.apache.sshd.sftp.server.SftpEventListener
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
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
import tech.intrador.tailterm.session.MachineAddressResolver
import tech.intrador.tailterm.session.VpnRoute

/** A download through the File browser seam: progress, cancel, leaving and retry. */
class FileBrowserDownloadTest {
    @get:Rule
    val temporary = TemporaryFolder()

    private val hostKeys = InMemoryHostKeyStore()
    private val servers = mutableListOf<FakeTailscaleSshServer>()

    @Before
    fun createHome() {
        temporary.newFolder("home")
        temporary.newFolder("cache")
    }

    @After
    fun stopServers() {
        servers.forEach { it.close() }
    }

    @Test
    fun aDownloadReportsProgressUpToTheFullSizeThenIsReady() = runBlocking {
        val bytes = Random(45).nextBytes(150_913)
        homeFile("photo.png").writeBytes(bytes)
        val machine = server(sftpReadDelay = { 30.milliseconds })
        val browser = browser(machine)
        val home = browser.openHome()
        val running = mutableListOf<FileDownload.Running>()
        val collect = launch {
            browser.state.mapNotNull { it.download as? FileDownload.Running }.collect { running += it }
        }
        try {
            browser.dispatch(FileBrowserEvent.Open(home.entries.single { it.name == "photo.png" }))

            val ready = browser.awaitDownload<FileDownload.Ready>()
            assertEquals("/home/photo.png", ready.entry.path)
            assertEquals(OpenAction.ViewImage, ready.action)
            assertArrayEquals(bytes, ready.cached.readBytes())
            assertEquals(File(cacheDir(), ready.cached.name), ready.cached)
            assertTrue(ready.cached.name.endsWith(".png"))

            assertEquals(0L, running.first().progress.downloadedBytes)
            val last = running.last().progress
            assertEquals(bytes.size.toLong(), last.downloadedBytes)
            assertEquals(bytes.size.toLong(), last.totalBytes)
            assertTrue(running.zipWithNext().all { (a, b) -> a.progress.downloadedBytes <= b.progress.downloadedBytes })
            // The file is reported complete through the download state before it is ready.
            assertTrue(running.any { it.progress.downloadedBytes == bytes.size.toLong() })
            assertTrue(running.all { it.entry.path == "/home/photo.png" })
        } finally {
            collect.cancel()
        }
    }

    @Test
    fun oneCancelStopsTheDownloadAndLeavesNoFileInTheCache() = runBlocking {
        homeFile("photo.png").writeBytes(Random(46).nextBytes(150_913))
        val browser = browser(server(sftpReadDelay = { 150.milliseconds }))
        val home = browser.openHome()

        browser.dispatch(FileBrowserEvent.Open(home.entries.single { it.name == "photo.png" }))
        val started = browser.awaitDownload<FileDownload.Running>()
        assertEquals(0L, started.progress.downloadedBytes)

        browser.dispatch(FileBrowserEvent.CancelDownload)

        browser.awaitDownloadEnd()
        assertEquals(emptyList<File>(), cacheFiles())
        assertNull(browser.state.value.download)
    }

    @Test
    fun aDownloadAtTheStartOfTheVisitKeepsBackInTheVisit() = runBlocking<Unit> {
        homeFile("photo.png").writeBytes(Random(59).nextBytes(150_913))
        val browser = browser(server(sftpReadDelay = { 150.milliseconds }))
        val home = browser.openHome()
        assertTrue(home.backLeavesVisit)

        // Known before Back, so predictive back does not preview leaving: Back cancels instead.
        browser.dispatch(FileBrowserEvent.Open(home.entries.single { it.name == "photo.png" }))
        browser.awaitDownload<FileDownload.Running>()
        assertFalse(browser.state.value.backLeavesVisit)
        assertTrue(browser.dispatch(FileBrowserEvent.Back))

        browser.awaitDownloadEnd()
        assertTrue(browser.state.value.backLeavesVisit)
        browser.dispatch(FileBrowserEvent.Close)
    }

    @Test
    fun aRepeatCancelWhileTheTransferUnwindsKeepsTheDownloadUntilTheCacheIsEmpty() = runBlocking {
        homeFile("photo.png").writeBytes(Random(56).nextBytes(150_913))
        val browser = browser(server(sftpReadDelay = { 150.milliseconds }))
        val home = browser.openHome()

        browser.dispatch(FileBrowserEvent.Open(home.entries.single { it.name == "photo.png" }))
        // A partial copy is on disk once the first bytes arrived.
        browser.awaitState { (it.download as? FileDownload.Running)?.progress?.downloadedBytes?.let { n -> n > 0 } == true }

        browser.dispatch(FileBrowserEvent.CancelDownload)
        browser.dispatch(FileBrowserEvent.CancelDownload)

        // The first cancel owns the clear: the download stays until the transfer has unwound.
        assertTrue(browser.state.value.download is FileDownload.Running)
        browser.awaitDownloadEnd()
        assertEquals(emptyList<File>(), cacheFiles())
    }

    @Test
    fun leavingTheFileBrowserCancelsTheDownloadAndLeavesNoFile() = runBlocking {
        homeFile("photo.png").writeBytes(Random(47).nextBytes(150_913))
        val machine = server(sftpReadDelay = { 150.milliseconds })
        val browser = browser(machine)
        val home = browser.openHome()

        browser.dispatch(FileBrowserEvent.Open(home.entries.single { it.name == "photo.png" }))
        browser.awaitDownload<FileDownload.Running>()

        browser.dispatch(FileBrowserEvent.Close)

        browser.awaitDownloadEnd()
        assertEquals(emptyList<File>(), cacheFiles())
        withContext(Dispatchers.IO) { machine.awaitSftpSessionClosed(10.seconds) }
    }

    @Test
    fun aFailedDownloadRetriedDownloadsTheSameFile() = runBlocking {
        assumeFalse(System.getProperty("user.name") == "root")
        val bytes = Random(48).nextBytes(1_000)
        homeFile("photo.png").writeBytes(bytes)
        // Stat still answers for an unreadable file, so the open preflight succeeds and only
        // the download's own read is refused: the failure is the download's, not the listing's.
        Files.setPosixFilePermissions(homeFile("photo.png").toPath(), emptySet())
        val browser = browser(server())
        val home = browser.openHome()
        val entry = home.entries.single { it.name == "photo.png" }

        try {
            browser.dispatch(FileBrowserEvent.Open(entry))
            val failed = browser.awaitDownload<FileDownload.Failed>()
            assertEquals("/home/photo.png", failed.entry.path)
            assertEquals(RemoteFilesError.PermissionDenied, failed.error)
            assertEquals(emptyList<File>(), cacheFiles())

            Files.setPosixFilePermissions(homeFile("photo.png").toPath(), PosixFilePermissions.fromString("rw-------"))
            browser.dispatch(FileBrowserEvent.RetryDownload)

            val ready = browser.awaitDownload<FileDownload.Ready>()
            assertEquals(failed.entry, ready.entry)
            assertEquals(failed.action, ready.action)
            assertArrayEquals(bytes, ready.cached.readBytes())
        } finally {
            Files.setPosixFilePermissions(homeFile("photo.png").toPath(), PosixFilePermissions.fromString("rw-------"))
        }
    }

    @Test
    fun aDroppedDownloadRetriedReconnectsAndDownloadsTheSameFile() = runBlocking {
        val bytes = Random(50).nextBytes(150_913)
        homeFile("photo.png").writeBytes(bytes)
        val dropArmed = AtomicBoolean(true)
        val machine = server(
            sftpReadDelay = { 20.milliseconds },
            sftpListener = object : AbstractSftpEventListenerAdapter() {
                override fun reading(
                    session: ServerSession,
                    remoteHandle: String,
                    localHandle: FileHandle,
                    offset: Long,
                    data: ByteArray,
                    dataOffset: Int,
                    dataLen: Int,
                ) {
                    if (dropArmed.compareAndSet(true, false)) {
                        session.ioSession.close(true)
                        throw IOException("connection dropped")
                    }
                }
            },
        )
        val browser = browser(machine)
        val home = browser.openHome()
        assertEquals(1, machine.sftpConnections.size)

        browser.dispatch(FileBrowserEvent.Open(home.entries.single { it.name == "photo.png" }))
        val failed = browser.awaitDownload<FileDownload.Failed>()
        assertTrue(failed.error is RemoteFilesError.Disconnected)
        assertEquals(emptyList<File>(), cacheFiles())

        browser.dispatch(FileBrowserEvent.RetryDownload)

        val ready = browser.awaitDownload<FileDownload.Ready>()
        // The retry reconnected and downloaded the exact file the owner had opened.
        assertEquals(failed.entry, ready.entry)
        assertEquals("/home/photo.png", ready.entry.path)
        assertArrayEquals(bytes, ready.cached.readBytes())
        assertEquals(2, machine.sftpConnections.size)
        assertEquals(listOf(AuthAttempt("alex", "none"), AuthAttempt("alex", "none")), machine.authAttempts)
        browser.dispatch(FileBrowserEvent.Close)
        withContext(Dispatchers.IO) { machine.awaitSftpSessionClosed(10.seconds) }
    }

    @Test
    fun aKeyChangedAtAReExchangeEndsTheDownloadAsAMismatch() = runBlocking {
        homeFile("photo.png").writeBytes(Random(51).nextBytes(600_000))
        // Reads at the tail stall, so the transfer is deterministically in flight when the key
        // changes; the drop kills it long before the stall would end.
        val machine = server(
            sftpReadDelay = { offset -> if (offset >= 512L * 1024L) 2.seconds else Duration.ZERO },
        )
        val browser = browser(machine)
        val home = browser.openHome()

        browser.dispatch(FileBrowserEvent.Open(home.entries.single { it.name == "photo.png" }))
        browser.awaitDownload<FileDownload.Running>()

        machine.changeHostKey(FakeTailscaleSshServer.generateHostKey())
        machine.rekey()

        val ended = browser.awaitState {
            (it.accessProblem as? FilesAccessProblem.Login)?.reason is CloseReason.HostKeyMismatch
        }
        // The download ends with the mismatch, never as a failure with a retry: a changed key
        // is not a transient failure the same Machine can fix.
        assertNull(ended.download)
        assertEquals(FileBrowserTarget("/home/photo.png", FileBrowserTargetKind.FILE), ended.accessTarget)
        assertEquals(emptyList<File>(), cacheFiles())
        browser.dispatch(FileBrowserEvent.Close)
        withContext(Dispatchers.IO) { machine.awaitSftpSessionClosed(10.seconds) }
    }

    @Test
    fun openingAnotherFileReplacesTheRunningDownload() = runBlocking {
        homeFile("first.png").writeBytes(Random(52).nextBytes(1_000))
        val secondBytes = Random(53).nextBytes(1_000)
        homeFile("second.png").writeBytes(secondBytes)
        val browser = browser(server())
        val home = browser.openHome()

        browser.dispatch(FileBrowserEvent.Open(home.entries.single { it.name == "first.png" }))
        browser.awaitDownload<FileDownload.Running>()
        browser.dispatch(FileBrowserEvent.Open(home.entries.single { it.name == "second.png" }))

        val ready = browser.awaitDownload<FileDownload.Ready>()
        assertEquals("/home/second.png", ready.entry.path)
        assertArrayEquals(secondBytes, ready.cached.readBytes())
        // Whether the first download was still running or about to finish, its copy is gone;
        // a completed image's deletion runs on the cleanup thread, so wait for it.
        withTimeout(15_000) {
            while (cacheFiles() != listOf(ready.cached)) kotlinx.coroutines.delay(20)
        }
    }

    @Test
    fun aChangedKeyOnTheRetryReconnectEndsTheDownloadAsAMismatch() = runBlocking {
        val bytes = Random(54).nextBytes(150_913)
        homeFile("photo.png").writeBytes(bytes)
        val dropArmed = AtomicBoolean(true)
        val machine = server(
            sftpReadDelay = { 20.milliseconds },
            sftpListener = object : AbstractSftpEventListenerAdapter() {
                override fun reading(
                    session: ServerSession,
                    remoteHandle: String,
                    localHandle: FileHandle,
                    offset: Long,
                    data: ByteArray,
                    dataOffset: Int,
                    dataLen: Int,
                ) {
                    if (dropArmed.compareAndSet(true, false)) {
                        session.ioSession.close(true)
                        throw IOException("connection dropped")
                    }
                }
            },
        )
        val browser = browser(machine)
        val home = browser.openHome()

        browser.dispatch(FileBrowserEvent.Open(home.entries.single { it.name == "photo.png" }))
        val failed = browser.awaitDownload<FileDownload.Failed>()
        assertTrue(failed.error is RemoteFilesError.Disconnected)

        // The Machine presents another key when the retry reconnects: the download cannot be
        // retried against a machine that may not be the owner's, so the pending download is
        // cleared.
        machine.changeHostKey(FakeTailscaleSshServer.generateHostKey())
        browser.dispatch(FileBrowserEvent.RetryDownload)

        val ended = browser.awaitState {
            (it.accessProblem as? FilesAccessProblem.Login)?.reason is CloseReason.HostKeyMismatch
        }
        // No Failed with a retry button, no modal over the host-key warning: nothing to act on.
        assertNull(ended.download)
        // The interrupted operation is the pending download's exact file, not the home listing.
        assertEquals(FileBrowserTarget("/home/photo.png", FileBrowserTargetKind.FILE), ended.accessTarget)
        assertEquals(emptyList<File>(), cacheFiles())
        assertEquals(false, browser.dispatch(FileBrowserEvent.RetryDownload))
        browser.dispatch(FileBrowserEvent.Close)
        withContext(Dispatchers.IO) { machine.awaitSftpSessionClosed(10.seconds) }
    }

    @Test
    fun aRetryHeldForApprovalKeepsTheDownloadPendingAndResumesTheSameFile() = runBlocking {
        val bytes = Random(55).nextBytes(150_913)
        homeFile("photo.png").writeBytes(bytes)
        val dropArmed = AtomicBoolean(true)
        val machine = server(
            approvalRequired = true,
            sftpReadDelay = { 20.milliseconds },
            sftpListener = object : AbstractSftpEventListenerAdapter() {
                override fun reading(
                    session: ServerSession,
                    remoteHandle: String,
                    localHandle: FileHandle,
                    offset: Long,
                    data: ByteArray,
                    dataOffset: Int,
                    dataLen: Int,
                ) {
                    if (dropArmed.compareAndSet(true, false)) {
                        session.ioSession.close(true)
                        throw IOException("connection dropped")
                    }
                }
            },
        )
        val browser = browser(machine)
        browser.dispatch(FileBrowserEvent.Start)
        browser.awaitState { it.approval != null }
        machine.awaitHeldLogin(15.seconds).grant()
        val home = browser.openHome()

        browser.dispatch(FileBrowserEvent.Open(home.entries.single { it.name == "photo.png" }))
        val failed = browser.awaitDownload<FileDownload.Failed>()
        assertTrue(failed.error is RemoteFilesError.Disconnected)

        browser.dispatch(FileBrowserEvent.RetryDownload)

        // The retry's reconnect waits on a new Approval. The download stays pending — running,
        // for the same file — it is never cancelled just to show the approval.
        val waiting = browser.awaitState { it.approval != null }
        val pending = waiting.download as? FileDownload.Running
        assertEquals("/home/photo.png", pending?.entry?.path)
        machine.awaitHeldLogin(15.seconds).grant()

        val ready = browser.awaitDownload<FileDownload.Ready>()
        assertEquals("/home/photo.png", ready.entry.path)
        assertEquals(failed.entry, ready.entry)
        assertArrayEquals(bytes, ready.cached.readBytes())
        assertEquals(2, machine.authAttempts.size)
        browser.dispatch(FileBrowserEvent.Close)
        withContext(Dispatchers.IO) { machine.awaitSftpSessionClosed(10.seconds) }
    }

    @Test
    fun cancellingARetryPendingOnApprovalDismissesTheApprovalAndStaysInTheFolder() = runBlocking {
        homeFile("photo.png").writeBytes(Random(57).nextBytes(150_913))
        val machine = droppingApprovalServer()
        val browser = browser(machine)
        browser.dispatch(FileBrowserEvent.Start)
        browser.awaitState { it.approval != null }
        machine.awaitHeldLogin(15.seconds).grant()
        val home = browser.openHome()
        browser.dispatch(FileBrowserEvent.Open(home.entries.single { it.name == "photo.png" }))
        browser.awaitDownload<FileDownload.Failed>()

        // A first retry's Approval is cancelled: the download fails again, still retryable.
        browser.dispatch(FileBrowserEvent.RetryDownload)
        browser.awaitState { it.approval != null }
        browser.dispatch(FileBrowserEvent.CancelApproval)
        machine.awaitHeldLogin(15.seconds) // the abandoned login, never granted
        browser.awaitDownload<FileDownload.Failed>()
        browser.dispatch(FileBrowserEvent.RetryDownload)
        browser.awaitState { it.approval != null && it.download is FileDownload.Running }
        val held = machine.awaitHeldLogin(15.seconds)

        assertTrue(browser.dispatch(FileBrowserEvent.CancelDownload))

        val cancelled = browser.state.value
        assertNull("Cancelled download left the Approval panel visible", cancelled.approval)
        assertNull(cancelled.download)
        assertFalse(cancelled.connecting)
        assertFalse(cancelled.loading)
        assertEquals(home.path, cancelled.path)
        assertEquals(home.entries, cancelled.entries)
        withContext(Dispatchers.IO) { held.awaitClientGone(15.seconds) }

        assertTrue(browser.dispatch(FileBrowserEvent.RetryListing))
        browser.awaitState { it.approval != null }
        machine.awaitHeldLogin(15.seconds).grant()
        val connected = browser.awaitState { !it.loading }
        assertEquals(home.path, connected.path)
        assertNull(connected.listingFailure)
        assertNull(connected.accessProblem)
        assertNull(connected.download)
        assertEquals(emptyList<File>(), cacheFiles())
        browser.dispatch(FileBrowserEvent.Close)
        withContext(Dispatchers.IO) { machine.awaitSftpSessionClosed(10.seconds) }
    }

    @Test
    fun backWhileARetryIsPendingOnApprovalCancelsTheDownloadAndStaysInTheFolder() = runBlocking {
        temporary.newFolder("home", "pictures")
        homeFile("pictures/photo.png").writeBytes(Random(58).nextBytes(150_913))
        val machine = droppingApprovalServer()
        val browser = browser(machine)
        browser.dispatch(FileBrowserEvent.Start)
        browser.awaitState { it.approval != null }
        machine.awaitHeldLogin(15.seconds).grant()
        val home = browser.openHome()
        browser.dispatch(FileBrowserEvent.Open(home.entries.single { it.name == "pictures" }))
        val pictures = browser.awaitState { it.path == "/home/pictures" && !it.loading }
        browser.dispatch(FileBrowserEvent.Open(pictures.entries.single { it.name == "photo.png" }))
        browser.awaitDownload<FileDownload.Failed>()
        browser.dispatch(FileBrowserEvent.RetryDownload)
        browser.awaitState { it.approval != null && it.download is FileDownload.Running }
        val held = machine.awaitHeldLogin(15.seconds)

        // Back during a download cancels it, like the cancel control: it does not retrace a step.
        assertTrue(browser.dispatch(FileBrowserEvent.Back))

        val cancelled = browser.state.value
        assertNull(cancelled.approval)
        assertNull(cancelled.download)
        assertEquals(pictures.path, cancelled.path)
        assertFalse(cancelled.backLeavesVisit)
        assertEquals(emptyList<File>(), cacheFiles())
        withContext(Dispatchers.IO) { held.awaitClientGone(15.seconds) }
        assertTrue(browser.dispatch(FileBrowserEvent.Close))
    }

    @Test
    fun aRetryWhileTheVpnIsOffWaitsForLigarAndThenDownloadsTheSameFile() = runBlocking {
        val bytes = Random(59).nextBytes(150_913)
        homeFile("photo.png").writeBytes(bytes)
        val machine = droppingServer()
        val vpn = AtomicBoolean(true)
        val browser = browser(machine, vpn)
        val home = browser.openHome()
        browser.dispatch(FileBrowserEvent.Open(home.entries.single { it.name == "photo.png" }))
        val failed = browser.awaitDownload<FileDownload.Failed>()
        assertTrue(failed.error is RemoteFilesError.Disconnected)

        vpn.set(false)
        browser.dispatch(FileBrowserEvent.RetryDownload)

        // The browser shows the VPN notice; the download stays pending for the same file, with
        // no failure of its own to dismiss and lose.
        val off = browser.awaitState { !it.loading && it.accessProblem != null }
        assertEquals(FilesAccessProblem.Login(CloseReason.VpnOff), off.accessProblem)
        assertEquals(failed.entry, (off.download as? FileDownload.Running)?.entry)

        vpn.set(true)
        assertTrue(browser.dispatch(FileBrowserEvent.Reconnect))

        val ready = browser.awaitDownload<FileDownload.Ready>()
        assertEquals(failed.entry, ready.entry)
        assertEquals(failed.action, ready.action)
        assertArrayEquals(bytes, ready.cached.readBytes())
        browser.dispatch(FileBrowserEvent.Close)
        withContext(Dispatchers.IO) { machine.awaitSftpSessionClosed(10.seconds) }
    }

    @Test
    fun backWhileTheVpnNoticeHoldsARetryEndsItAndLigarDownloadsNothing() = runBlocking {
        homeFile("photo.png").writeBytes(Random(60).nextBytes(150_913))
        val machine = droppingServer()
        val vpn = AtomicBoolean(true)
        val browser = browser(machine, vpn)
        val home = browser.openHome()
        browser.dispatch(FileBrowserEvent.Open(home.entries.single { it.name == "photo.png" }))
        browser.awaitDownload<FileDownload.Failed>()
        vpn.set(false)
        browser.dispatch(FileBrowserEvent.RetryDownload)
        browser.awaitState { !it.loading && it.accessProblem != null }

        assertTrue(browser.dispatch(FileBrowserEvent.Back))

        assertNull(browser.state.value.download)
        vpn.set(true)
        browser.dispatch(FileBrowserEvent.Reconnect)
        val connected = browser.awaitState { !it.loading && it.accessProblem == null }
        assertEquals("/home", connected.path)
        assertNull(connected.download)
        assertEquals(emptyList<File>(), cacheFiles())
        browser.dispatch(FileBrowserEvent.Close)
        withContext(Dispatchers.IO) { machine.awaitSftpSessionClosed(10.seconds) }
    }

    private fun droppingApprovalServer() = droppingServer(approvalRequired = true)

    private fun droppingServer(approvalRequired: Boolean = false): FakeTailscaleSshServer {
        val dropArmed = AtomicBoolean(true)
        return server(
            approvalRequired = approvalRequired,
            sftpReadDelay = { 20.milliseconds },
            sftpListener = object : AbstractSftpEventListenerAdapter() {
                override fun reading(
                    session: ServerSession,
                    remoteHandle: String,
                    localHandle: FileHandle,
                    offset: Long,
                    data: ByteArray,
                    dataOffset: Int,
                    dataLen: Int,
                ) {
                    if (dropArmed.compareAndSet(true, false)) {
                        session.ioSession.close(true)
                        throw IOException("connection dropped")
                    }
                }
            },
        )
    }

    private fun cacheFiles(): List<File> = cacheDir().listFiles()?.toList() ?: emptyList()

    private suspend fun FileBrowser.awaitDownloadEnd() {
        withTimeout(15_000) { state.first { it.download == null } }
    }

    private fun homeFile(path: String) = File(temporary.root, "home/$path")

    private fun cacheDir() = File(temporary.root, "cache")

    private suspend fun FileBrowser.openHome(): FileBrowserState {
        dispatch(FileBrowserEvent.Start)
        return awaitState { !it.loading }.also { assertEquals("/home", it.path) }
    }

    private fun server(
        acceptedUsers: Set<String> = setOf("alex"),
        approvalRequired: Boolean = false,
        sftpReadDelay: ((Long) -> Duration)? = null,
        sftpListener: SftpEventListener? = null,
    ) = FakeTailscaleSshServer(
        acceptedUsers = acceptedUsers,
        sftpRoot = temporary.root.toPath(),
        sftpHome = "/home",
        checkModeBanners = if (approvalRequired) mapOf("alex" to "To authenticate, visit: $APPROVAL_URL\n") else emptyMap(),
        sftpReadDelay = sftpReadDelay,
        sftpListener = sftpListener,
    ).also { servers += it }

    /** [vpn] switches the tailnet route: off, the Machine's name does not resolve and no route exists. */
    private fun CoroutineScope.browser(server: FakeTailscaleSshServer, vpn: AtomicBoolean? = null) = FileBrowser(
        connector = RemoteFilesConnector(
            port = server.port,
            resolver = MachineAddressResolver { name -> if (vpn?.get() == false) emptyList() else FakeTailnet.default.resolver.resolve(name) },
            dial = FakeTailnet.default.dial,
            hostKeys = hostKeys,
            routeObservation = { if (vpn?.get() == false) VpnRoute.Absent else VpnRoute.Present },
        ),
        machine = Machine(
            server.host,
            loginUser = "alex",
            name = "lab",
            hostKeys = listOf(server.hostKeyLine),
        ),
        scope = this,
        downloadCache = cacheDir(),
    )

    private suspend fun FileBrowser.awaitState(predicate: (FileBrowserState) -> Boolean): FileBrowserState =
        withTimeout(15_000) { state.first(predicate) }

    private suspend inline fun <reified T : FileDownload> FileBrowser.awaitDownload(): T =
        withTimeout(15_000) { state.mapNotNull { it.download as? T }.first() }

    private companion object {
        const val APPROVAL_URL = "https://login.tailscale.com/a/abcdef1234567890"
    }
}
