package tech.intrador.tailterm.files

import java.io.File
import java.nio.file.Files
import java.nio.file.attribute.PosixFilePermissions
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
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
import tech.intrador.tailterm.session.FakeTailnet

class FileBrowserRetryTest {
    @get:Rule
    val temporary = TemporaryFolder()

    @Test
    fun retryAfterRestoringFolderPermissionOpensThatFolder() = runBlocking {
        assumeFalse(System.getProperty("user.name") == "root")
        val locked = temporary.newFolder("home", "locked").toPath()
        Files.writeString(locked.resolve("notes.txt"), "Notes")
        Files.setPosixFilePermissions(locked, emptySet())

        withBrowser { browser ->
            try {
                val home = browser.openHome()
                browser.dispatch(FileBrowserEvent.Open(home.entries.single()))
                val failed = browser.awaitState { !it.loading }
                assertEquals(
                    FileBrowserFailure(
                        FileBrowserTarget("/home/locked", FileBrowserTargetKind.FOLDER),
                        RemoteFilesError.PermissionDenied,
                    ),
                    failed.listingFailure,
                )
                assertEquals(home.path, failed.path)
            } finally {
                Files.setPosixFilePermissions(locked, PosixFilePermissions.fromString("rwx------"))
            }

            browser.dispatch(FileBrowserEvent.RetryListing)
            val opened = browser.awaitState { !it.loading && !it.refreshing }
            assertEquals("/home/locked", opened.path)
            assertEquals(listOf("notes.txt"), opened.entries.map { it.name })
        }
    }

    @Test
    fun retryOfATypedPathReattemptsTheSubmittedPath() = runBlocking {
        withBrowser { browser ->
            val home = browser.openHome()
            browser.dispatch(FileBrowserEvent.JumpTo("./missing"))

            val failed = browser.awaitState { !it.loading }
            assertEquals(
                FileBrowserFailure(FileBrowserTarget("./missing", FileBrowserTargetKind.PATH), RemoteFilesError.NotFound),
                failed.listingFailure,
            )
            assertEquals(home.path, failed.path)
            temporary.newFolder("home", "missing")

            browser.dispatch(FileBrowserEvent.RetryListing)
            assertEquals("/home/missing", browser.awaitState { !it.loading }.path)
        }
    }

    @Test
    fun retryReopensTheFailedFolderAfterAConnectionDrop() = runBlocking {
        temporary.newFolder("home", "docs")
        val dropNextListing = AtomicBoolean(false)
        val listener = object : AbstractSftpEventListenerAdapter() {
            override fun opening(session: ServerSession, remoteHandle: String, localHandle: Handle) {
                if (dropNextListing.getAndSet(false)) session.ioSession.close(true)
            }
        }
        withBrowser(listener = listener) { browser ->
            val home = browser.openHome()
            dropNextListing.set(true)
            browser.dispatch(FileBrowserEvent.Open(home.entries.single()))

            val failed = browser.awaitState { !it.loading }
            assertEquals(home.path, failed.path)
            assertEquals("/home/docs", failed.listingFailure?.target?.path)
            assertTrue(failed.listingFailure?.error is RemoteFilesError.Disconnected)

            browser.dispatch(FileBrowserEvent.RetryListing)
            assertTrue(browser.state.value.connecting)
            assertEquals("/home/docs", browser.awaitState { !it.loading }.path)
        }
    }

    @Test
    fun aFileThatDisappearedFromTheListingCanBeOpenedAfterItReturns() = runBlocking {
        val note = temporary.newFolder("home").resolve("notes.txt").apply { writeText("Notes") }
        withBrowser { browser ->
            val home = browser.openHome()
            check(note.delete())

            browser.dispatch(FileBrowserEvent.Open(home.entries.single()))
            val failed = browser.awaitState { !it.loading }
            assertEquals(
                FileBrowserFailure(
                    FileBrowserTarget("/home/notes.txt", FileBrowserTargetKind.FILE),
                    RemoteFilesError.NotFound,
                ),
                failed.listingFailure,
            )
            assertEquals(home.entries, failed.entries)
            assertEquals(null, failed.editor)

            note.writeText("New notes")
            browser.dispatch(FileBrowserEvent.RetryListing)
            val retried = browser.awaitState { it.editor?.loading == false }
            assertEquals("/home/notes.txt", retried.editor?.entry?.path)
            assertEquals("New notes", retried.editor?.text)
            assertEquals(null, retried.listingFailure)
        }
    }

    @Test
    fun anEntryFromTheListingKeepsWhitespaceInItsPath() = runBlocking {
        val home = temporary.newFolder("home")
        home.resolve("note.txt").writeText("different file")
        home.resolve("note.txt ").writeText("target file")
        val opened = Channel<Pair<FileEntry, OpenAction>>(Channel.UNLIMITED)
        withBrowser(onOpenFile = { entry, action -> check(opened.trySend(entry to action).isSuccess) }) { browser ->
            val listing = browser.openHome()
            browser.dispatch(FileBrowserEvent.Open(listing.entries.single { it.name == "note.txt " }))

            val (entry, action) = withTimeout(15_000) { opened.receive() }
            assertEquals("/home/note.txt ", entry.path)
            assertEquals("note.txt ", entry.name)
            assertEquals(OpenAction.Unsupported, action)
        }
    }

    @Test
    fun connectingNamesTheMachineAndFolderLoadingKeepsThePreviousListing() = runBlocking {
        temporary.newFolder("home", "docs")
        withBrowser { browser ->
            browser.dispatch(FileBrowserEvent.Start)
            val connecting = browser.state.value
            assertTrue(connecting.connecting)
            assertEquals("lab", connecting.machine.name)

            val home = browser.awaitState { !it.loading }
            assertFalse(home.connecting)
            browser.dispatch(FileBrowserEvent.Open(home.entries.single()))

            val loading = browser.state.value
            assertTrue(loading.loading)
            assertFalse(loading.connecting)
            assertEquals(home.path, loading.path)
            assertEquals(home.entries, loading.entries)
            assertEquals("/home/docs", browser.awaitState { !it.loading }.path)
        }
    }

    @Test
    fun scrollPositionsAreRestoredForEachFolderAndSurviveRefresh() = runBlocking {
        val docs = temporary.newFolder("home", "docs")
        repeat(30) { index ->
            docs.resolve("note$index.txt").writeText("Note $index")
            docs.parentFile.resolve("note$index.txt").writeText("Note $index")
        }
        val homeScroll = FolderScrollPosition(15, 32)
        val docsScroll = FolderScrollPosition(8, 9)
        withBrowser { browser ->
            val home = browser.openHome()
            browser.dispatch(FileBrowserEvent.RememberScroll(home.path, homeScroll))
            browser.dispatch(FileBrowserEvent.Open(home.entries.single { it.name == "docs" }))
            val opened = browser.awaitState { !it.loading }
            assertEquals(null, opened.scrollPosition)
            browser.dispatch(FileBrowserEvent.RememberScroll(opened.path, docsScroll))

            browser.dispatch(FileBrowserEvent.GoTo(home.path))
            assertEquals(homeScroll, browser.awaitState { !it.loading }.scrollPosition)
            browser.dispatch(FileBrowserEvent.Refresh)
            assertEquals(homeScroll, browser.awaitState { !it.refreshing }.scrollPosition)

            browser.dispatch(FileBrowserEvent.Open(home.entries.single { it.name == "docs" }))
            assertEquals(docsScroll, browser.awaitState { !it.loading }.scrollPosition)
        }
    }

    private suspend fun FileBrowser.openHome(): FileBrowserState {
        dispatch(FileBrowserEvent.Start)
        return awaitState { !it.loading }.also { assertEquals("/home", it.path) }
    }

    private suspend fun FileBrowser.awaitState(predicate: (FileBrowserState) -> Boolean): FileBrowserState =
        withTimeout(15_000) { state.first(predicate) }

    private suspend fun CoroutineScope.withBrowser(
        onOpenFile: (FileEntry, OpenAction) -> Unit = { _, _ -> },
        listener: SftpEventListener? = null,
        test: suspend (FileBrowser) -> Unit,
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
                onOpenFile = onOpenFile,
            )
            try {
                test(browser)
            } finally {
                browser.dispatch(FileBrowserEvent.Close)
            }
        }
    }
}
