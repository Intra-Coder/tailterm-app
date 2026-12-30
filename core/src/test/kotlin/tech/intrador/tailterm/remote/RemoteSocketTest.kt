package tech.intrador.tailterm.remote

import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket
import java.net.SocketAddress
import java.net.SocketException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

class RemoteSocketTest {
    private val endpoint = InetSocketAddress(InetAddress.getLoopbackAddress(), 5900)

    private class InstantSocket : Socket() {
        var connectedEndpoint: SocketAddress? = null
        var connectTimeout: Int = -1

        override fun connect(endpoint: SocketAddress?, timeout: Int) {
            connectedEndpoint = endpoint
            connectTimeout = timeout
        }
    }

    private class FailingSocket : Socket() {
        override fun connect(endpoint: SocketAddress?, timeout: Int) {
            throw SocketException("conexão recusada")
        }
    }

    private class BlockingSocket : Socket() {
        val connectStarted = CountDownLatch(1)
        val releaseConnect = CountDownLatch(1)
        val connectReturned = CountDownLatch(1)
        val closed = CountDownLatch(1)

        override fun connect(endpoint: SocketAddress?, timeout: Int) {
            connectStarted.countDown()
            try {
                releaseConnect.await(5, TimeUnit.SECONDS)
            } finally {
                connectReturned.countDown()
            }
        }

        override fun close() {
            closed.countDown()
        }
    }

    @Test
    fun connectsWithTheGivenEndpointAndTimeout() = runBlocking {
        val socket = InstantSocket()

        connectSocket(socket, endpoint, 15_000)

        assertEquals(endpoint, socket.connectedEndpoint)
        assertEquals(15_000, socket.connectTimeout)
    }

    @Test
    fun connectFailureIsPropagated() = runBlocking {
        val failure = try {
            connectSocket(FailingSocket(), endpoint, 15_000)
            null
        } catch (e: SocketException) {
            e
        }

        assertNotNull(failure)
        assertEquals("conexão recusada", failure?.message)
    }

    @Test
    fun cancellationClosesTheSocketImmediatelyWithoutWaitingForConnectToReturn() = runBlocking {
        val socket = BlockingSocket()
        val connecting = launch(Dispatchers.Default) {
            connectSocket(socket, endpoint, 15_000)
        }
        try {
            assertTrue("connect did not start", socket.connectStarted.await(2, TimeUnit.SECONDS))

            connecting.cancel()

            assertTrue("socket was not closed on cancellation", socket.closed.await(1, TimeUnit.SECONDS))
            withTimeout(1_000) { connecting.join() }
            assertEquals("cancellation waited for connect to return", 1L, socket.connectReturned.count)
        } finally {
            socket.releaseConnect.countDown()
        }
        assertTrue("worker thread did not finish", socket.connectReturned.await(2, TimeUnit.SECONDS))
    }
}
