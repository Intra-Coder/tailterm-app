package tech.intrador.tailterm.files

import java.io.File
import java.nio.file.Files
import java.nio.file.Path
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import org.connectbot.sshlib.SftpAttributes
import org.connectbot.sshlib.SftpClient
import org.connectbot.sshlib.SftpFileHandle
import org.connectbot.sshlib.SftpResult
import org.connectbot.sshlib.transport.TransportException
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import tech.intrador.tailterm.InMemoryHostKeyStore
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.fakessh.FakeTailscaleSshServer
import tech.intrador.tailterm.session.FakeTailnet

/**
 * A Machine is a round trip away, so what needs many SFTP requests sends several before the first
 * answers, up to a fixed window: one after another, the wait grows with every link and every chunk.
 */
class RemoteFilesPipeliningTest {
    @get:Rule
    val temporary = TemporaryFolder()

    private lateinit var root: File
    private lateinit var server: FakeTailscaleSshServer

    /** Set to have every read find the request queue closed, as after a lost connection. */
    @Volatile
    private var transportLost = false

    private val inFlight = AtomicInteger()
    private val peak = AtomicInteger()

    @Before
    fun startServer() {
        root = temporary.newFolder("home")
        server = FakeTailscaleSshServer(sftpRoot = root.toPath(), acceptedUsers = setOf("alex"))
    }

    @After
    fun stopServer() {
        server.close()
    }

    /** [request], counted while it waits long enough for any other request already due to join it. */
    private suspend fun <T> counted(request: suspend () -> T): T {
        val now = inFlight.incrementAndGet()
        peak.accumulateAndGet(now, ::maxOf)
        return try {
            delay(20)
            request()
        } finally {
            inFlight.decrementAndGet()
        }
    }

    private suspend fun opened(): RemoteFiles {
        val connector = RemoteFilesConnector(
            port = server.port,
            resolver = FakeTailnet.default.resolver,
            dial = FakeTailnet.default.dial,
            hostKeys = InMemoryHostKeyStore(),
            wrapSftp = { sftp ->
                object : SftpClient by sftp {
                    override suspend fun lstat(path: String): SftpResult<SftpAttributes> = counted { sftp.lstat(path) }

                    override suspend fun read(handle: SftpFileHandle, offset: Long, length: Int): SftpResult<ByteArray?> =
                        counted {
                            if (transportLost) throw TransportException("Transport lost while sending a read")
                            sftp.read(handle, offset, length)
                        }
                }
            },
        )
        val machine = Machine(server.host, loginUser = "alex", name = "pine", hostKeys = listOf(server.hostKeyLine))
        return (connector.open(machine) as RemoteFilesOpenResult.Opened).files
    }

    @Test
    fun aConnectionLostWhileATextOpensReadsAsDisconnected() = runBlocking {
        File(root, "notes.txt").writeText("x".repeat(100_000))
        val files = opened()
        try {
            transportLost = true

            val failure = runCatching { files.readText("/notes.txt") }.exceptionOrNull()

            assertTrue("Expected Disconnected, got $failure", (failure as? RemoteFilesException)?.error is RemoteFilesError.Disconnected)
        } finally {
            files.close()
        }
    }

    @Test
    fun theLinksOfAFolderAreReadSeveralAtATime() = runBlocking {
        repeat(40) { File(root, "file$it").writeText("x") }
        repeat(40) { Files.createSymbolicLink(root.toPath().resolve("link$it"), Path.of("file$it")) }
        val files = opened()
        try {
            val entries = files.list("/")

            assertEquals(80, entries.size)
            assertTrue(entries.filter { it.kind == FileKind.LINK }.all { it.targetState == LinkTargetState.RESOLVED })
            assertTrue("Expected several requests at once, saw ${peak.get()}", peak.get() > 1)
            assertTrue("Expected a bounded window, saw ${peak.get()}", peak.get() <= 16)
        } finally {
            files.close()
        }
    }

    @Test
    fun theChunksOfATextAreReadSeveralAtATimeAndKeptInOrder() = runBlocking {
        val text = buildString { repeat(20_000) { append("line ").append(it).append('\n') } }
        File(root, "notes.txt").writeText(text)
        val files = opened()
        try {
            // The final line break is held apart from the edited text, to be written back on save.
            assertEquals(text.removeSuffix("\n"), files.readText("/notes.txt").text)

            assertTrue("Expected several requests at once, saw ${peak.get()}", peak.get() > 1)
            assertTrue("Expected a bounded window, saw ${peak.get()}", peak.get() <= 16)
        } finally {
            files.close()
        }
    }
}
