package tech.intrador.tailterm

import java.io.File
import java.io.IOException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import tech.intrador.tailterm.fakessh.FakeTailscaleSshServer
import tech.intrador.tailterm.files.EditorDraft
import tech.intrador.tailterm.files.EditorDraftStore
import tech.intrador.tailterm.files.EditorEvent
import tech.intrador.tailterm.files.FileBrowser
import tech.intrador.tailterm.files.FileBrowserEvent
import tech.intrador.tailterm.files.HostKeyAccess
import tech.intrador.tailterm.files.InMemoryEditorDraftStore
import tech.intrador.tailterm.files.RemoteFilesConnector
import tech.intrador.tailterm.files.RemoteFilesOpenResult
import tech.intrador.tailterm.session.FakeTailnet
import tech.intrador.tailterm.session.SessionEvent
import tech.intrador.tailterm.session.SshSessionConnector

/**
 * A manual Machine removed while a Session or the File browser still uses it: nothing they learn
 * afterwards is stored, so adding it again asks the owner to confirm its host key again.
 */
class RemovedMachineTest {
    @get:Rule
    val temporary = TemporaryFolder()

    private val hostKeys = InMemoryHostKeyStore()
    private val drafts = InMemoryEditorDraftStore()
    private val manual = InMemoryManualMachineStore()
    private val records = MachineRecords(manual)
    private lateinit var server: FakeTailscaleSshServer

    @Before
    fun startServer() {
        File(temporary.root, "note.txt").writeText("original\n")
        server = FakeTailscaleSshServer(sftpRoot = temporary.root.toPath())
    }

    @After
    fun stopServer() = server.close()

    private fun directory(hostKeys: HostKeyStore = this.hostKeys, drafts: EditorDraftStore = this.drafts) = MachineDirectory(
        seedQuery = SeedQuery { null }, hostKeys = hostKeys, manualMachines = manual, drafts = drafts, records = records,
    )

    private fun sessions(hostKeys: HostKeyStore = this.hostKeys) = SshSessionConnector(
        port = server.port, hostKeys = hostKeys, records = records,
        resolver = FakeTailnet.default.resolver, dial = FakeTailnet.default.dial,
    )

    private fun files() = RemoteFilesConnector(
        port = server.port, hostKeys = hostKeys, records = records,
        resolver = FakeTailnet.default.resolver, dial = FakeTailnet.default.dial,
    )

    private suspend fun MachineDirectory.add(name: String) = checkNotNull(addManual(name))

    @Test
    fun aHostKeyConfirmedAfterTheRemovalIsNotRememberedAndAddingAgainAsksAgain() = runBlocking {
        val directory = directory()
        val machine = directory.add("homelab")
        val session = sessions().open(machine)
        val events = Events(session, this)
        events.next<SessionEvent.HostKeyReceived>()

        assertTrue(directory.removeManual(machine))
        session.acceptHostKey()
        events.next<SessionEvent.Connected>()

        assertEquals(emptyList<String>(), hostKeys.remembered("homelab"))
        session.close()
        events.cancel()
        assertAsksForTheKeyAndRemembersIt(directory.add("homelab"))
    }

    @Test
    fun aPromptFromBeforeTheRemovalDoesNotAnswerForTheMachineAddedAgain() = runBlocking {
        val directory = directory()
        val machine = directory.add("homelab")
        val session = sessions().open(machine)
        val events = Events(session, this)
        events.next<SessionEvent.HostKeyReceived>()

        directory.removeManual(machine)
        val again = directory.add("homelab")
        session.acceptHostKey()
        events.next<SessionEvent.Connected>()

        assertEquals(emptyList<String>(), hostKeys.remembered("homelab"))
        session.close()
        events.cancel()
        assertAsksForTheKeyAndRemembersIt(again)
    }

    @Test
    fun aReconnectThatStartsAfterTheRemovalRemembersNothing() = runBlocking {
        val directory = directory()
        val machine = directory.add("homelab")
        directory.removeManual(machine)

        // As a tab left open reconnects: the directory no longer has the Machine, so it stays as it was.
        val session = sessions().open(directory.current(machine))
        val events = Events(session, this)
        events.next<SessionEvent.HostKeyReceived>()
        session.acceptHostKey()
        events.next<SessionEvent.Connected>()

        assertEquals(emptyList<String>(), hostKeys.remembered("homelab"))
        session.close()
        events.cancel()
    }

    @Test
    fun aHostKeyConfirmedInTheFileBrowserAfterTheRemovalIsNotRemembered() = runBlocking {
        val directory = directory()
        val machine = directory.add("homelab")
        val shown = CompletableDeferred<Unit>()
        val answer = CompletableDeferred<Boolean>()
        val opening = async {
            files().open(machine, HostKeyAccess.Confirm { shown.complete(Unit); answer.await() })
        }
        shown.await()

        directory.removeManual(machine)
        answer.complete(true)
        (opening.await() as RemoteFilesOpenResult.Opened).files.close()

        assertEquals(emptyList<String>(), hostKeys.remembered("homelab"))
    }

    @Test
    fun aHostKeyBeingStoredAsTheRemovalStartsIsForgottenToo() = runBlocking {
        val writing = CompletableDeferred<Unit>()
        val finish = CompletableDeferred<Unit>()
        val slow = object : HostKeyStore by hostKeys {
            override suspend fun remember(machine: String, keys: List<String>) {
                if (keys.isNotEmpty()) {
                    writing.complete(Unit)
                    finish.await()
                }
                hostKeys.remember(machine, keys)
            }
        }
        val directory = directory(hostKeys = slow)
        val machine = directory.add("homelab")
        val session = sessions(slow).open(machine)
        val events = Events(session, this)
        events.next<SessionEvent.HostKeyReceived>()
        session.acceptHostKey()
        writing.await()

        val removing = launch { directory.removeManual(machine) }
        delay(50)
        assertFalse("the removal waits for the write", removing.isCompleted)
        finish.complete(Unit)
        removing.join()
        events.next<SessionEvent.Connected>()

        assertEquals(emptyList<String>(), hostKeys.remembered("homelab"))
        session.close()
        events.cancel()
    }

    @Test
    fun removingOneMachineLeavesThePromptAndTheDraftsOfAnother() = runBlocking {
        val directory = directory()
        val removed = directory.add("homelab")
        val kept = directory.add("workshop")
        val session = sessions().open(kept)
        val events = Events(session, this)
        events.next<SessionEvent.HostKeyReceived>()

        directory.removeManual(removed)
        session.acceptHostKey()
        events.next<SessionEvent.Connected>()

        assertEquals(listOf(server.hostKeyLine), hostKeys.remembered("workshop"))
        val browser = editing(kept)
        browser.dispatch(FileBrowserEvent.Close)
        withTimeout(4_000) { while (drafts.load("workshop", "/note.txt") == null) delay(10) }
        session.close()
        events.cancel()
    }

    @Test
    fun aRemovalThatFailsLetsAPromptStillBeAnswered() = runBlocking {
        val failing = object : EditorDraftStore by drafts {
            override suspend fun removeAll(machine: String) = throw IOException("full")
        }
        val directory = directory(drafts = failing)
        val machine = directory.add("homelab")
        val session = sessions().open(machine)
        val events = Events(session, this)
        events.next<SessionEvent.HostKeyReceived>()

        assertTrue(runCatching { directory.removeManual(machine) }.exceptionOrNull() is IOException)
        session.acceptHostKey()
        events.next<SessionEvent.Connected>()

        assertEquals(listOf(server.hostKeyLine), hostKeys.remembered("homelab"))
        session.close()
        events.cancel()
    }

    @Test
    fun aDraftOfAVisitStillOpenAtTheRemovalIsNotStored() = runBlocking {
        val directory = directory()
        val machine = directory.add("homelab")
        hostKeys.remember("homelab", listOf(server.hostKeyLine))
        val saves = CountedSaves()
        val browser = editing(machine, saves)

        directory.removeManual(machine)
        directory.add("homelab")
        browser.dispatch(FileBrowserEvent.Close)
        // The write at the end of the visit has nothing to wait for but the disk.
        delay(500)

        assertEquals(0, saves.count)
        assertNull(drafts.load("homelab", "/note.txt"))
    }

    @Test
    fun aDraftBeingStoredAsTheRemovalStartsIsForgottenToo() = runBlocking {
        val directory = directory()
        val machine = directory.add("homelab")
        hostKeys.remember("homelab", listOf(server.hostKeyLine))
        val saves = CountedSaves(finish = CompletableDeferred())
        val browser = editing(machine, saves)
        browser.dispatch(FileBrowserEvent.Close)
        saves.started.await()

        val removing = launch { directory.removeManual(machine) }
        delay(50)
        assertFalse("the removal waits for the write", removing.isCompleted)
        saves.finish.complete(Unit)
        removing.join()

        assertEquals(1, saves.count)
        assertNull(drafts.load("homelab", "/note.txt"))
    }

    @Test
    fun optionsSavedAfterTheRemovalAreNotStored() = runBlocking {
        val stored = mutableMapOf<String, MachineOptions>()
        val options = object : MachineOptionsStore {
            override suspend fun read() = stored.toMap()
            override suspend fun save(machine: String, options: MachineOptions) {
                stored[machine] = options
            }
        }
        val directory = MachineDirectory(
            seedQuery = SeedQuery { null }, machineOptions = options, manualMachines = manual, records = records,
        )
        val removed = directory.add("homelab")
        val kept = directory.add("laptop")
        directory.removeManual(removed)

        directory.saveOptions(removed, MachineOptions("root"))
        directory.saveOptions(kept, MachineOptions("operator"))

        assertEquals(MachineOptions(), directory.optionsFor(removed))
        assertEquals(MachineOptions("operator"), directory.optionsFor(kept))
    }

    private suspend fun CoroutineScope.assertAsksForTheKeyAndRemembersIt(machine: Machine) {
        val session = sessions().open(machine)
        val events = Events(session, this)
        events.next<SessionEvent.HostKeyReceived>()
        session.acceptHostKey()
        events.next<SessionEvent.Connected>()
        assertEquals(listOf(server.hostKeyLine), hostKeys.remembered(machine.name))
        session.close()
        events.cancel()
    }

    /** A visit to [machine] with unsaved text in `note.txt`, not stored yet. */
    private suspend fun CoroutineScope.editing(machine: Machine, store: EditorDraftStore = drafts): FileBrowser {
        val browser = FileBrowser(files(), machine, this, drafts = store, records = records)
        browser.dispatch(FileBrowserEvent.Start)
        withTimeout(15_000) { browser.state.first { !it.loading && it.entries.isNotEmpty() } }
        browser.dispatch(FileBrowserEvent.Open(browser.state.value.entries.single { it.name == "note.txt" }))
        withTimeout(15_000) { browser.state.first { it.editor?.loading == false } }
        browser.dispatch(FileBrowserEvent.Editor(EditorEvent.Edit("unsaved")))
        return browser
    }

    private inner class CountedSaves(val finish: CompletableDeferred<Unit> = CompletableDeferred(Unit)) : EditorDraftStore by drafts {
        val started = CompletableDeferred<Unit>()

        @Volatile
        var count = 0

        override suspend fun save(machine: String, path: String, draft: EditorDraft) {
            started.complete(Unit)
            finish.await()
            drafts.save(machine, path, draft)
            count++
        }
    }
}
