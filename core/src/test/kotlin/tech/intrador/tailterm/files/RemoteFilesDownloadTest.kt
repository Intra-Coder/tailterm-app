package tech.intrador.tailterm.files

import java.io.File
import java.io.IOException
import kotlin.random.Random
import kotlin.time.Duration.Companion.milliseconds
import kotlin.time.measureTimedValue
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.apache.sshd.server.session.ServerSession
import org.apache.sshd.sftp.server.AbstractSftpEventListenerAdapter
import org.apache.sshd.sftp.server.FileHandle
import org.connectbot.sshlib.SftpClient
import org.connectbot.sshlib.SftpFileHandle
import org.connectbot.sshlib.SftpResult
import org.connectbot.sshlib.transport.TransportException
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import tech.intrador.tailterm.InMemoryHostKeyStore
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.fakessh.FakeTailscaleSshServer
import tech.intrador.tailterm.session.FakeTailnet

/** Large transfers through Remote files, with a loopback Machine adding relay latency. */
class RemoteFilesDownloadTest {
    @get:Rule
    val temporary = TemporaryFolder()

    @Test
    fun aLargeDownloadWithDelayedRepliesIsFastAndWritesContiguousBytes() = runBlocking {
        val root = temporary.newFolder("home")
        val cache = temporary.newFolder("cache")
        val bytes = Random(44).nextBytes(2 * 1024 * 1024 + 913)
        File(root, "large.pdf").writeBytes(bytes)
        val roundTrip = 100.milliseconds
        FakeTailscaleSshServer(
            sftpRoot = root.toPath(),
            // Later requests can reply before the first one.
            sftpReadDelay = { offset -> if (offset == 0L) roundTrip * 2 else roundTrip },
        ).use { server ->
            val files = opened(server)
            try {
                val progress = mutableListOf<DownloadProgress>()
                val (downloaded, elapsed) = measureTimedValue {
                    files.download("/large.pdf", cache) { progress += it }
                }

                assertArrayEquals(bytes, downloaded.readBytes())
                assertEquals(listOf(downloaded), cache.listFiles()!!.toList())
                assertEquals(0L, progress.first().downloadedBytes)
                assertEquals(bytes.size.toLong(), progress.last().downloadedBytes)
                assertTrue(progress.all { it.totalBytes == bytes.size.toLong() })
                assertTrue(progress.zipWithNext().all { (a, b) -> a.downloadedBytes <= b.downloadedBytes })

                // 64 full 32 KiB reads alone take at least 64 round trips with one read in flight.
                // Ignore the extra delay on the first read, the tail and EOF for a conservative bound.
                val serialMinimum = roundTrip * 64
                println("Large download: $elapsed; serial minimum: $serialMinimum")
                assertTrue("$elapsed is not below half of $serialMinimum", elapsed < serialMinimum / 2)
            } finally {
                files.close()
            }
        }
    }

    @Test
    fun shortRepliesBeforeEofLeaveNoGapsBetweenPendingReads() = runBlocking {
        val root = temporary.newFolder("home")
        val cache = temporary.newFolder("cache")
        val bytes = Random(45).nextBytes(200_913)
        File(root, "large.pdf").writeBytes(bytes)
        FakeTailscaleSshServer(sftpRoot = root.toPath(), sftpReadLimit = 12_000).use { server ->
            val files = opened(server)
            try {
                val progress = mutableListOf<DownloadProgress>()
                val downloaded = files.download("/large.pdf", cache) { progress += it }

                assertArrayEquals(bytes, downloaded.readBytes())
                assertEquals(bytes.size.toLong(), progress.last().downloadedBytes)
            } finally {
                files.close()
            }
        }
    }

    @Test
    fun aDropAfterProgressReportsDisconnectedAndRemovesThePartialFile() = runBlocking {
        val root = temporary.newFolder("home")
        val cache = temporary.newFolder("cache")
        File(root, "large.pdf").writeBytes(ByteArray(2 * 1024 * 1024))
        FakeTailscaleSshServer(
            sftpRoot = root.toPath(),
            sftpListener = object : AbstractSftpEventListenerAdapter() {
                override fun reading(
                    session: ServerSession,
                    remoteHandle: String,
                    localHandle: FileHandle,
                    offset: Long,
                    data: ByteArray,
                    dataOffset: Int,
                    dataLen: Int,
                ) {
                    if (offset >= 1024 * 1024L) {
                        session.ioSession.close(true)
                        throw IOException("connection dropped")
                    }
                }
            },
        ).use { server ->
            val files = opened(server)
            try {
                var progress = 0L
                val failure = runCatching {
                    files.download("/large.pdf", cache) { progress = it.downloadedBytes }
                }.exceptionOrNull()

                assertTrue("The drop should come after some bytes were written", progress > 0L)
                assertTrue(
                    "Expected Disconnected, got $failure",
                    failure is RemoteFilesException && failure.error is RemoteFilesError.Disconnected,
                )
                assertEquals(emptyList<File>(), cache.listFiles()!!.toList())
            } finally {
                files.close()
            }
        }
    }

    @Test
    fun aThrownTransportFailureAfterProgressReportsDisconnectedAndRemovesThePartialFile() = runBlocking {
        val error = downloadWithThrownTransportFailure()

        assertTrue("Expected Disconnected, got $error", error is RemoteFilesError.Disconnected)
    }

    @Test
    fun aThrownTransportFailureAfterAChangedHostKeyReportsTheMismatch() = runBlocking {
        var presentedFingerprint: String? = null
        val error = downloadWithThrownTransportFailure { server ->
            server.changeHostKey(FakeTailscaleSshServer.generateHostKey())
            presentedFingerprint = server.hostKeyFingerprint
            server.rekey()
            server.awaitSftpSessionClosed()
        }

        assertTrue("Expected HostKeyMismatch, got $error", error is RemoteFilesError.HostKeyMismatch)
        assertEquals(presentedFingerprint, (error as RemoteFilesError.HostKeyMismatch).presented.fingerprint)
    }

    @Test
    fun aLocalCacheWriteFailureIsNotADisconnect() = runBlocking {
        val root = temporary.newFolder("home")
        val cache = temporary.newFolder("cache")
        File(root, "photo.jpg").writeBytes(byteArrayOf(1, 2, 3))
        FakeTailscaleSshServer(sftpRoot = root.toPath()).use { server ->
            val files = opened(server)
            try {
                val failure = runCatching {
                    files.download("/photo.jpg", cache) {
                        // The destination disappears before the local file is opened.
                        check(cache.delete())
                    }
                }.exceptionOrNull()

                val error = (failure as? RemoteFilesException)?.error
                assertTrue("Expected a local cache failure, got $failure", error is RemoteFilesError.Failure)
                assertTrue(!cache.exists())
                assertEquals("/", files.home())
            } finally {
                files.close()
            }
        }
    }

    private suspend fun downloadWithThrownTransportFailure(
        beforeFailure: (FakeTailscaleSshServer) -> Unit = {},
    ): RemoteFilesError {
        val root = temporary.newFolder("home")
        val cache = temporary.newFolder("cache")
        File(root, "large.pdf").writeBytes(ByteArray(128 * 1024))
        val wroteBytes = CompletableDeferred<Unit>()
        return FakeTailscaleSshServer(sftpRoot = root.toPath()).use { server ->
            val files = opened(server) { sftp ->
                object : SftpClient by sftp {
                    override suspend fun read(
                        handle: SftpFileHandle,
                        offset: Long,
                        length: Int,
                    ): SftpResult<ByteArray?> {
                        if (offset == 0L) return sftp.read(handle, offset, length)
                        wroteBytes.await()
                        throw TransportException("Transport lost while sending a read")
                    }
                }
            }
            try {
                val failure = runCatching {
                    withTimeout(10_000) {
                        files.download("/large.pdf", cache) {
                            if (it.downloadedBytes > 0 && !wroteBytes.isCompleted) {
                                beforeFailure(server)
                                wroteBytes.complete(Unit)
                            }
                        }
                    }
                }.exceptionOrNull()

                assertTrue("The drop should come after some bytes were written", wroteBytes.isCompleted)
                assertEquals(emptyList<File>(), cache.listFiles()!!.toList())
                assertTrue("Expected a Remote files error, got $failure", failure is RemoteFilesException)
                (failure as RemoteFilesException).error
            } finally {
                files.close()
            }
        }
    }

    private suspend fun opened(
        server: FakeTailscaleSshServer,
        wrapSftp: ((SftpClient) -> SftpClient)? = null,
    ): RemoteFiles {
        val connector = RemoteFilesConnector(
            port = server.port,
            resolver = FakeTailnet.default.resolver,
            dial = FakeTailnet.default.dial,
            hostKeys = InMemoryHostKeyStore(),
            wrapSftp = wrapSftp,
        )
        val machine = Machine(server.host, loginUser = "alex", name = "pine", hostKeys = listOf(server.hostKeyLine))
        return when (val result = connector.open(machine)) {
            is RemoteFilesOpenResult.Opened -> result.files
            else -> throw AssertionError("Expected Remote files to open, got $result")
        }
    }
}
