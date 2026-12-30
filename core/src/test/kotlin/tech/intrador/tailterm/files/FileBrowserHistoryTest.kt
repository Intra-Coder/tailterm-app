package tech.intrador.tailterm.files

import java.io.File
import java.nio.file.Files
import java.nio.file.Path
import java.nio.file.attribute.PosixFilePermissions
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
import org.apache.sshd.sftp.server.AbstractSftpEventListenerAdapter
import org.apache.sshd.sftp.server.Handle
import org.apache.sshd.sftp.server.SftpEventListener
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeFalse
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import tech.intrador.tailterm.InMemoryHostKeyStore
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.fakessh.FakeTailscaleSshServer
import tech.intrador.tailterm.session.CloseReason
import tech.intrador.tailterm.session.FakeTailnet

/**
 * Back in the File browser retraces the owner's steps: every folder, folder link, crumb or typed
 * path the owner opened, in reverse, and it leaves once back where the visit started. Reloads
 * (refresh, the hidden toggle, reconnects) and failed or cancelled navigation are not steps.
 */
class FileBrowserHistoryTest {
    @get:Rule
    val temporary = TemporaryFolder()

    @Test
    fun backRetracesTheTypedJumpAndTheOpenedFolderThenLeaves() = runBlocking {
        val docs = temporary.newFolder("home", "docs")
        docs.resolve("readme.txt").writeText("Read me")
        temporary.newFolder("home", "other")
        withBrowser { browser, _ ->
            val home = browser.openHome()
            browser.dispatch(FileBrowserEvent.Open(home.entries.single { it.name == "docs" }))
            assertEquals("/home/docs", browser.awaitState { !it.loading }.path)

            browser.dispatch(FileBrowserEvent.JumpTo("/home/other"))
            assertEquals("/home/other", browser.awaitState { !it.loading }.path)

            assertTrue(browser.dispatch(FileBrowserEvent.Back))
            assertEquals("/home/docs", browser.awaitState { !it.loading }.path)

            assertTrue(browser.dispatch(FileBrowserEvent.Back))
            assertEquals("/home", browser.awaitState { !it.loading }.path)

            // Back where the visit started, one more Back leaves: nothing handles it here.
            assertFalse(browser.dispatch(FileBrowserEvent.Back))
            assertEquals("/home", browser.state.value.path)
        }
    }

    @Test
    fun theStateTellsBeforeBackWhetherBackLeavesTheVisit() = runBlocking {
        temporary.newFolder("home", "docs")
        withBrowser { browser, _ ->
            // Predictive back previews the screen behind before the gesture commits, so where
            // Back leads must be known before it is dispatched, and agree with what it does.
            browser.dispatch(FileBrowserEvent.Start)
            assertTrue(browser.state.value.backLeavesVisit)
            val home = browser.awaitState { !it.loading }
            assertTrue(home.backLeavesVisit)

            browser.dispatch(FileBrowserEvent.Open(home.entries.single { it.name == "docs" }))
            assertFalse(browser.awaitState { !it.loading && it.path == "/home/docs" }.backLeavesVisit)

            assertTrue(browser.dispatch(FileBrowserEvent.Back))
            assertTrue(browser.awaitState { !it.loading && it.path == "/home" }.backLeavesVisit)
            assertFalse(browser.dispatch(FileBrowserEvent.Back))
        }
    }

    @Test
    fun anOpenPathEntryKeepsBackInTheVisitAtItsStart() = runBlocking {
        withBrowser { browser, _ ->
            browser.openHome()
            browser.dispatch(FileBrowserEvent.OpenPathEntry)
            assertFalse(browser.state.value.backLeavesVisit)

            assertTrue(browser.dispatch(FileBrowserEvent.Back))
            assertTrue(browser.state.value.backLeavesVisit)
            assertFalse(browser.dispatch(FileBrowserEvent.Back))
        }
    }

    @Test
    fun aMismatchAfterAStepKeepsBackInTheVisit() = runBlocking {
        temporary.newFolder("home", "docs")
        withBrowser { browser, server ->
            val home = browser.openHome()
            browser.dispatch(FileBrowserEvent.Open(home.entries.single { it.name == "docs" }))
            browser.awaitState { !it.loading && it.path == "/home/docs" }

            // The Machine presents another key on the reconnect: Back stays on the warning.
            server.changeHostKey(FakeTailscaleSshServer.generateHostKey())
            browser.dispatch(FileBrowserEvent.Reconnect)
            val warned = browser.awaitState {
                (it.accessProblem as? FilesAccessProblem.Login)?.reason is CloseReason.HostKeyMismatch
            }
            assertFalse(warned.backLeavesVisit)
            assertTrue(browser.dispatch(FileBrowserEvent.Back))
        }
    }

    @Test
    fun openingACrumbPushesThePreviousFolder() = runBlocking {
        val docs = temporary.newFolder("home", "docs")
        docs.resolve("inner").mkdir()
        withBrowser { browser, _ ->
            val home = browser.openHome()
            browser.dispatch(FileBrowserEvent.Open(home.entries.single { it.name == "docs" }))
            browser.awaitState { !it.loading && it.path == "/home/docs" }
            browser.dispatch(FileBrowserEvent.Open(browser.state.value.entries.single { it.name == "inner" }))
            assertEquals("/home/docs/inner", browser.awaitState { !it.loading }.path)

            // A crumb of the breadcrumb goes straight to an ancestor and is still a step.
            browser.dispatch(FileBrowserEvent.GoTo("/home"))
            assertEquals("/home", browser.awaitState { !it.loading }.path)

            assertTrue(browser.dispatch(FileBrowserEvent.Back))
            assertEquals("/home/docs/inner", browser.awaitState { !it.loading }.path)
        }
    }

    @Test
    fun openingALinkToAFolderPushesThePreviousFolder() = runBlocking {
        val docs = temporary.newFolder("home", "docs")
        docs.resolve("readme.txt").writeText("Read me")
        Files.createSymbolicLink(File(temporary.root, "home/docs-link").toPath(), Path.of("docs"))
        withBrowser { browser, _ ->
            val home = browser.openHome()
            browser.dispatch(FileBrowserEvent.Open(home.entries.single { it.name == "docs-link" }))
            assertEquals("/home/docs", browser.awaitState { !it.loading }.path)

            assertTrue(browser.dispatch(FileBrowserEvent.Back))
            assertEquals("/home", browser.awaitState { !it.loading }.path)
            assertFalse(browser.dispatch(FileBrowserEvent.Back))
        }
    }

    @Test
    fun openingAFileIsNotAStepBackRetraces() = runBlocking {
        temporary.newFolder("home").resolve("notes.txt").writeText("Notes")
        withBrowser { browser, _ ->
            browser.openHome()
            browser.dispatch(FileBrowserEvent.Open(browser.state.value.entries.single()))

            browser.awaitState { !it.loading }
            assertFalse(browser.dispatch(FileBrowserEvent.Back))
            assertEquals("/home", browser.state.value.path)
        }
    }

    @Test
    fun backNeverReversesIntoTheFolderItJustLeft() = runBlocking {
        val docs = temporary.newFolder("home", "docs")
        docs.resolve("inner").mkdir()
        withBrowser { browser, _ ->
            val home = browser.openHome()
            browser.dispatch(FileBrowserEvent.Open(home.entries.single { it.name == "docs" }))
            browser.awaitState { !it.loading && it.path == "/home/docs" }
            browser.dispatch(FileBrowserEvent.Open(browser.state.value.entries.single { it.name == "inner" }))
            assertEquals("/home/docs/inner", browser.awaitState { !it.loading }.path)

            assertTrue(browser.dispatch(FileBrowserEvent.Back))
            assertEquals("/home/docs", browser.awaitState { !it.loading }.path)
            assertTrue(browser.dispatch(FileBrowserEvent.Back))
            assertEquals("/home", browser.awaitState { !it.loading }.path)
            assertFalse(browser.dispatch(FileBrowserEvent.Back))
        }
    }

    @Test
    fun aFailedTypedJumpIsNotAStep() = runBlocking {
        val docs = temporary.newFolder("home", "docs")
        docs.resolve("readme.txt").writeText("Read me")
        withBrowser { browser, _ ->
            val home = browser.openHome()
            browser.dispatch(FileBrowserEvent.Open(home.entries.single { it.name == "docs" }))
            assertEquals("/home/docs", browser.awaitState { !it.loading }.path)

            browser.dispatch(FileBrowserEvent.JumpTo("/home/missing"))
            val failed = browser.awaitState { !it.loading }
            assertEquals(RemoteFilesError.NotFound, failed.listingFailure?.error)
            assertEquals("/home/docs", failed.path)

            // The jump never happened: Back skips it and returns to the folder before it.
            assertTrue(browser.dispatch(FileBrowserEvent.Back))
            assertEquals("/home", browser.awaitState { !it.loading }.path)
            assertFalse(browser.dispatch(FileBrowserEvent.Back))
        }
    }

    @Test
    fun refreshingAndTogglingHiddenAreNotSteps() = runBlocking {
        val docs = temporary.newFolder("home", "docs")
        docs.resolve("readme.txt").writeText("Read me")
        withBrowser { browser, _ ->
            val home = browser.openHome()
            browser.dispatch(FileBrowserEvent.Open(home.entries.single { it.name == "docs" }))
            assertEquals("/home/docs", browser.awaitState { !it.loading }.path)

            browser.dispatch(FileBrowserEvent.Refresh)
            assertEquals("/home/docs", browser.awaitState { !it.loading && !it.refreshing }.path)
            browser.dispatch(FileBrowserEvent.ToggleHidden)
            assertEquals("/home/docs", browser.awaitState { !it.loading }.path)

            // Neither reload added a step: a single Back returns straight to the start folder.
            assertTrue(browser.dispatch(FileBrowserEvent.Back))
            assertEquals("/home", browser.awaitState { !it.loading }.path)
            assertFalse(browser.dispatch(FileBrowserEvent.Back))
        }
    }

    @Test
    fun aRetriedBackCompletesThePopWithoutDoublePopping() = runBlocking {
        assumeFalse(System.getProperty("user.name") == "root")
        val docs = temporary.newFolder("home", "docs")
        val inner = docs.resolve("inner").apply { mkdir() }
        inner.resolve("readme.txt").writeText("Read me")
        val dropNextListing = AtomicBoolean(false)
        val listener = object : AbstractSftpEventListenerAdapter() {
            override fun opening(session: ServerSession, remoteHandle: String, localHandle: Handle) {
                if (dropNextListing.getAndSet(false)) session.ioSession.close(true)
            }
        }
        withBrowser(listener = listener) { browser, _ ->
            val home = browser.openHome()
            browser.dispatch(FileBrowserEvent.Open(home.entries.single { it.name == "docs" }))
            browser.awaitState { !it.loading && it.path == "/home/docs" }
            browser.dispatch(FileBrowserEvent.Open(browser.state.value.entries.single { it.name == "inner" }))
            assertEquals("/home/docs/inner", browser.awaitState { !it.loading }.path)

            // Back to /home/docs dies with the connection: the owner never arrived.
            dropNextListing.set(true)
            assertTrue(browser.dispatch(FileBrowserEvent.Back))
            val failed = browser.awaitState { !it.loading && !it.connecting }
            assertTrue(failed.listingFailure?.error is RemoteFilesError.Disconnected)
            assertEquals("/home/docs/inner", failed.path)

            // The retry replays Back, not a fresh navigation: /home never becomes a step.
            browser.dispatch(FileBrowserEvent.RetryListing)
            assertEquals("/home/docs", browser.awaitState { !it.loading && !it.connecting }.path)
            assertTrue(browser.dispatch(FileBrowserEvent.Back))
            assertEquals("/home", browser.awaitState { !it.loading }.path)
            assertFalse(browser.dispatch(FileBrowserEvent.Back))
        }
    }

    @Test
    fun aFailedBackDoesNotConsumeItsStep() = runBlocking {
        assumeFalse(System.getProperty("user.name") == "root")
        val docs = temporary.newFolder("home", "docs").toPath()
        val inner = docs.resolve("inner")
        Files.createDirectories(inner)
        withBrowser { browser, _ ->
            val home = browser.openHome()
            browser.dispatch(FileBrowserEvent.Open(home.entries.single { it.name == "docs" }))
            browser.awaitState { !it.loading && it.path == "/home/docs" }
            browser.dispatch(FileBrowserEvent.Open(browser.state.value.entries.single { it.name == "inner" }))
            assertEquals("/home/docs/inner", browser.awaitState { !it.loading }.path)

            Files.setPosixFilePermissions(docs, emptySet())
            try {
                assertTrue(browser.dispatch(FileBrowserEvent.Back))
                val failed = browser.awaitState { !it.loading }
                assertEquals(RemoteFilesError.PermissionDenied, failed.listingFailure?.error)
                assertEquals("/home/docs/inner", failed.path)
            } finally {
                Files.setPosixFilePermissions(docs, PosixFilePermissions.fromString("rwx------"))
            }

            // The failed Back never happened: the next Back aims at the same step again and,
            // the folder readable once more, the owner re-walks every step one at a time.
            assertTrue(browser.dispatch(FileBrowserEvent.Back))
            assertEquals("/home/docs", browser.awaitState { !it.loading }.path)
            assertTrue(browser.dispatch(FileBrowserEvent.Back))
            assertEquals("/home", browser.awaitState { !it.loading }.path)
            assertFalse(browser.dispatch(FileBrowserEvent.Back))
        }
    }

    @Test
    fun aCancelledBackDoesNotConsumeItsStep() = runBlocking {
        val docs = temporary.newFolder("home", "docs")
        docs.resolve("inner").mkdir()
        docs.resolve("notes.txt").writeText("Notes")
        withScheduledBrowser { browser, dispatcher ->
            browser.dispatch(FileBrowserEvent.Start)
            dispatcher.runUntil { !browser.state.value.loading }
            browser.dispatch(FileBrowserEvent.Open(browser.state.value.entries.single { it.name == "docs" }))
            dispatcher.runUntil { browser.state.value.path == "/home/docs" && !browser.state.value.loading }
            browser.dispatch(FileBrowserEvent.Open(browser.state.value.entries.single { it.name == "inner" }))
            dispatcher.runUntil { browser.state.value.path == "/home/docs/inner" && !browser.state.value.loading }

            // The Back is superseded before its operation can start: nothing of it can
            // commit once GoTo cancels it, so its step must survive. GoTo is a navigation
            // of its own and pushes the folder it leaves, so the owner then re-walks all
            // three steps: a Back that had consumed one would re-walk only two.
            browser.dispatch(FileBrowserEvent.Back)
            browser.dispatch(FileBrowserEvent.GoTo("/home/docs"))
            dispatcher.runUntil { browser.state.value.path == "/home/docs" && !browser.state.value.loading }

            assertTrue(browser.dispatch(FileBrowserEvent.Back))
            dispatcher.runUntil { browser.state.value.path == "/home/docs/inner" && !browser.state.value.loading }
            assertTrue(browser.dispatch(FileBrowserEvent.Back))
            dispatcher.runUntil { browser.state.value.path == "/home/docs" && !browser.state.value.loading }
            assertTrue(browser.dispatch(FileBrowserEvent.Back))
            dispatcher.runUntil { browser.state.value.path == "/home" && !browser.state.value.loading }
            assertFalse(browser.dispatch(FileBrowserEvent.Back))
        }
    }

    @Test
    fun backWithoutAConnectionReAimsTheReconnectAtTheStep() = runBlocking {
        val docs = temporary.newFolder("home", "docs")
        docs.resolve("inner").mkdir()
        withBrowser { browser, server ->
            val home = browser.openHome()
            browser.dispatch(FileBrowserEvent.Open(home.entries.single { it.name == "docs" }))
            browser.awaitState { !it.loading && it.path == "/home/docs" }
            browser.dispatch(FileBrowserEvent.Open(browser.state.value.entries.single { it.name == "inner" }))
            assertEquals("/home/docs/inner", browser.awaitState { !it.loading }.path)

            // A plain reconnect drops the connection; Back now has nowhere to list, so it
            // re-aims the reconnect at the step instead of ending the visit.
            browser.dispatch(FileBrowserEvent.Reconnect)
            assertTrue(browser.dispatch(FileBrowserEvent.Back))
            assertEquals("/home/docs", browser.awaitState { !it.loading && !it.connecting }.path)

            assertTrue(browser.dispatch(FileBrowserEvent.Back))
            assertEquals("/home", browser.awaitState { !it.loading }.path)
            assertFalse(browser.dispatch(FileBrowserEvent.Back))
            withContext(Dispatchers.IO) { server.awaitSftpSessionClosed(10.seconds) }
        }
    }

    @Test
    fun backDuringTheFirstConnectionLeaves() = runBlocking {
        withBrowser { browser, _ ->
            browser.dispatch(FileBrowserEvent.Start)

            // There is no step yet: Back is the system one and ends the visit.
            assertFalse(browser.dispatch(FileBrowserEvent.Back))
        }
    }

    @Test
    fun closeLeavesFromAnyDepth() = runBlocking {
        val docs = temporary.newFolder("home", "docs")
        docs.resolve("inner").mkdir()
        withBrowser { browser, server ->
            val home = browser.openHome()
            browser.dispatch(FileBrowserEvent.Open(home.entries.single { it.name == "docs" }))
            browser.awaitState { !it.loading && it.path == "/home/docs" }
            browser.dispatch(FileBrowserEvent.Open(browser.state.value.entries.single { it.name == "inner" }))
            assertEquals("/home/docs/inner", browser.awaitState { !it.loading }.path)

            browser.dispatch(FileBrowserEvent.Close)

            withContext(Dispatchers.IO) { server.awaitSftpSessionClosed(10.seconds) }
        }
    }

    private suspend fun FileBrowser.openHome(): FileBrowserState {
        dispatch(FileBrowserEvent.Start)
        return awaitState { !it.loading }.also { assertEquals("/home", it.path) }
    }

    private suspend fun FileBrowser.awaitState(predicate: (FileBrowserState) -> Boolean): FileBrowserState =
        withTimeout(15_000) { state.first(predicate) }

    private suspend fun CoroutineScope.withBrowser(
        listener: SftpEventListener? = null,
        test: suspend (FileBrowser, FakeTailscaleSshServer) -> Unit,
    ) {
        File(temporary.root, "home").mkdirs()
        FakeTailscaleSshServer(
            sftpRoot = temporary.root.toPath(),
            sftpHome = "/home",
            sftpListener = listener,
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

    private suspend fun withScheduledBrowser(
        test: suspend (FileBrowser, BrowserDispatcher) -> Unit,
    ) {
        File(temporary.root, "home").mkdirs()
        FakeTailscaleSshServer(
            sftpRoot = temporary.root.toPath(),
            sftpHome = "/home",
        ).use { server ->
            val dispatcher = BrowserDispatcher()
            val job = Job()
            val browser = FileBrowser(
                connector = RemoteFilesConnector(
                    port = server.port,
                    resolver = FakeTailnet.default.resolver,
                    dial = FakeTailnet.default.dial,
                    hostKeys = InMemoryHostKeyStore(),
                ),
                machine = Machine(server.host, loginUser = "alex", name = "lab", hostKeys = listOf(server.hostKeyLine)),
                scope = CoroutineScope(job + dispatcher),
            )
            try {
                test(browser, dispatcher)
            } finally {
                browser.dispatch(FileBrowserEvent.Close)
                job.invokeOnCompletion { dispatcher.wake() }
                job.cancel()
                dispatcher.runUntil { job.isCompleted }
            }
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
}
