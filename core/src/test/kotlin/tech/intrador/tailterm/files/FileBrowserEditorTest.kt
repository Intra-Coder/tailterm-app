package tech.intrador.tailterm.files

import java.io.File
import java.io.IOException
import java.nio.file.AccessDeniedException
import java.nio.file.Files
import java.nio.file.NoSuchFileException
import java.nio.file.Path
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import org.apache.sshd.server.session.ServerSession
import org.apache.sshd.sftp.server.AbstractSftpEventListenerAdapter
import org.apache.sshd.sftp.server.FileHandle
import org.apache.sshd.sftp.server.SftpEventListener
import org.connectbot.sshlib.SftpClient
import org.connectbot.sshlib.SftpFileHandle
import org.connectbot.sshlib.SftpResult
import org.connectbot.sshlib.transport.TransportException
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import tech.intrador.tailterm.InMemoryHostKeyStore
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.fakessh.FakeTailscaleSshServer
import tech.intrador.tailterm.session.FakeTailnet

class FileBrowserEditorTest {
    @get:Rule
    val temporary = TemporaryFolder()

    @Test
    fun markdownOpensInPreviewAndPlainTextOpensInEdit() = runBlocking {
        file("note.md").writeText("# Note")
        file("note.txt").writeText("Note")

        withBrowser { browser, _ ->
            assertEquals(true, browser.openText("note.md").previewing)
            browser.editor(EditorEvent.TogglePreview)
            assertEquals(false, browser.state.value.editor?.previewing)
            browser.editor(EditorEvent.Close)

            assertEquals(false, browser.openText("note.txt").previewing)
            browser.editor(EditorEvent.TogglePreview)
            assertEquals(false, browser.state.value.editor?.previewing)
        }
    }

    @Test
    fun aboveLimitIsRefusedFromTheListingButExactlyOneMibOpens() = runBlocking {
        file("big.md").writeText("a".repeat(1_048_577))
        file("limit.txt").writeText("a".repeat(1_048_576))

        withBrowser { browser, _ ->
            val listing = browser.state.value
            val big = listing.entries.single { it.name == "big.md" }
            // A stat would fail now; the listed size must already be enough to refuse the tap.
            assertTrue(file("big.md").delete())
            browser.dispatch(FileBrowserEvent.Open(big))

            val refused = browser.state.value
            assertNull(refused.editor)
            assertEquals(listing.path, refused.path)
            assertEquals(listing.entries, refused.entries)
            assertEquals(EditorOpenRefusal(big, RemoteFilesError.TooLarge(1_048_577)), refused.editorOpenRefusal)

            browser.dispatch(FileBrowserEvent.DismissEditorOpenRefusal)
            assertNull(browser.state.value.editorOpenRefusal)
            assertEquals(1_048_576, browser.openText("limit.txt").text.length)
        }
    }

    @Test
    fun aListedLinkUsesItsListedTargetSizeForTheRefusal() = runBlocking {
        val note = file("big.md").apply { writeText("a".repeat(1_048_577)) }
        Files.createSymbolicLink(file("note-link").toPath(), Path.of(note.name))
        withBrowser { browser, _ ->
            val link = browser.state.value.entries.single { it.name == "note-link" }
            note.writeText("now small")
            browser.dispatch(FileBrowserEvent.Open(link))

            val refused = browser.await { !it.loading }
            assertNull(refused.editor)
            assertEquals("/note-link", refused.editorOpenRefusal?.entry?.path)
            assertEquals(RemoteFilesError.TooLarge(1_048_577), refused.editorOpenRefusal?.error)
        }
    }

    @Test
    fun crlfPasteUsesTheFilesLineBreakWithoutChangingAnExistingCarriageReturn() = runBlocking {
        val crlf = file("windows.txt").apply { writeText("keep\r\r\nreplace\r\nend\r\n") }
        val lf = file("unix.txt").apply { writeText("start\nreplace\nend\n") }

        withBrowser { browser, _ ->
            assertEquals("keep\r\nreplace\nend", browser.openText(crlf.name).text)
            browser.replaceText(6, 13, "new\r\nlines")
            browser.editor(EditorEvent.Save)
            browser.await { it.editor?.justSaved == true }
            assertArrayEquals("keep\r\r\nnew\r\nlines\r\nend\r\n".toByteArray(), crlf.readBytes())
            browser.editor(EditorEvent.Close)

            assertEquals("start\nreplace\nend", browser.openText(lf.name).text)
            browser.replaceText(6, 14, "new\r\nlines\r\n")
            browser.editor(EditorEvent.Save)
            browser.await { it.editor?.justSaved == true }
            assertArrayEquals("start\nnew\nlines\nend\n".toByteArray(), lf.readBytes())
        }
    }

    @Test
    fun pastingBeforeALiteralCarriageReturnKeepsItInACrlfFile() = runBlocking {
        val note = file("windows.txt").apply { writeText("A\r\r\nB\r\n") }
        withBrowser { browser, _ ->
            browser.openText(note.name)
            browser.replaceText(1, 1, "\r\nX")
            browser.editor(EditorEvent.Save)
            browser.await { it.editor?.justSaved == true }
            assertArrayEquals("A\r\nX\r\r\nB\r\n".toByteArray(), note.readBytes())
        }
    }

    @Test
    fun pastingBeforeALiteralCarriageReturnKeepsItInAnLfFile() = runBlocking {
        val note = file("unix.txt").apply { writeText("A\rB\nC\n") }
        withBrowser { browser, _ ->
            browser.openText(note.name)
            browser.replaceText(1, 1, "\r\nX")
            browser.editor(EditorEvent.Save)
            browser.await { it.editor?.justSaved == true }
            assertArrayEquals("A\nX\rB\nC\n".toByteArray(), note.readBytes())
        }
    }

    @Test
    fun leavingDirtyTextCanContinueEditingOrDiscardWithoutWriting() = runBlocking {
        val note = file("note.txt").apply { writeText("original\n") }
        withBrowser { browser, _ ->
            browser.openText(note.name)
            browser.editor(EditorEvent.Edit("my edit"))
            browser.editor(EditorEvent.Close)
            assertEquals(true, browser.state.value.editor?.confirmingLeave)

            browser.editor(EditorEvent.KeepEditing)
            assertEquals(false, browser.state.value.editor?.confirmingLeave)
            assertEquals("my edit", browser.state.value.editor?.text)
            browser.editor(EditorEvent.Close)
            browser.editor(EditorEvent.Discard)

            assertNull(browser.state.value.editor)
            assertEquals("original\n", note.readText())
        }
    }

    @Test
    fun saveAndCloseSavesThenLeaves() = runBlocking {
        val note = file("note.txt").apply { writeText("original\n") }
        withBrowser { browser, _ ->
            browser.openText(note.name)
            browser.editor(EditorEvent.Edit("my edit"))
            browser.editor(EditorEvent.Close)
            assertEquals(true, browser.state.value.editor?.confirmingLeave)

            browser.editor(EditorEvent.SaveAndClose)
            browser.await { it.editor == null }
            assertEquals("my edit\n", note.readText())
        }
    }

    @Test
    fun saveAndCloseWaitsForASaveInFlightAndSavesWhatWasTypedSince() = runBlocking {
        val note = file("note.txt").apply { writeText("original\n") }
        val writeStarted = CountDownLatch(1)
        val releaseWrite = CountDownLatch(1)
        withBrowser(listener = onWrite {
            writeStarted.countDown()
            releaseWrite.await(15, TimeUnit.SECONDS)
        }) { browser, _ ->
            browser.openText(note.name)
            browser.editor(EditorEvent.Edit("first"))
            browser.editor(EditorEvent.Save)
            assertTrue(withContext(Dispatchers.IO) { writeStarted.await(15, TimeUnit.SECONDS) })
            browser.editor(EditorEvent.Edit("first and second"))
            browser.editor(EditorEvent.Close)
            assertEquals(true, browser.state.value.editor?.confirmingLeave)

            browser.editor(EditorEvent.SaveAndClose)
            assertEquals(false, browser.state.value.editor?.confirmingLeave)
            assertEquals(EditorStatus.SAVING, browser.state.value.editor?.status)
            releaseWrite.countDown()
            browser.await { it.editor == null }
            assertEquals("first and second\n", note.readText())
        }
    }

    @Test
    fun aSaveAndCloseThatFailsStaysInTheEditorWithTheErrorAndTheText() = runBlocking {
        val note = file("note.txt").apply { writeText("original\n") }
        withBrowser { browser, _ ->
            browser.openText(note.name)
            browser.editor(EditorEvent.Edit("my edit"))
            assertTrue(note.setWritable(false))
            browser.editor(EditorEvent.Close)
            browser.editor(EditorEvent.SaveAndClose)

            val failed = checkNotNull(browser.await { it.editor?.saving == false }.editor)
            assertEquals(RemoteFilesError.PermissionDenied, failed.saveError)
            assertEquals("my edit", failed.text)
            assertEquals(false, failed.confirmingLeave)
            assertEquals(EditorStatus.UNSAVED, failed.status)
            assertEquals("original\n", note.readText())

            // The failed attempt does not leave a close pending behind it.
            assertTrue(note.setWritable(true))
            browser.editor(EditorEvent.Save)
            val saved = checkNotNull(browser.await { it.editor?.justSaved == true }.editor)
            assertEquals("my edit", saved.text)
            assertEquals("my edit\n", note.readText())
        }
    }

    @Test
    fun aSaveAndCloseOverADroppedConnectionStaysInTheEditorWithTheText() = runBlocking {
        val note = file("note.txt").apply { writeText("original\n") }
        val connectedSession = CompletableDeferred<ServerSession>()
        withBrowser(onRead = { connectedSession.complete(it) }) { browser, server ->
            browser.openText(note.name)
            browser.editor(EditorEvent.Edit("my edit"))
            connectedSession.await().ioSession.close(true)
            withContext(Dispatchers.IO) { server.awaitSftpSessionClosed(10.seconds) }

            browser.editor(EditorEvent.Close)
            browser.editor(EditorEvent.SaveAndClose)
            val failed = checkNotNull(browser.await { it.editor?.saving == false }.editor)
            assertTrue(failed.saveError is RemoteFilesError.Disconnected)
            assertEquals("my edit", failed.text)
            assertEquals(true, failed.dirty)
            assertEquals("original\n", note.readText())
        }
    }

    @Test
    fun aSaveAndCloseDroppedDuringItsWriteStaysInTheEditorWithTheText() = runBlocking {
        val note = file("note.txt").apply { writeText("original\n") }
        val connectedSession = CompletableDeferred<ServerSession>()
        val dropped = AtomicBoolean(false)
        val dropDuringWrite = { sftp: SftpClient ->
            object : SftpClient by sftp {
                override suspend fun write(handle: SftpFileHandle, offset: Long, data: ByteArray): SftpResult<Unit> {
                    // The connection goes away while the write is being sent: sshlib throws from its
                    // closed request queue (SftpDispatcher.request) instead of returning an IoError.
                    connectedSession.await().ioSession.close(true)
                    dropped.set(true)
                    throw TransportException("Transport lost while sending a write")
                }
            }
        }
        withBrowser(onRead = { connectedSession.complete(it) }, wrapSftp = dropDuringWrite) { browser, _ ->
            browser.openText(note.name)
            browser.editor(EditorEvent.Edit("my edit"))
            browser.editor(EditorEvent.Close)
            browser.editor(EditorEvent.SaveAndClose)

            val failed = checkNotNull(browser.await { it.editor?.saving == false }.editor)
            assertTrue("The connection should drop during the write", dropped.get())
            assertTrue("Expected a disconnect, got ${failed.saveError}", failed.saveError is RemoteFilesError.Disconnected)
            assertEquals("my edit", failed.text)
            assertEquals(true, failed.dirty)
            assertEquals(false, failed.closingAfterSave)
            assertEquals("original\n", note.readText())
        }
    }

    @Test
    fun aSaveAndCloseThatConflictsShowsTheConflictWarningInTheEditor() = runBlocking {
        val note = file("note.txt").apply { writeText("original\n") }
        withBrowser { browser, _ ->
            browser.openText(note.name)
            browser.editor(EditorEvent.Edit("my revision"))
            note.writeText("on Machine\n")
            browser.editor(EditorEvent.Close)
            browser.editor(EditorEvent.SaveAndClose)

            val conflict = checkNotNull(browser.await { it.editor?.conflict == true }.editor)
            assertEquals("my revision", conflict.text)
            assertEquals(false, conflict.confirmingLeave)
            assertEquals("on Machine\n", note.readText())

            // Sobrescrever there is a plain save: the editor stays open.
            browser.editor(EditorEvent.Overwrite)
            val saved = browser.await { it.editor?.justSaved == true }
            assertEquals("my revision", saved.editor?.text)
            assertEquals("my revision\n", note.readText())
        }
    }

    @Test
    fun cancellingAConflictKeepsTheDraftAndTheConflictAndWritesNothing() = runBlocking {
        val note = file("note.txt").apply { writeText("original\n") }
        val writes = AtomicInteger()
        withBrowser(listener = onWrite { writes.incrementAndGet() }) { browser, _ ->
            browser.openText(note.name)
            browser.editor(EditorEvent.Edit("my revision"))
            note.writeText("on Machine\n")
            browser.editor(EditorEvent.Save)
            browser.await { it.editor?.conflict == true }
            val writesBeforeCancel = writes.get()

            browser.editor(EditorEvent.CancelConflict)
            val cancelled = checkNotNull(browser.state.value.editor)
            assertEquals(false, cancelled.conflict)
            assertEquals(true, cancelled.conflictPending)
            assertEquals("my revision", cancelled.text)
            assertEquals(true, cancelled.dirty)

            browser.editor(EditorEvent.Edit("my revision, copied"))
            browser.editor(EditorEvent.Save)
            val again = checkNotNull(browser.await { it.editor?.conflict == true }.editor)
            assertEquals("my revision, copied", again.text)
            assertEquals(writesBeforeCancel, writes.get())
            assertEquals("on Machine\n", note.readText())
        }
    }

    @Test
    fun reloadingFromTheConflictWarningReplacesTheTextWithoutASecondStep() = runBlocking {
        val note = file("note.txt").apply { writeText("original\n") }
        withBrowser { browser, _ ->
            browser.openText(note.name)
            browser.editor(EditorEvent.Edit("my revision"))
            note.writeText("on Machine\n")
            browser.editor(EditorEvent.Save)
            browser.await { it.editor?.conflict == true }

            browser.editor(EditorEvent.Reload)
            val reloaded = checkNotNull(browser.await { it.editor?.text == "on Machine" }.editor)
            assertEquals(false, reloaded.conflict)
            assertEquals(false, reloaded.conflictPending)
            assertEquals(false, reloaded.dirty)
            assertEquals("on Machine\n", note.readText())

            // The reloaded version is the new base: a save goes straight through.
            browser.editor(EditorEvent.Edit("on Machine, edited"))
            browser.editor(EditorEvent.Save)
            browser.await { it.editor?.justSaved == true }
            assertEquals("on Machine, edited\n", note.readText())
        }
    }

    @Test
    fun overwritingFromTheConflictWarningSavesOverTheChangedFile() = runBlocking {
        val note = file("note.txt").apply { writeText("original\n") }
        withBrowser { browser, _ ->
            browser.openText(note.name)
            browser.editor(EditorEvent.Edit("my revision"))
            note.writeText("on Machine\n")
            browser.editor(EditorEvent.Save)
            browser.await { it.editor?.conflict == true }

            browser.editor(EditorEvent.Overwrite)
            val saved = checkNotNull(browser.await { it.editor?.justSaved == true }.editor)
            assertEquals(false, saved.dirty)
            assertEquals(false, saved.conflictPending)
            assertEquals(EditorStatus.SAVED, saved.status)
            assertEquals("my revision\n", note.readText())
        }
    }

    @Test
    fun theStatusReadsUnsavedThenSavingThenSaved() = runBlocking {
        val note = file("note.txt").apply { writeText("original\n") }
        val releaseWrite = CountDownLatch(1)
        withBrowser(listener = onWrite { releaseWrite.await(15, TimeUnit.SECONDS) }) { browser, _ ->
            assertNull(browser.openText(note.name).status)
            browser.editor(EditorEvent.Edit("my edit"))
            assertEquals(EditorStatus.UNSAVED, browser.state.value.editor?.status)
            browser.editor(EditorEvent.Save)
            assertEquals(EditorStatus.SAVING, browser.state.value.editor?.status)
            releaseWrite.countDown()
            assertEquals(EditorStatus.SAVED, browser.await { it.editor?.saving == false }.editor?.status)
            browser.editor(EditorEvent.Edit("my edit, more"))
            assertEquals(EditorStatus.UNSAVED, browser.state.value.editor?.status)
        }
    }

    @Test
    fun aChangedHostKeyStillWarnsAfterTheOwnerKeepsTyping() = runBlocking {
        val note = file("note.txt").apply { writeText("original\n") }
        withBrowser { browser, server ->
            browser.openText(note.name)
            browser.editor(EditorEvent.Edit("my revision"))
            server.changeHostKey(FakeTailscaleSshServer.generateHostKey())
            server.rekey()
            withContext(Dispatchers.IO) { server.awaitSftpSessionClosed(10.seconds) }

            browser.editor(EditorEvent.Save)
            val failed = browser.await { it.editor?.saving == false }.editor
            assertNull(failed?.saveError)
            val notice = checkNotNull(failed?.hostKeyMismatch)
            assertEquals(server.hostKeyFingerprint, notice.presented.fingerprint)
            assertEquals(false, browser.editor(EditorEvent.AcknowledgeMismatch))
            assertEquals(true, browser.state.value.editor?.confirmingLeave)
            browser.editor(EditorEvent.KeepEditing)
            browser.editor(EditorEvent.Edit("my revision, continued"))

            val editing = browser.state.value.editor
            assertEquals(true, editing?.hostKeyMismatchSeen)
            assertEquals(notice, editing?.hostKeyMismatch)
            assertEquals("my revision, continued", editing?.text)
            assertEquals(false, editing?.canSave)
            browser.editor(EditorEvent.Save)
            assertEquals("original\n", note.readText())
            assertTrue(server.execRequests.isEmpty())
        }
    }

    @Test
    fun aMismatchOnReconnectReplacesTheDisconnectedSaveNotice() = runBlocking {
        reconnectAfterDraftOperationFails(reload = false)
    }

    @Test
    fun aMismatchOnReconnectReplacesTheDisconnectedReloadNotice() = runBlocking {
        reconnectAfterDraftOperationFails(reload = true)
    }

    private suspend fun CoroutineScope.reconnectAfterDraftOperationFails(reload: Boolean) {
        val note = file("note.txt").apply { writeText("original\n") }
        val connectedSession = CompletableDeferred<ServerSession>()
        withBrowser(onRead = { connectedSession.complete(it) }) { browser, server ->
            browser.openText(note.name)
            browser.editor(EditorEvent.Edit("my draft"))
            if (reload) {
                note.writeText("on Machine\n")
                browser.editor(EditorEvent.Save)
                browser.await { it.editor?.conflict == true }
            }

            connectedSession.await().ioSession.close(true)
            withContext(Dispatchers.IO) { server.awaitSftpSessionClosed(10.seconds) }
            browser.editor(if (reload) EditorEvent.Reload else EditorEvent.Save)
            val disconnected = checkNotNull(browser.await { it.editor?.let { !it.saving && !it.reloading } == true }.editor)
            assertTrue((if (reload) disconnected.reloadError else disconnected.saveError) is RemoteFilesError.Disconnected)
            assertNull(disconnected.hostKeyMismatch)

            val loginAttempts = server.authAttempts
            server.changeHostKey(FakeTailscaleSshServer.generateHostKey())
            browser.dispatch(FileBrowserEvent.Reconnect)
            val refused = checkNotNull(browser.await { it.editor?.hostKeyMismatch != null }.editor)
            val mismatch = checkNotNull(refused.hostKeyMismatch)
            assertEquals(server.hostKeyFingerprint, mismatch.presented.fingerprint)
            assertEquals(loginAttempts, server.authAttempts)
            assertNull(refused.saveError)
            assertNull(refused.reloadError)
            assertEquals(false, refused.canSave)
            assertEquals(false, browser.dispatch(FileBrowserEvent.Reconnect))
            assertEquals(false, browser.editor(EditorEvent.AcknowledgeMismatch))
            assertEquals(true, browser.state.value.editor?.confirmingLeave)
            browser.editor(EditorEvent.KeepEditing)
            assertEquals("my draft", browser.state.value.editor?.text)
            browser.editor(EditorEvent.Edit("my draft continued"))
            assertEquals(mismatch, browser.state.value.editor?.hostKeyMismatch)
            assertEquals("my draft continued", browser.state.value.editor?.text)
            assertEquals(if (reload) "on Machine\n" else "original\n", note.readText())
        }
    }

    @Test
    fun retryReadOpensTheSameMissingFileAfterItReturns() = runBlocking {
        val note = file("note.txt").apply { writeText("original") }
        val missingOnRead = AtomicBoolean(true)
        withBrowser(onRead = {
            if (missingOnRead.get()) throw NoSuchFileException(note.name)
        }) { browser, server ->
            val missing = browser.openText(note.name)
            assertEquals(RemoteFilesError.NotFound, missing.readError)
            assertEquals("/note.txt", missing.entry.path)

            note.writeText("restored")
            missingOnRead.set(false)
            browser.editor(EditorEvent.RetryRead)
            val reRead = browser.await { it.editor?.loading == false }.editor
            assertNull(reRead?.readError)
            assertEquals("restored", reRead?.text)
            assertEquals(1, server.sftpConnections.size)
        }
    }

    @Test
    fun retryReadReconnectsAndOpensTheSameFileEvenIfTheListingCannotReload() = runBlocking {
        val note = file("note.txt").apply { writeText("original") }
        val folder = temporary.newFolder("docs")
        val dropNextRead = AtomicBoolean(true)
        withBrowser(onRead = { session ->
            if (dropNextRead.getAndSet(false)) {
                session.ioSession.close(true)
                throw IOException("connection dropped")
            }
        }) { browser, server ->
            browser.dispatch(FileBrowserEvent.GoTo("/docs"))
            browser.await { it.path == "/docs" && !it.loading }
            browser.dispatch(FileBrowserEvent.JumpTo("/${note.name}"))
            val failed = checkNotNull(browser.await { it.editor?.loading == false }.editor)
            assertTrue(failed.readError is RemoteFilesError.Disconnected)
            assertTrue(folder.delete())

            browser.editor(EditorEvent.RetryRead)
            val retried = browser.await { !it.loading && it.editor?.loading == false }
            assertEquals(
                FileBrowserFailure(FileBrowserTarget("/docs", FileBrowserTargetKind.FOLDER), RemoteFilesError.NotFound),
                retried.listingFailure,
            )
            assertNull(retried.editor?.readError)
            assertEquals("/note.txt", retried.editor?.entry?.path)
            assertEquals("original", retried.editor?.text)
            assertEquals(2, server.sftpConnections.toSet().size)
        }
    }

    @Test
    fun aFileThatGrewAfterListingIsRefusedByTheRead() = runBlocking {
        val note = file("note.md").apply { writeText("# Note") }
        withBrowser { browser, _ ->
            note.writeText("a".repeat(1_048_577))
            val refused = browser.openText(note.name)
            assertEquals(RemoteFilesError.TooLarge(1_048_577), refused.readError)
            assertEquals(false, refused.canRetryRead)
            browser.editor(EditorEvent.Close)
            assertNull(browser.state.value.editor)
        }
    }

    @Test
    fun nonUtf8AndPermissionRefusalsCanCloseWithoutRetrying() = runBlocking {
        val note = file("note.md").apply { writeBytes(byteArrayOf(0xE7.toByte())) }
        val refuseRead = AtomicBoolean(false)
        withBrowser(onRead = {
            if (refuseRead.get()) throw AccessDeniedException(note.name)
        }) { browser, _ ->
            val notText = browser.openText(note.name)
            assertEquals(RemoteFilesError.NotText, notText.readError)
            assertEquals(false, notText.canRetryRead)
            browser.editor(EditorEvent.Close)
            assertNull(browser.state.value.editor)

            refuseRead.set(true)
            val noPermission = browser.openText(note.name)
            assertEquals(RemoteFilesError.PermissionDenied, noPermission.readError)
            assertEquals(false, noPermission.canRetryRead)
            browser.editor(EditorEvent.Close)
            assertNull(browser.state.value.editor)
        }
    }

    private fun file(name: String): File = File(temporary.root, name)

    private suspend fun CoroutineScope.withBrowser(
        onRead: ((ServerSession) -> Unit)? = null,
        listener: SftpEventListener? = onRead?.let(::readListener),
        wrapSftp: ((SftpClient) -> SftpClient)? = null,
        test: suspend (FileBrowser, FakeTailscaleSshServer) -> Unit,
    ) {
        FakeTailscaleSshServer(sftpRoot = temporary.root.toPath(), sftpListener = listener).use { server ->
            val browser = FileBrowser(
                connector = RemoteFilesConnector(
                    port = server.port,
                    resolver = FakeTailnet.default.resolver,
                    dial = FakeTailnet.default.dial,
                    hostKeys = InMemoryHostKeyStore(),
                    wrapSftp = wrapSftp,
                ),
                machine = Machine(server.host, loginUser = "alex", name = "lab", hostKeys = listOf(server.hostKeyLine)),
                scope = this,
            )
            try {
                browser.dispatch(FileBrowserEvent.Start)
                val listing = browser.await { !it.loading }
                assertEquals("/", listing.path)
                test(browser, server)
            } finally {
                browser.dispatch(FileBrowserEvent.Close)
            }
        }
    }

    private fun readListener(onRead: (ServerSession) -> Unit): SftpEventListener =
        object : AbstractSftpEventListenerAdapter() {
            override fun reading(
                session: ServerSession,
                remoteHandle: String,
                localHandle: FileHandle,
                offset: Long,
                data: ByteArray,
                dataOffset: Int,
                dataLen: Int,
            ) = onRead(session)
        }

    private fun onWrite(onWrite: (ServerSession) -> Unit): SftpEventListener =
        object : AbstractSftpEventListenerAdapter() {
            override fun writing(
                session: ServerSession,
                remoteHandle: String,
                localHandle: FileHandle,
                offset: Long,
                data: ByteArray,
                dataOffset: Int,
                dataLen: Int,
            ) = onWrite(session)
        }

    private suspend fun FileBrowser.openText(name: String): EditorState {
        dispatch(FileBrowserEvent.Open(state.value.entries.single { it.name == name }))
        return checkNotNull(await { it.editor?.loading == false }.editor)
    }

    private fun FileBrowser.editor(event: EditorEvent) = dispatch(FileBrowserEvent.Editor(event))

    private fun FileBrowser.replaceText(start: Int, end: Int, inserted: String) {
        val buffer = StringBuilder(checkNotNull(state.value.editor).text).replace(start, end, inserted)
        normalizeEditorInput(buffer, start, start + inserted.length) { buffer.deleteCharAt(it) }
        editor(EditorEvent.Edit(buffer.toString()))
    }

    private suspend fun FileBrowser.await(predicate: (FileBrowserState) -> Boolean): FileBrowserState =
        withTimeout(15_000) { state.first(predicate) }
}
