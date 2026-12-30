package tech.intrador.tailterm.files

import java.io.File
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.TimeoutException
import kotlin.random.Random
import kotlin.time.Duration.Companion.milliseconds
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.withTimeoutOrNull
import org.apache.sshd.server.session.ServerSession
import org.apache.sshd.sftp.server.AbstractSftpEventListenerAdapter
import org.apache.sshd.sftp.server.FileHandle
import org.apache.sshd.sftp.server.Handle
import org.connectbot.sshlib.SftpClient
import org.connectbot.sshlib.SftpFileHandle
import org.connectbot.sshlib.SftpResult
import org.junit.Assert.assertArrayEquals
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
import tech.intrador.tailterm.fakessh.FakeTailscaleSshServer
import tech.intrador.tailterm.fakessh.SftpLink
import tech.intrador.tailterm.session.FakeTailnet

/** The Markdown preview's images through the File browser seam. */
class FileBrowserPreviewImagesTest {
    @get:Rule
    val temporary = TemporaryFolder()

    private val photo = Random(1).nextBytes(150_000)

    /** The images the Machine was asked to send, one entry per transfer. */
    private val transfers = CopyOnWriteArrayList<String>()

    @Before
    fun createFiles() {
        temporary.newFolder("home", "img")
        temporary.newFolder("cache")
        home("note.md").writeText("# Note")
        home("img/photo.png").writeBytes(photo)
    }

    @Test
    fun anImageNamedInSeveralSpellingsIsTransferredOnce() = runBlocking {
        withPreview { browser ->
            val spellings = listOf("img/photo.png", "./img/photo.png", "img/../img/photo.png", "<img/photo.png>", "img/photo%2Epng")

            val images = spellings.map { async { browser.previewImage(it) } }.awaitAll()

            assertArrayEquals(photo, checkNotNull(images.first()).readBytes())
            assertEquals(1, images.distinct().size)
            assertEquals(listOf("photo.png"), transfers.toList())
            assertEquals(1, cache().size)
        }
    }

    @Test
    fun anImageThatFailedIsTriedAgain() = runBlocking {
        withPreview { browser ->
            assertNull(browser.previewImage("img/later.png"))

            home("img/later.png").writeBytes(photo)

            assertArrayEquals(photo, checkNotNull(browser.previewImage("img/later.png")).readBytes())
        }
    }

    @Test
    fun aFailureNobodyWaitedForIsNotKept() = runBlocking {
        withPreview { browser ->
            // The screen goes away, as in a rotation, while the image is still being looked up.
            val abandoned = launch(start = CoroutineStart.UNDISPATCHED) { browser.previewImage("img/later.png") }
            abandoned.cancel()
            delay(500)
            home("img/later.png").writeBytes(photo)

            assertArrayEquals(photo, checkNotNull(browser.previewImage("img/later.png")).readBytes())
        }
    }

    @Test
    fun manyImagesArriveOverASlowNetwork() = runBlocking {
        val images = (1..12).map { "img/photo$it.png" }
        for (image in images) home(image).writeBytes(photo.copyOf(40_000))
        // A deadline shorter than sshlib's 30 s, so that the test takes seconds.
        val impatient = { sftp: SftpClient ->
            object : SftpClient by sftp {
                override suspend fun read(handle: SftpFileHandle, offset: Long, length: Int): SftpResult<ByteArray?> =
                    withTimeoutOrNull(4_000) { sftp.read(handle, offset, length) }
                        ?: SftpResult.IoError(TimeoutException("SFTP request timed out"))
            }
        }
        withPreview(link = SftpLink(60_000, 50.milliseconds), wrapSftp = impatient) { browser ->
            val shown = images.map { async { browser.previewImage(it) } }.awaitAll()

            assertEquals(images.size, shown.count { it != null })
        }
    }

    @Test
    fun onlyImagesOfTheMachineAreFetched() = runBlocking {
        home("img/note.pdf").writeBytes(photo)
        temporary.newFolder("home", "folder.png")
        withPreview { browser ->
            for (reference in listOf("https://example.com/photo.png", "img/note.pdf", "folder.png", "missing.png")) {
                assertNull(reference, browser.previewImage(reference))
            }
            assertEquals(emptyList<String>(), transfers.toList())
        }
    }

    @Test
    fun progressIsReportedWhileAnImageIsOnItsWay() = runBlocking {
        withPreview { browser ->
            val path = checkNotNull(browser.previewImagePath("./img/photo.png"))
            val image = async { browser.previewImage("img/photo.png") }

            val progress = withTimeout(15_000) { browser.previewImageProgress.first { (it[path]?.downloadedBytes ?: 0) > 0 } }

            assertEquals(photo.size.toLong(), progress.getValue(path).totalBytes)
            assertNotNull(image.await())
            withTimeout(15_000) { browser.previewImageProgress.first { it.isEmpty() } }
            Unit
        }
    }

    @Test
    fun leavingThePreviewStopsARunningDownloadAndReturningStartsItAgain() = runBlocking {
        withPreview { browser ->
            val abandoned = async { runCatching { browser.previewImage("img/photo.png") } }
            withTimeout(15_000) { browser.previewImageProgress.first { it.isNotEmpty() } }

            browser.dispatch(FileBrowserEvent.Editor(EditorEvent.TogglePreview))
            assertNull(abandoned.await().getOrNull())
            awaitCache(0)

            browser.dispatch(FileBrowserEvent.Editor(EditorEvent.TogglePreview))
            assertArrayEquals(photo, checkNotNull(browser.previewImage("img/photo.png")).readBytes())
        }
    }

    @Test
    fun closingTheEditorDeletesItsImages() = runBlocking {
        withPreview { browser ->
            assertNotNull(browser.previewImage("img/photo.png"))

            browser.dispatch(FileBrowserEvent.Editor(EditorEvent.Close))

            awaitCache(0)
            assertNull(browser.previewImage("img/photo.png"))
        }
    }

    private fun home(path: String) = File(temporary.root, "home/$path")

    private fun cache(): List<File> = File(temporary.root, "cache").listFiles()!!.toList()

    private suspend fun awaitCache(size: Int) = withTimeout(15_000) { while (cache().size != size) delay(10) }

    /** Runs [test] with `note.md` open in its preview. */
    private suspend fun CoroutineScope.withPreview(
        link: SftpLink? = null,
        wrapSftp: ((SftpClient) -> SftpClient)? = null,
        test: suspend (FileBrowser) -> Unit,
    ) {
        val listener = object : AbstractSftpEventListenerAdapter() {
            override fun open(session: ServerSession, remoteHandle: String, localHandle: Handle) {
                val name = localHandle.file.fileName?.toString().orEmpty()
                if (localHandle is FileHandle && name != "note.md") transfers += name
            }
        }
        FakeTailscaleSshServer(
            sftpRoot = File(temporary.root, "home").toPath(),
            sftpListener = listener,
            sftpReadDelay = { 50.milliseconds },
            sftpLink = link,
        ).use { server ->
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
                downloadCache = File(temporary.root, "cache"),
            )
            try {
                browser.dispatch(FileBrowserEvent.Start)
                val listing = withTimeout(15_000) { browser.state.first { !it.loading } }
                browser.dispatch(FileBrowserEvent.Open(listing.entries.single { it.name == "note.md" }))
                val editor = withTimeout(15_000) { browser.state.first { it.editor?.loading == false } }.editor
                assertTrue(checkNotNull(editor).previewing)
                test(browser)
            } finally {
                browser.dispatch(FileBrowserEvent.Close)
            }
        }
    }
}
