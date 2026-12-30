package tech.intrador.tailterm.files

import java.io.File
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.withTimeoutOrNull
import org.apache.sshd.server.session.ServerSession
import org.apache.sshd.sftp.server.AbstractSftpEventListenerAdapter
import org.apache.sshd.sftp.server.Handle
import org.apache.sshd.sftp.server.SftpEventListener
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import tech.intrador.tailterm.InMemoryHostKeyStore
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.fakessh.FakeTailscaleSshServer
import tech.intrador.tailterm.session.CloseReason
import tech.intrador.tailterm.session.FakeTailnet

private const val APPROVAL_URL = "https://login.tailscale.com/a/abcdef1234567890"

/**
 * The on-demand path entry: hidden until the owner opens it, prefilled with the current path,
 * closed by a successful jump. A typed path that cannot be opened keeps the entry open with its
 * error on it, while the current folder and its listing stay on screen.
 */
class FileBrowserPathEntryTest {
    @get:Rule
    val temporary = TemporaryFolder()

    @Test
    fun theEntryStaysHiddenUntilOpenedPrefilledWithTheCurrentPath() = runBlocking {
        withBrowser { browser, _ ->
            val home = browser.openHome()
            assertNull(home.pathEntry)

            browser.dispatch(FileBrowserEvent.OpenPathEntry)

            assertEquals(PathEntryState(prefilledPath = "/home"), browser.state.value.pathEntry)
        }
    }

    @Test
    fun openingTheEntryInANestedFolderPrefillsThatFolder() = runBlocking {
        val docs = temporary.newFolder("home", "docs")
        docs.resolve("inner").mkdir()
        withBrowser { browser, _ ->
            val home = browser.openHome()
            browser.dispatch(FileBrowserEvent.Open(home.entries.single { it.name == "docs" }))
            browser.awaitState { !it.loading && it.path == "/home/docs" }
            browser.dispatch(FileBrowserEvent.Open(browser.state.value.entries.single { it.name == "inner" }))
            browser.awaitState { !it.loading && it.path == "/home/docs/inner" }

            browser.dispatch(FileBrowserEvent.OpenPathEntry)

            assertEquals(PathEntryState(prefilledPath = "/home/docs/inner"), browser.state.value.pathEntry)
        }
    }

    @Test
    fun aMissingTypedPathPutsNotFoundOnTheOpenEntryAndKeepsTheFolderAndListing() = runBlocking {
        temporary.newFolder("home").resolve("notes.md").writeText("hello")
        withBrowser { browser, _ ->
            val home = browser.openHome()
            browser.dispatch(FileBrowserEvent.OpenPathEntry)

            browser.dispatch(FileBrowserEvent.JumpTo("/home/missing"))

            val failed = browser.awaitState { !it.loading }
            assertEquals(
                FileBrowserFailure(
                    FileBrowserTarget("/home/missing", FileBrowserTargetKind.PATH),
                    RemoteFilesError.NotFound,
                ),
                failed.listingFailure,
            )
            // The error lives on the entry, which stays open with the typing it came from.
            assertEquals(PathEntryState(prefilledPath = "/home"), failed.pathEntry)
            assertEquals(home.path, failed.path)
            assertEquals(home.entries, failed.entries)
        }
    }

    @Test
    fun aSuccessfulJumpClosesTheEntry() = runBlocking {
        temporary.newFolder("home", "docs")
        withBrowser { browser, _ ->
            browser.openHome()
            browser.dispatch(FileBrowserEvent.OpenPathEntry)
            assertNotNull(browser.state.value.pathEntry)

            browser.dispatch(FileBrowserEvent.JumpTo("/home/docs"))

            val folder = browser.awaitState { !it.loading }
            assertEquals("/home/docs", folder.path)
            assertNull(folder.pathEntry)
        }
    }

    @Test
    fun aSuccessfulJumpToTheCurrentFolderAlsoClosesTheEntry() = runBlocking {
        withBrowser { browser, _ ->
            browser.openHome()
            browser.dispatch(FileBrowserEvent.OpenPathEntry)

            browser.dispatch(FileBrowserEvent.JumpTo("/home"))

            val folder = browser.awaitState { !it.loading }
            assertEquals("/home", folder.path)
            assertNull(folder.pathEntry)
        }
    }

    @Test
    fun navigationThroughTheListingClosesTheEntry() = runBlocking {
        temporary.newFolder("home", "docs")
        withBrowser { browser, _ ->
            val home = browser.openHome()
            browser.dispatch(FileBrowserEvent.OpenPathEntry)

            browser.dispatch(FileBrowserEvent.Open(home.entries.single { it.name == "docs" }))

            val folder = browser.awaitState { !it.loading }
            assertEquals("/home/docs", folder.path)
            assertNull(folder.pathEntry)
        }
    }

    @Test
    fun aCrumbTapClosesTheEntry() = runBlocking {
        val docs = temporary.newFolder("home", "docs")
        docs.resolve("inner").mkdir()
        withBrowser { browser, _ ->
            val home = browser.openHome()
            browser.dispatch(FileBrowserEvent.Open(home.entries.single { it.name == "docs" }))
            browser.awaitState { !it.loading && it.path == "/home/docs" }
            browser.dispatch(FileBrowserEvent.OpenPathEntry)

            browser.dispatch(FileBrowserEvent.GoTo("/home"))

            val folder = browser.awaitState { !it.loading }
            assertEquals("/home", folder.path)
            assertNull(folder.pathEntry)
        }
    }

    @Test
    fun aReloadOfTheSameFolderKeepsTheEntryOpen() = runBlocking {
        withBrowser { browser, _ ->
            browser.openHome()
            browser.dispatch(FileBrowserEvent.OpenPathEntry)

            browser.dispatch(FileBrowserEvent.Refresh)
            val refreshed = browser.awaitState { !it.loading && !it.refreshing }
            assertEquals(PathEntryState(prefilledPath = "/home"), refreshed.pathEntry)

            browser.dispatch(FileBrowserEvent.ToggleHidden)
            val toggled = browser.awaitState { !it.loading }
            assertEquals(PathEntryState(prefilledPath = "/home"), toggled.pathEntry)
        }
    }

    @Test
    fun backOnAnOpenEntryClosesItWithoutRetracingAStep() = runBlocking {
        temporary.newFolder("home", "docs")
        withBrowser { browser, _ ->
            val home = browser.openHome()
            browser.dispatch(FileBrowserEvent.Open(home.entries.single { it.name == "docs" }))
            browser.awaitState { !it.loading && it.path == "/home/docs" }
            browser.dispatch(FileBrowserEvent.OpenPathEntry)

            // Back closes the entry first, as it closes a dialog: the visit stays where it was,
            // and only the next Back retraces the step.
            assertEquals(true, browser.dispatch(FileBrowserEvent.Back))
            assertNull(browser.state.value.pathEntry)
            assertEquals("/home/docs", browser.state.value.path)

            assertEquals(true, browser.dispatch(FileBrowserEvent.Back))
            assertEquals("/home", browser.awaitState { !it.loading }.path)
        }
    }

    @Test
    fun dismissingTheEntryDropsItsErrorAndItsRetry() = runBlocking {
        withBrowser { browser, _ ->
            val home = browser.openHome()
            browser.dispatch(FileBrowserEvent.OpenPathEntry)
            browser.dispatch(FileBrowserEvent.JumpTo("/home/missing"))
            browser.awaitState { it.listingFailure != null }

            browser.dispatch(FileBrowserEvent.DismissPathEntry)

            val dismissed = browser.state.value
            assertNull(dismissed.pathEntry)
            // The abandoned jump's error is gone for good: it cannot come back in a banner,
            // and there is nothing left to retry.
            assertNull(dismissed.listingFailure)
            assertEquals(false, browser.dispatch(FileBrowserEvent.RetryListing))
            assertEquals(home.path, dismissed.path)
            assertEquals(home.entries, dismissed.entries)
        }
    }

    @Test
    fun dismissingAClosedEntryIsNotHandled() = runBlocking {
        withBrowser { browser, _ ->
            browser.openHome()

            assertEquals(false, browser.dispatch(FileBrowserEvent.DismissPathEntry))
        }
    }

    @Test
    fun aFoldersErrorDoesNotTouchTheEntry() = runBlocking {
        assumeNotRoot()
        val locked = temporary.newFolder("home", "locked")
        withBrowser { browser, _ ->
            val home = browser.openHome()
            browser.dispatch(FileBrowserEvent.OpenPathEntry)

            lock(locked)
            try {
                browser.dispatch(FileBrowserEvent.Open(home.entries.single { it.name == "locked" }))
                val failed = browser.awaitState { !it.loading }
                assertEquals(RemoteFilesError.PermissionDenied, failed.listingFailure?.error)
                assertEquals(FileBrowserTargetKind.FOLDER, failed.listingFailure?.target?.kind)
            } finally {
                unlock(locked)
            }

            // The jump never started: the entry is still open, and nothing closes it.
            assertEquals(PathEntryState(prefilledPath = "/home"), browser.state.value.pathEntry)
        }
    }

    @Test
    fun dismissingTheEntryMidJumpAbandonsAFailingJump() = runBlocking {
        withBrowser { browser, _ ->
            val home = browser.openHome()
            browser.dispatch(FileBrowserEvent.OpenPathEntry)

            // The owner leaves the entry while its jump is still in flight: the jump goes with
            // it, so no error comes back later to reopen the entry or show up elsewhere.
            browser.dispatch(FileBrowserEvent.JumpTo("/home/missing"))
            browser.dispatch(FileBrowserEvent.DismissPathEntry)

            val settled = browser.state.value
            assertEquals(false, settled.loading)
            assertNull(settled.pathEntry)
            assertNull(settled.listingFailure)
            assertEquals(false, browser.dispatch(FileBrowserEvent.RetryListing))
            assertEquals(home.path, settled.path)
            assertEquals(home.entries, settled.entries)
            // A later operation still runs: the browser is not left stuck behind the abandoned jump.
            browser.dispatch(FileBrowserEvent.Refresh)
            assertEquals(home.entries, browser.awaitState { !it.refreshing && !it.loading }.entries)
            assertNull(browser.state.value.pathEntry)
        }
    }

    @Test
    fun dismissingTheEntryMidJumpAbandonsASucceedingJump() = runBlocking {
        temporary.newFolder("home", "docs")
        withBrowser { browser, _ ->
            browser.openHome()
            browser.dispatch(FileBrowserEvent.OpenPathEntry)

            browser.dispatch(FileBrowserEvent.JumpTo("/home/docs"))
            // Back on the open entry dismisses it, and the visit stays where the owner is.
            assertEquals(true, browser.dispatch(FileBrowserEvent.Back))

            // Given time to land, the abandoned jump never navigates.
            assertNull(withTimeoutOrNull(2_000) { browser.state.first { it.path == "/home/docs" } })
            val settled = browser.state.value
            assertEquals(false, settled.loading)
            assertEquals("/home", settled.path)
            assertNull(settled.pathEntry)
            // The abandoned jump left no step behind: Back now ends the visit.
            assertEquals(false, browser.dispatch(FileBrowserEvent.Back))
        }
    }

    @Test
    fun openingAnAlreadyOpenEntryKeepsItAsItIs() = runBlocking {
        withBrowser { browser, _ ->
            browser.openHome()
            browser.dispatch(FileBrowserEvent.OpenPathEntry)
            val opened = browser.state.value.pathEntry

            // Opening again is not a new entry: the owner's typing, kept in the open one,
            // would go with a fresh prefill.
            browser.dispatch(FileBrowserEvent.OpenPathEntry)

            assertEquals(true, browser.state.value.pathEntry === opened)
        }
    }

    /**
     * A typed path whose listing drops the connection fails as Disconnected, so its retry
     * reconnects. The reconnect is held at the Approval, where the owner dismisses the entry.
     */
    private suspend fun FileBrowser.failTypedJumpOnADrop(
        server: FakeTailscaleSshServer,
        dropNextListing: AtomicBoolean,
        path: String,
    ) {
        dispatch(FileBrowserEvent.Start)
        awaitState { it.approval != null }
        server.awaitHeldLogin(15.seconds).grant()
        assertEquals("/home", awaitState { !it.loading }.path)
        dispatch(FileBrowserEvent.OpenPathEntry)
        dropNextListing.set(true)
        dispatch(FileBrowserEvent.JumpTo(path))
        val failed = awaitState { !it.loading }
        assertEquals(FileBrowserTarget(path, FileBrowserTargetKind.PATH), failed.listingFailure?.target)
        assertTrue(failed.listingFailure?.error is RemoteFilesError.Disconnected)
        assertNotNull(failed.pathEntry)
    }

    private fun dropListener(dropNextListing: AtomicBoolean) = object : AbstractSftpEventListenerAdapter() {
        override fun opening(session: ServerSession, remoteHandle: String, localHandle: Handle) {
            if (dropNextListing.getAndSet(false)) session.ioSession.close(true)
        }
    }

    @Test
    fun aRetriedTypedPathStillLandsWhenTheEntryStaysOpen() = runBlocking {
        temporary.newFolder("home", "docs")
        val drop = AtomicBoolean(false)
        withBrowser(approvalRequired = true, listener = dropListener(drop)) { browser, server ->
            browser.failTypedJumpOnADrop(server, drop, "/home/docs")

            browser.dispatch(FileBrowserEvent.RetryListing)
            browser.awaitState { it.approval != null }
            server.awaitHeldLogin(15.seconds).grant()

            val landed = browser.awaitState { !it.loading && !it.connecting }
            assertEquals("/home/docs", landed.path)
            assertNull(landed.pathEntry)
            assertNull(landed.listingFailure)
        }
    }

    @Test
    fun dismissingTheEntryDuringARetrysReconnectListsTheCurrentFolderInstead() = runBlocking {
        temporary.newFolder("home", "docs")
        val drop = AtomicBoolean(false)
        withBrowser(approvalRequired = true, listener = dropListener(drop)) { browser, server ->
            browser.failTypedJumpOnADrop(server, drop, "/home/docs")

            browser.dispatch(FileBrowserEvent.RetryListing)
            browser.awaitState { it.approval != null }
            browser.dispatch(FileBrowserEvent.DismissPathEntry)
            assertNull(browser.state.value.pathEntry)
            assertNull(browser.state.value.listingFailure)
            // The connection the retry is opening is still needed, so it goes on, for the folder on screen.
            server.awaitHeldLogin(15.seconds).grant()

            val settled = browser.awaitState { !it.loading && !it.connecting }
            assertEquals("/home", settled.path)
            assertNull(settled.pathEntry)
            assertNull(settled.listingFailure)
            assertNull(withTimeoutOrNull(1_000) { browser.state.first { it.path == "/home/docs" } })
            // The abandoned jump left no step behind, and the connection is usable.
            assertEquals(false, browser.dispatch(FileBrowserEvent.Back))
            browser.dispatch(FileBrowserEvent.Open(settled.entries.single { it.name == "docs" }))
            assertEquals("/home/docs", browser.awaitState { !it.loading }.path)
        }
    }

    @Test
    fun cancellingTheApprovalAfterDismissingTheEntryReportsTheFolderNotThePath() = runBlocking {
        temporary.newFolder("home", "docs")
        val drop = AtomicBoolean(false)
        withBrowser(approvalRequired = true, listener = dropListener(drop)) { browser, server ->
            browser.failTypedJumpOnADrop(server, drop, "/home/docs")

            browser.dispatch(FileBrowserEvent.RetryListing)
            browser.awaitState { it.approval != null }
            browser.dispatch(FileBrowserEvent.DismissPathEntry)
            browser.dispatch(FileBrowserEvent.CancelApproval)

            val cancelled = browser.state.value
            assertNull(cancelled.pathEntry)
            assertEquals(FileBrowserTarget("/home", FileBrowserTargetKind.FOLDER), cancelled.listingFailure?.target)
            assertEquals("/home", cancelled.path)
        }
    }

    /** A typed path's retry reconnects, and the Machine denies that Approval. */
    private suspend fun FileBrowser.denyTypedRetry(server: FakeTailscaleSshServer, drop: AtomicBoolean) {
        failTypedJumpOnADrop(server, drop, "/home/docs")
        dispatch(FileBrowserEvent.RetryListing)
        awaitState { it.approval != null }
        server.awaitHeldLogin(15.seconds).deny()
        val denied = awaitState { it.accessProblem != null && !it.loading }
        assertEquals(FilesAccessProblem.Login(CloseReason.ApprovalDenied), denied.accessProblem)
        assertEquals(FileBrowserTarget("/home/docs", FileBrowserTargetKind.PATH), denied.accessTarget)
        assertNotNull(denied.pathEntry)
    }

    private suspend fun dismissingAfterADeniedRetryReconnectsToTheFolderOnScreen(dismiss: (FileBrowser) -> Unit) {
        temporary.newFolder("home", "docs")
        val drop = AtomicBoolean(false)
        coroutineScope {
            withBrowser(approvalRequired = true, listener = dropListener(drop)) { browser, server ->
                browser.denyTypedRetry(server, drop)

                dismiss(browser)

                val dismissed = browser.state.value
                assertNull(dismissed.pathEntry)
                // The access problem is real and stays; only the abandoned path stops being its target.
                assertEquals(FilesAccessProblem.Login(CloseReason.ApprovalDenied), dismissed.accessProblem)
                assertEquals(FileBrowserTarget("/home", FileBrowserTargetKind.FOLDER), dismissed.accessTarget)

                browser.dispatch(FileBrowserEvent.Reconnect)
                browser.awaitState { it.approval != null }
                server.awaitHeldLogin(15.seconds).grant()

                val reconnected = browser.awaitState { !it.loading && !it.connecting && it.accessProblem == null }
                assertEquals("/home", reconnected.path)
                assertNull(reconnected.listingFailure)
                assertNull(withTimeoutOrNull(1_000) { browser.state.first { it.path == "/home/docs" } })
                assertEquals(false, browser.dispatch(FileBrowserEvent.Back))
            }
        }
    }

    @Test
    fun closingTheEntryAfterADeniedRetryReconnectsToTheFolderOnScreen() = runBlocking {
        dismissingAfterADeniedRetryReconnectsToTheFolderOnScreen { it.dispatch(FileBrowserEvent.DismissPathEntry) }
    }

    @Test
    fun backOnTheEntryAfterADeniedRetryReconnectsToTheFolderOnScreen() = runBlocking {
        dismissingAfterADeniedRetryReconnectsToTheFolderOnScreen {
            assertEquals(true, it.dispatch(FileBrowserEvent.Back))
        }
    }

    @Test
    fun reconnectingWithTheEntryStillOpenAfterADeniedRetryReattemptsThePath() = runBlocking {
        temporary.newFolder("home", "docs")
        val drop = AtomicBoolean(false)
        withBrowser(approvalRequired = true, listener = dropListener(drop)) { browser, server ->
            browser.denyTypedRetry(server, drop)

            browser.dispatch(FileBrowserEvent.Reconnect)
            browser.awaitState { it.approval != null }
            server.awaitHeldLogin(15.seconds).grant()

            val landed = browser.awaitState { !it.loading && !it.connecting && it.accessProblem == null }
            assertEquals("/home/docs", landed.path)
            assertNull(landed.pathEntry)
        }
    }

    @Test
    fun submittingTheUntouchedPrefillClosesTheEntryWhereTheOwnerIs() = runBlocking {
        // "notes " differs from its sibling "notes" only by the trailing space a typed path loses.
        val spaced = temporary.newFolder("home", "notes ")
        spaced.resolve("inside.md").writeText("spaced")
        temporary.newFolder("home", "notes").resolve("other.md").writeText("plain")
        withBrowser { browser, _ ->
            val home = browser.openHome()
            browser.dispatch(FileBrowserEvent.Open(home.entries.single { it.name == "notes " }))
            val folder = browser.awaitState { !it.loading && it.path == "/home/notes " }
            browser.dispatch(FileBrowserEvent.OpenPathEntry)

            browser.dispatch(FileBrowserEvent.JumpTo(browser.state.value.pathEntry!!.prefilledPath))

            assertNull(withTimeoutOrNull(1_000) { browser.state.first { it.path != "/home/notes " } })
            val settled = browser.state.value
            assertEquals("/home/notes ", settled.path)
            assertEquals(folder.entries, settled.entries)
            assertNull(settled.pathEntry)
            assertNull(settled.listingFailure)
            // No step was added: one Back returns home.
            assertEquals(true, browser.dispatch(FileBrowserEvent.Back))
            assertEquals("/home", browser.awaitState { !it.loading }.path)
        }
    }

    private fun assumeNotRoot() {
        org.junit.Assume.assumeFalse(System.getProperty("user.name") == "root")
    }

    private fun lock(folder: File) {
        java.nio.file.Files.setPosixFilePermissions(folder.toPath(), emptySet())
    }

    private fun unlock(folder: File) {
        java.nio.file.Files.setPosixFilePermissions(
            folder.toPath(),
            java.nio.file.attribute.PosixFilePermissions.fromString("rwx------"),
        )
    }

    private suspend fun FileBrowser.openHome(): FileBrowserState {
        dispatch(FileBrowserEvent.Start)
        return awaitState { !it.loading }.also { assertEquals("/home", it.path) }
    }

    private suspend fun FileBrowser.awaitState(predicate: (FileBrowserState) -> Boolean): FileBrowserState =
        withTimeout(15_000) { state.first(predicate) }

    private suspend fun CoroutineScope.withBrowser(
        approvalRequired: Boolean = false,
        listener: SftpEventListener? = null,
        test: suspend (FileBrowser, FakeTailscaleSshServer) -> Unit,
    ) {
        File(temporary.root, "home").mkdirs()
        FakeTailscaleSshServer(
            sftpRoot = temporary.root.toPath(),
            sftpHome = "/home",
            sftpListener = listener,
            checkModeBanners = if (approvalRequired) mapOf("alex" to "To authenticate, visit: $APPROVAL_URL\n") else emptyMap(),
        ).use { server ->
            val browser = FileBrowser(
                connector = RemoteFilesConnector(
                    port = server.port,
                    resolver = FakeTailnet.default.resolver,
                    dial = FakeTailnet.default.dial,
                    hostKeys = InMemoryHostKeyStore(),
                ),
                machine = Machine(server.host, loginUser = "alex", name = "lab", hostKeys = listOf(server.hostKeyLine)),
                scope = this,
            )
            try {
                test(browser, server)
            } finally {
                browser.dispatch(FileBrowserEvent.Close)
            }
        }
    }
}
