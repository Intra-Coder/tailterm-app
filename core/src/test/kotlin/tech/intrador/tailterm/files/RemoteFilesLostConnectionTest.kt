package tech.intrador.tailterm.files

import java.io.File
import java.time.Instant
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.connectbot.sshlib.SftpAttributes
import org.connectbot.sshlib.SftpClient
import org.connectbot.sshlib.SftpDirectoryEntry
import org.connectbot.sshlib.SftpFileHandle
import org.connectbot.sshlib.SftpResult
import org.connectbot.sshlib.SshException
import org.connectbot.sshlib.transport.TransportException
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import tech.intrador.tailterm.InMemoryHostKeyStore
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.fakessh.FakeTailscaleSshServer
import tech.intrador.tailterm.session.FakeTailnet

/**
 * sshlib answers most lost connections with an error result, but a request caught between its own
 * checks and the closing queue throws instead. Whatever it throws, the owner reads a disconnect:
 * an exception that escaped would close the app, and a cancellation nobody asked for would leave
 * the screen loading for ever.
 */
class RemoteFilesLostConnectionTest {
    @get:Rule
    val temporary = TemporaryFolder()

    private lateinit var server: FakeTailscaleSshServer

    /** What sshlib throws at a request once the connection is lost; null while it is up. */
    @Volatile
    private var lost: (() -> Exception)? = null

    private val operations: Map<String, suspend (RemoteFiles) -> Any?> = mapOf(
        "home" to { it.home() },
        "list" to { it.list("/") },
        "resolve" to { it.resolve("notes.txt", "/") },
        "readText" to { it.readText("/notes.txt") },
        "saveText" to { it.saveText("/notes.txt", "y", FileVersion(1, Instant.EPOCH, ""), TextFormat(LineBreak.LF, finalNewline = false)) },
        "download" to { it.download("/notes.txt", temporary.newFolder()) },
    )

    @Before
    fun startServer() {
        val root = temporary.newFolder("home")
        File(root, "notes.txt").writeText("x")
        server = FakeTailscaleSshServer(sftpRoot = root.toPath(), acceptedUsers = setOf("alex"))
    }

    @After
    fun stopServer() {
        server.close()
    }

    private fun <T> SftpResult<T>.orLost(): SftpResult<T> = lost?.let { throw it() } ?: this

    private suspend fun opened(): RemoteFiles {
        val connector = RemoteFilesConnector(
            port = server.port,
            resolver = FakeTailnet.default.resolver,
            dial = FakeTailnet.default.dial,
            hostKeys = InMemoryHostKeyStore(),
            wrapSftp = { sftp ->
                object : SftpClient by sftp {
                    override suspend fun realpath(path: String): SftpResult<String> = sftp.realpath(path).orLost()
                    override suspend fun stat(path: String): SftpResult<SftpAttributes> = sftp.stat(path).orLost()
                    override suspend fun lstat(path: String): SftpResult<SftpAttributes> = sftp.lstat(path).orLost()
                    override suspend fun listdir(path: String): SftpResult<List<SftpDirectoryEntry>> =
                        sftp.listdir(path).orLost()
                    override suspend fun read(handle: SftpFileHandle, offset: Long, length: Int): SftpResult<ByteArray?> =
                        sftp.read(handle, offset, length).orLost()
                    override suspend fun close(handle: SftpFileHandle): SftpResult<Unit> = sftp.close(handle).orLost()
                }
            },
        )
        val machine = Machine(server.host, loginUser = "alex", name = "pine", hostKeys = listOf(server.hostKeyLine))
        return (connector.open(machine) as RemoteFilesOpenResult.Opened).files
    }

    private fun everyOperationReadsAsDisconnected(failure: () -> Exception) = runBlocking {
        val files = opened()
        try {
            lost = failure
            val outcomes = operations.mapValues { (_, operation) ->
                when (val thrown = runCatching { operation(files) }.exceptionOrNull()) {
                    is RemoteFilesException -> thrown.error::class.simpleName
                    else -> thrown.toString()
                }
            }
            assertEquals(operations.mapValues { "Disconnected" }, outcomes)
        } finally {
            lost = null
            files.close()
        }
    }

    @Test
    fun anOperationItsCallerCancelledEndsAsCancelled() = runBlocking {
        val files = opened()
        try {
            val outcomes = operations.mapValues { (_, operation) ->
                val ended = CompletableDeferred<Throwable?>()
                lateinit var job: Job
                lost = {
                    job.cancel()
                    SshException("Cannot send data after EOF or CLOSE on channel 0")
                }
                job = launch(Dispatchers.IO, start = CoroutineStart.LAZY) {
                    ended.complete(runCatching { operation(files) }.exceptionOrNull())
                }
                job.start()
                ended.await() is CancellationException
            }
            assertEquals(operations.mapValues { true }, outcomes)
        } finally {
            lost = null
            files.close()
        }
    }

    @Test
    fun aClosedTransportReadsAsDisconnected() =
        everyOperationReadsAsDisconnected { TransportException("Transport lost while sending") }

    @Test
    fun aClosedChannelReadsAsDisconnected() =
        everyOperationReadsAsDisconnected { SshException("Cannot send data after EOF or CLOSE on channel 0") }

    @Test
    fun aCancelledRequestQueueReadsAsDisconnected() =
        everyOperationReadsAsDisconnected { CancellationException("Channel was cancelled") }
}
