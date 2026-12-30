package tech.intrador.tailterm.files

import java.io.File
import java.util.concurrent.TimeoutException
import kotlin.random.Random
import kotlin.time.Duration.Companion.milliseconds
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeoutOrNull
import org.connectbot.sshlib.SftpClient
import org.connectbot.sshlib.SftpFileHandle
import org.connectbot.sshlib.SftpResult
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import tech.intrador.tailterm.InMemoryHostKeyStore
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.fakessh.FakeTailscaleSshServer
import tech.intrador.tailterm.fakessh.SftpLink
import tech.intrador.tailterm.session.FakeTailnet

/**
 * A slow mobile network makes a file take longer; it never makes it fail. Every SFTP request must
 * be answered within a deadline (30 s in sshlib), and replies share the network, so a read sent
 * behind too many others expires while the file is still arriving. These tests use a shorter
 * deadline, so that they take seconds.
 */
class RemoteFilesSlowLinkTest {
    @get:Rule
    val temporary = TemporaryFolder()

    private val bytes = Random(7).nextBytes(180_000).map { 'a' + (it.toInt() and 15) }.joinToString("").toByteArray()
    private lateinit var server: FakeTailscaleSshServer

    @Before
    fun startServer() {
        val root = temporary.newFolder("home")
        File(root, "notes.txt").writeBytes(bytes)
        server = FakeTailscaleSshServer(sftpRoot = root.toPath(), sftpLink = SftpLink(30_000, 50.milliseconds))
    }

    @After
    fun stopServer() {
        server.close()
    }

    private suspend fun opened(): RemoteFiles {
        val connector = RemoteFilesConnector(
            port = server.port,
            resolver = FakeTailnet.default.resolver,
            dial = FakeTailnet.default.dial,
            hostKeys = InMemoryHostKeyStore(),
            wrapSftp = { sftp ->
                object : SftpClient by sftp {
                    override suspend fun read(handle: SftpFileHandle, offset: Long, length: Int): SftpResult<ByteArray?> =
                        withTimeoutOrNull(4.seconds) { sftp.read(handle, offset, length) }
                            ?: SftpResult.IoError(TimeoutException("SFTP request timed out"))
                }
            },
        )
        val machine = Machine(server.host, loginUser = "alex", name = "pine", hostKeys = listOf(server.hostKeyLine))
        return (connector.open(machine) as RemoteFilesOpenResult.Opened).files
    }

    @Test
    fun aTextOpensOverASlowNetwork() = runBlocking {
        val files = opened()
        try {
            assertEquals(String(bytes), files.readText("/notes.txt").text)
        } finally {
            files.close()
        }
    }

    @Test
    fun aDownloadCompletesOverASlowNetwork() = runBlocking {
        val files = opened()
        try {
            assertArrayEquals(bytes, files.download("/notes.txt", temporary.newFolder("cache")).readBytes())
        } finally {
            files.close()
        }
    }
}
