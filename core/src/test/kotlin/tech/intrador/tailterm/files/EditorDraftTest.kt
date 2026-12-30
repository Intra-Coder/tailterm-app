package tech.intrador.tailterm.files

import java.io.File
import java.io.IOException
import java.time.Instant
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import tech.intrador.tailterm.InMemoryHostKeyStore
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.MachineDirectory
import tech.intrador.tailterm.SeedQuery
import tech.intrador.tailterm.fakessh.FakeTailscaleSshServer
import tech.intrador.tailterm.session.FakeTailnet

/**
 * The editor's unsaved text across visits (ADR 0003). A visit that is only [abandoned] ends as the
 * process does when Android stops the app: nothing tells the browser it is over.
 */
class EditorDraftTest {
    @get:Rule
    val temporary = TemporaryFolder()

    private val drafts = InMemoryEditorDraftStore()
    private lateinit var server: FakeTailscaleSshServer
    private lateinit var note: File

    @Before
    fun startServer() {
        note = File(temporary.root, "note.txt").apply { writeText("original\n") }
        server = FakeTailscaleSshServer(sftpRoot = temporary.root.toPath())
    }

    @After
    fun stopServer() {
        server.close()
    }

    @Test
    fun unsavedTextComesBackWhenTheFileIsOpenedAfterTheAppWasStopped() = runBlocking {
        abandoned { it.edit("my draft"); awaitDraft("my draft") }

        visit { browser ->
            val editor = browser.openNote()

            assertEquals("my draft", editor.text)
            assertEquals(true, editor.recoveredDraft)
            assertEquals(EditorStatus.UNSAVED, editor.status)
            assertEquals("original\n", note.readText())
        }
    }

    @Test
    fun aDraftIsOnlyForItsOwnFileAndMachine() = runBlocking {
        File(temporary.root, "other.txt").writeText("other\n")
        abandoned { it.edit("my draft"); awaitDraft("my draft") }

        visit { browser -> assertEquals("other", browser.open("other.txt").text) }
        visit(machineName = "elsewhere") { browser -> assertEquals("original", browser.openNote().text) }
    }

    @Test
    fun savingARecoveredDraftWritesItAndForgetsIt() = runBlocking {
        abandoned { it.edit("my draft"); awaitDraft("my draft") }

        visit { browser ->
            browser.openNote()
            browser.send(EditorEvent.Save)
            val saved = browser.awaitEditor { it.justSaved }

            assertEquals(false, saved.recoveredDraft)
            assertEquals("my draft\n", note.readText())
            awaitDraft(null)
        }
        visit { browser -> assertEquals(false, browser.openNote().recoveredDraft) }
    }

    @Test
    fun aSaveThatFailedKeepsTheDraft() = runBlocking {
        abandoned { browser ->
            browser.edit("my draft")
            assertTrue(note.setWritable(false))
            browser.send(EditorEvent.Save)
            assertNotNull(browser.awaitEditor { it.saveError != null })
            awaitDraft("my draft")
        }
        note.setWritable(true)

        visit { browser -> assertEquals("my draft", browser.openNote().text) }
    }

    @Test
    fun textTypedDuringASaveIsKeptOverTheVersionJustSaved() = runBlocking {
        abandoned { browser ->
            browser.edit("first")
            browser.send(EditorEvent.Save)
            browser.edit("first and second")
            browser.awaitEditor { it.justSaved }
            awaitDraft("first and second")
            // The version on the Machine is now the one this app wrote, not a conflict.
            withTimeout(4_000) { while (draft()?.version?.size != "first\n".length.toLong()) delay(10) }
        }

        visit { browser ->
            assertEquals("first and second", browser.openNote().text)
            browser.send(EditorEvent.Save)
            browser.awaitEditor { it.justSaved }
            assertEquals("first and second\n", note.readText())
        }
    }

    @Test
    fun discardingOnTheWayOutForgetsTheDraft() = runBlocking {
        visit { browser ->
            browser.openNote()
            browser.edit("my draft")
            awaitDraft("my draft")
            browser.send(EditorEvent.Close)
            browser.send(EditorEvent.Discard)
            awaitDraft(null)
        }

        visit { browser -> assertEquals("original", browser.openNote().text) }
    }

    @Test
    fun discardingARecoveredDraftShowsTheMachinesTextReadyToEdit() = runBlocking {
        abandoned { it.edit("my draft"); awaitDraft("my draft") }
        note.writeText("on Machine\n")

        visit { browser ->
            val recovered = browser.openNote()
            browser.send(EditorEvent.DiscardDraft)

            val editor = checkNotNull(browser.state.value.editor)
            assertEquals("on Machine", editor.text)
            assertEquals(false, editor.recoveredDraft)
            assertEquals(false, editor.dirty)
            assertTrue(editor.textRevision != recovered.textRevision)
            awaitDraft(null)

            browser.edit("on Machine, edited")
            browser.send(EditorEvent.Save)
            browser.awaitEditor { it.justSaved }
            assertEquals("on Machine, edited\n", note.readText())
        }
    }

    @Test
    fun aDraftOverAFileChangedSinceIsAConflictAndWritesNothing() = runBlocking {
        abandoned { it.edit("my draft"); awaitDraft("my draft") }
        note.writeText("on Machine\n")

        visit { browser ->
            assertEquals("my draft", browser.openNote().text)
            browser.send(EditorEvent.Save)

            assertEquals("my draft", browser.awaitEditor { it.conflict }.text)
            assertEquals("on Machine\n", note.readText())

            browser.send(EditorEvent.Reload)
            val reloaded = browser.awaitEditor { !it.reloading && it.text == "on Machine" }
            assertEquals(false, reloaded.recoveredDraft)
            awaitDraft(null)
        }
    }

    @Test
    fun aDraftTheMachineAlreadyHoldsIsNotOffered() = runBlocking {
        abandoned { it.edit("my draft"); awaitDraft("my draft") }
        note.writeText("my draft\n")

        visit { browser ->
            val editor = browser.openNote()
            assertEquals(false, editor.recoveredDraft)
            assertEquals(false, editor.dirty)
            awaitDraft(null)
        }
    }

    @Test
    fun typingBackToTheSavedTextForgetsTheDraft() = runBlocking {
        visit { browser ->
            browser.openNote()
            browser.edit("my draft")
            awaitDraft("my draft")
            browser.edit("original")
            awaitDraft(null)
        }
    }

    @Test
    fun aVisitEndedWithoutAChoiceKeepsWhatWasJustTyped() = runBlocking {
        visit { browser ->
            browser.openNote()
            browser.edit("typed at the last moment")
        }

        visit { browser -> assertEquals("typed at the last moment", browser.openNote().text) }
    }

    @Test
    fun typingDoesNotWriteOnEveryKey() = runBlocking {
        val writes = AtomicInteger()
        val counting = object : EditorDraftStore by drafts {
            override suspend fun save(machine: String, path: String, draft: EditorDraft) {
                writes.incrementAndGet()
                drafts.save(machine, path, draft)
            }
        }
        visit(store = counting) { browser ->
            browser.openNote()
            val text = "a sentence typed at the phone's keyboard"
            for (end in 1..text.length) {
                browser.edit(text.take(end))
                delay(10)
            }
            awaitDraft(text)
            assertTrue("Expected a few writes for ${text.length} keys, saw ${writes.get()}", writes.get() <= 3)
        }
    }

    @Test
    fun theStoreIsNeverUsedOnTheThreadTheEditorTypesOn() = runBlocking {
        val threads = ConcurrentHashMap<String, Thread>()
        val recording = object : EditorDraftStore by drafts {
            override suspend fun load(machine: String, path: String): EditorDraft? {
                threads["load"] = Thread.currentThread()
                return drafts.load(machine, path)
            }

            override suspend fun save(machine: String, path: String, draft: EditorDraft) {
                threads["save"] = Thread.currentThread()
                drafts.save(machine, path, draft)
            }

            override suspend fun remove(machine: String, path: String) {
                threads["remove"] = Thread.currentThread()
                drafts.remove(machine, path)
            }
        }
        visit(store = recording) { browser ->
            browser.openNote()
            browser.edit("my draft")
            awaitDraft("my draft")
            browser.edit("original")
            awaitDraft(null)

            assertEquals(setOf("load", "save", "remove"), threads.keys.toSet())
            assertEquals(emptySet<String>(), threads.filterValues { it === Thread.currentThread() }.keys)
        }
    }

    @Test
    fun aRecoveredDraftTypedBackToTheMachinesTextIsNoLongerADraft() = runBlocking {
        abandoned { it.edit("my draft"); awaitDraft("my draft") }
        note.writeText("on Machine\n")

        visit { browser ->
            browser.openNote()
            browser.edit("on Machine")
            assertEquals(false, browser.state.value.editor?.recoveredDraft)
            awaitDraft(null)
        }
    }

    @Test
    fun typingNeverSettlesAConflictWithTheMachine() = runBlocking {
        // Each draft passes exactly through the text the Machine now holds.
        for (onMachine in listOf("my\n", "")) {
            note.writeText("original\n")
            abandoned { it.edit("my draft"); awaitDraft("my draft") }
            note.writeText(onMachine)

            visit { browser ->
                assertEquals("my draft", browser.openNote().text)
                browser.edit(onMachine.trim())
                browser.edit("my draft")
                browser.send(EditorEvent.Save)
                browser.awaitEditor { it.justSaved || it.conflict }
                assertEquals(onMachine, note.readText())

                browser.send(EditorEvent.CancelConflict)
                browser.edit(onMachine.trim())
                browser.edit("my draft")
                browser.send(EditorEvent.Save)
                browser.awaitEditor { it.justSaved || it.conflict }
                assertEquals(onMachine, note.readText())
            }
        }
    }

    @Test
    fun aStoreThatFailsNeverKeepsTheFileFromOpeningOrBeingSaved() = runBlocking {
        val broken = object : EditorDraftStore {
            override suspend fun load(machine: String, path: String) = throw IOException("unreadable")
            override suspend fun save(machine: String, path: String, draft: EditorDraft) = throw IOException("full")
            override suspend fun remove(machine: String, path: String) = throw IOException("full")
            override suspend fun removeAll(machine: String) = throw IOException("full")
        }
        visit(store = broken) { browser ->
            assertEquals("original", browser.openNote().text)
            browser.edit("my edit")
            browser.send(EditorEvent.Save)
            browser.awaitEditor { it.justSaved }
            assertEquals("my edit\n", note.readText())
        }
    }

    @Test
    fun removingAMachineForgetsItsDraftsAndNoOthers() = runBlocking {
        val directory = MachineDirectory(seedQuery = SeedQuery { null }, drafts = drafts)
        val machine = checkNotNull(directory.addManual("lab"))
        val draft = EditorDraft("text", FileVersion(1, null, ""), TextFormat(LineBreak.LF, true))
        drafts.save("lab", "/a.txt", draft)
        drafts.save("lab", "/b.txt", draft)
        drafts.save("lab-2", "/a.txt", draft)

        assertTrue(directory.removeManual(machine))

        assertNull(drafts.load("lab", "/a.txt"))
        assertNull(drafts.load("lab", "/b.txt"))
        assertNotNull(drafts.load("lab-2", "/a.txt"))
    }

    @Test
    fun aStoredDraftReadsBackAsItWasAndAnythingElseIsRefused() {
        val version = FileVersion(12, Instant.ofEpochSecond(1_766_000_000), "abc")
        val draft = EditorDraft("á \"quoted\"\n\r\ttext 🙂", version, TextFormat(LineBreak.CRLF, finalNewline = false))

        val read = EditorDraftJson.decode(EditorDraftJson.encode(draft))

        assertEquals(draft.text, read.text)
        assertEquals(version, read.version)
        assertEquals(draft.format, read.format)
        assertNull(EditorDraftJson.decode(EditorDraftJson.encode(EditorDraft("", version.copy(modifiedAt = null), draft.format))).version.modifiedAt)
        for (payload in listOf("", "{}", "not a draft")) {
            assertTrue(runCatching { EditorDraftJson.decode(payload) }.exceptionOrNull() is IllegalArgumentException)
        }
    }

    private suspend fun draft(): EditorDraft? = drafts.load("lab", "/note.txt")

    private suspend fun awaitDraft(text: String?) = withTimeout(4_000) { while (draft()?.text != text) delay(10) }

    private fun browser(scope: CoroutineScope, store: EditorDraftStore, machineName: String) = FileBrowser(
        connector = RemoteFilesConnector(
            port = server.port,
            resolver = FakeTailnet.default.resolver,
            dial = FakeTailnet.default.dial,
            hostKeys = InMemoryHostKeyStore(),
        ),
        machine = Machine(server.host, loginUser = "alex", name = machineName, hostKeys = listOf(server.hostKeyLine)),
        scope = scope,
        drafts = store,
    )

    private suspend fun FileBrowser.start() {
        dispatch(FileBrowserEvent.Start)
        withTimeout(15_000) { state.first { !it.loading } }
    }

    /** One visit, ended as leaving the file browser ends it. */
    private suspend fun CoroutineScope.visit(
        machineName: String = "lab",
        store: EditorDraftStore = drafts,
        test: suspend (FileBrowser) -> Unit,
    ) {
        val browser = browser(this, store, machineName)
        browser.start()
        try {
            test(browser)
        } finally {
            browser.dispatch(FileBrowserEvent.Close)
        }
    }

    /** A visit with `note.txt` open whose process is stopped after [test]. */
    private suspend fun CoroutineScope.abandoned(test: suspend (FileBrowser) -> Unit) {
        val process = CoroutineScope(coroutineContext + Job())
        val browser = browser(process, drafts, "lab")
        browser.start()
        browser.openNote()
        test(browser)
        process.cancel()
    }

    private suspend fun FileBrowser.openNote(): EditorState = open("note.txt")

    private suspend fun FileBrowser.open(name: String): EditorState {
        dispatch(FileBrowserEvent.Open(state.value.entries.single { it.name == name }))
        return awaitEditor { !it.loading }
    }

    private fun FileBrowser.edit(text: String) = send(EditorEvent.Edit(text))

    private fun FileBrowser.send(event: EditorEvent) = dispatch(FileBrowserEvent.Editor(event))

    private suspend fun FileBrowser.awaitEditor(predicate: (EditorState) -> Boolean): EditorState =
        checkNotNull(withTimeout(15_000) { state.first { it.editor?.let(predicate) == true } }.editor)
}
