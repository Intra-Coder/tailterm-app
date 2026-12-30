package tech.intrador.tailterm.vnc

import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import tech.intrador.tailterm.HANG_BOUND

class VncInputCoalescingTest {
    private val servers = CopyOnWriteArrayList<FakeVncServer>()

    @After
    fun stopServers() {
        servers.forEach { it.close() }
        servers.forEach { it.throwIfFailed() }
    }

    private fun newServer(handler: (FakeRfbConnection, Int) -> Unit): FakeVncServer =
        FakeVncServer(handler).also { servers += it }

    private fun sentinelServer(): Pair<FakeVncServer, CompletableDeferred<List<ClientMessage>>> {
        val received = CompletableDeferred<List<ClientMessage>>()
        val server = newServer { conn, _ ->
            conn.handshake38(width = 8, height = 8)
            val messages = mutableListOf<ClientMessage>()
            while (true) {
                val message = conn.readClientMessage()
                messages += message
                if (message is ClientMessage.Key && message.keysym == SENTINEL_KEY && message.pressed) break
            }
            received.complete(messages)
            conn.awaitEof(5_000)
        }
        return server to received
    }

    private suspend fun CoroutineScope.connect(
        dialer: GatedVncDialer,
    ): Pair<VncSession, VncEventProbe> {
        val session = vncConnector(dialer).open(VncDestination(VNC_MACHINE))
        val events = VncEventProbe(session, this)
        events.next<VncEvent.PasswordRequired>()
        session.providePassword("password".toCharArray())
        events.next<VncEvent.Connected>()
        return session to events
    }

    /**
     * Arms the link gate, sends one seed movement and waits until the single writer is blocked
     * inside the output write with the seed already removed from the pending queue. Everything
     * enqueued next is deterministic until [gate] is counted down.
     */
    private fun blockWriter(link: GatedVncLink, session: VncSession, gate: CountDownLatch, entered: CountDownLatch) {
        link.armOutputGate(gate, entered)
        session.pointer(0, 0, 0)
        assertTrue("writer did not reach the output gate", entered.await(5, TimeUnit.SECONDS))
    }

    @Test
    fun aTapPressAndReleaseBothReachTheServerInOrder() = runBlocking {
        val (server, received) = sentinelServer()
        val dialer = GatedVncDialer { server.port }
        val (session, events) = connect(dialer)
        val gate = CountDownLatch(1)
        val entered = CountDownLatch(1)
        try {
            val link = dialer.links.single()
            blockWriter(link, session, gate, entered)

            session.pointer(2, 1, 1)
            session.pointer(2, 1, 0)
            session.key(SENTINEL_KEY, true)

            gate.countDown()
            val messages = withTimeout(HANG_BOUND) { received.await() }
            assertEquals(
                listOf(
                    ClientMessage.Pointer(0, 0, 0),
                    ClientMessage.Pointer(1, 2, 1),
                    ClientMessage.Pointer(0, 2, 1),
                    ClientMessage.Key(SENTINEL_KEY, true),
                ),
                messages,
            )
            session.close()
            assertEquals(VncCloseReason.ClosedByOwner, events.next<VncEvent.Closed>().reason)
            events.awaitEnd()
        } finally {
            gate.countDown()
            session.close()
            events.cancel()
        }
    }

    @Test
    fun quickClicksAndScrollCyclesPreserveEveryTransitionInOrder() = runBlocking {
        val (server, received) = sentinelServer()
        val dialer = GatedVncDialer { server.port }
        val (session, events) = connect(dialer)
        val gate = CountDownLatch(1)
        val entered = CountDownLatch(1)
        try {
            val link = dialer.links.single()
            blockWriter(link, session, gate, entered)

            session.pointer(1, 1, 1)
            session.pointer(1, 1, 0)
            session.pointer(2, 2, 1)
            session.pointer(2, 2, 0)
            session.pointer(3, 1, 8)
            session.pointer(3, 1, 0)
            session.pointer(3, 2, 16)
            session.pointer(3, 2, 0)
            session.key(SENTINEL_KEY, true)

            gate.countDown()
            val messages = withTimeout(HANG_BOUND) { received.await() }
            assertEquals(
                listOf(
                    ClientMessage.Pointer(0, 0, 0),
                    ClientMessage.Pointer(1, 1, 1),
                    ClientMessage.Pointer(0, 1, 1),
                    ClientMessage.Pointer(1, 2, 2),
                    ClientMessage.Pointer(0, 2, 2),
                    ClientMessage.Pointer(8, 3, 1),
                    ClientMessage.Pointer(0, 3, 1),
                    ClientMessage.Pointer(16, 3, 2),
                    ClientMessage.Pointer(0, 3, 2),
                    ClientMessage.Key(SENTINEL_KEY, true),
                ),
                messages,
            )
            session.close()
            assertEquals(VncCloseReason.ClosedByOwner, events.next<VncEvent.Closed>().reason)
            events.awaitEnd()
        } finally {
            gate.countDown()
            session.close()
            events.cancel()
        }
    }

    @Test
    fun dragKeepsTheInitialPressCoalescesMovesWithTheHeldMaskAndKeepsTheRelease() = runBlocking {
        val (server, received) = sentinelServer()
        val dialer = GatedVncDialer { server.port }
        val (session, events) = connect(dialer)
        val gate = CountDownLatch(1)
        val entered = CountDownLatch(1)
        try {
            val link = dialer.links.single()
            blockWriter(link, session, gate, entered)

            session.pointer(1, 1, 1)
            session.pointer(2, 1, 1)
            session.pointer(3, 1, 1)
            session.pointer(4, 2, 1)
            session.pointer(4, 2, 0)
            session.key(SENTINEL_KEY, true)

            gate.countDown()
            val messages = withTimeout(HANG_BOUND) { received.await() }
            assertEquals(
                listOf(
                    ClientMessage.Pointer(0, 0, 0),
                    ClientMessage.Pointer(1, 1, 1),
                    ClientMessage.Pointer(1, 4, 2),
                    ClientMessage.Pointer(0, 4, 2),
                    ClientMessage.Key(SENTINEL_KEY, true),
                ),
                messages,
            )
            session.close()
            assertEquals(VncCloseReason.ClosedByOwner, events.next<VncEvent.Closed>().reason)
            events.awaitEnd()
        } finally {
            gate.countDown()
            session.close()
            events.cancel()
        }
    }

    @Test
    fun consecutiveButtonlessMovementsWithTheSameMaskAreCoalesced() = runBlocking {
        val (server, received) = sentinelServer()
        val dialer = GatedVncDialer { server.port }
        val (session, events) = connect(dialer)
        val gate = CountDownLatch(1)
        val entered = CountDownLatch(1)
        try {
            val link = dialer.links.single()
            blockWriter(link, session, gate, entered)

            session.pointer(1, 1, 0)
            session.pointer(2, 2, 0)
            session.pointer(5, 6, 0)
            session.key(SENTINEL_KEY, true)

            gate.countDown()
            val messages = withTimeout(HANG_BOUND) { received.await() }
            assertEquals(
                listOf(
                    ClientMessage.Pointer(0, 0, 0),
                    ClientMessage.Pointer(0, 5, 6),
                    ClientMessage.Key(SENTINEL_KEY, true),
                ),
                messages,
            )
            session.close()
            assertEquals(VncCloseReason.ClosedByOwner, events.next<VncEvent.Closed>().reason)
            events.awaitEnd()
        } finally {
            gate.countDown()
            session.close()
            events.cancel()
        }
    }

    @Test
    fun aReleaseAfterThePressWasDeliveredUnderAFullQueueClosesWithDroppedAndClosesTheSocket() = runBlocking {
        val pressDelivered = CompletableDeferred<ClientMessage>()
        val closedMessages = CompletableDeferred<List<ClientMessage>>()
        val server = newServer { conn, _ ->
            conn.handshake38(width = 8, height = 8)
            pressDelivered.complete(conn.readClientMessage())
            val after = mutableListOf<ClientMessage>()
            while (true) {
                try {
                    after += conn.readClientMessage()
                } catch (_: IOException) {
                    break
                }
            }
            closedMessages.complete(after)
        }
        val dialer = GatedVncDialer { server.port }
        val (session, events) = connect(dialer)
        val gate = CountDownLatch(1)
        val entered = CountDownLatch(1)
        try {
            val link = dialer.links.single()
            session.pointer(1, 1, 1)
            assertEquals(ClientMessage.Pointer(1, 1, 1), withTimeout(HANG_BOUND) { pressDelivered.await() })

            link.armOutputGate(gate, entered)
            session.key(0x42, true)
            assertTrue("writer did not reach the output gate", entered.await(5, TimeUnit.SECONDS))
            for (i in 0 until QUEUE_CAPACITY) {
                session.key(0x100 + i, true)
            }
            assertTrue("link closed while filling the queue", !link.isClosed)

            session.pointer(1, 2, 1)
            assertTrue("dropping a new disposable movement closed the session", !link.isClosed)
            assertTrue("link closed before sending the release", !link.isClosed)

            val releaseCall = async(Dispatchers.Default) { session.pointer(2, 2, 0) }
            withTimeout(2.seconds) { releaseCall.await() }
            val closed = events.next<VncEvent.Closed>(timeout = 2.seconds)
            assertEquals(VncCloseReason.Dropped(null), closed.reason)
            events.awaitEnd()
            assertTrue("link was not closed", link.isClosed)
            assertEquals(emptyList<ClientMessage>(), withTimeout(2.seconds) { closedMessages.await() })
            assertEquals("cleanup waited for the blocked writer", 1L, gate.count)
            session.close()
            session.routeLost()
            events.awaitEnd()
        } finally {
            gate.countDown()
            session.close()
            events.cancel()
        }
    }

    @Test
    fun aKeyReleaseAfterTheKeyPressWasDeliveredUnderAFullQueueClosesWithDropped() = runBlocking {
        val pressDelivered = CompletableDeferred<ClientMessage>()
        val closedMessages = CompletableDeferred<List<ClientMessage>>()
        val server = newServer { conn, _ ->
            conn.handshake38(width = 8, height = 8)
            pressDelivered.complete(conn.readClientMessage())
            val after = mutableListOf<ClientMessage>()
            while (true) {
                try {
                    after += conn.readClientMessage()
                } catch (_: IOException) {
                    break
                }
            }
            closedMessages.complete(after)
        }
        val dialer = GatedVncDialer { server.port }
        val (session, events) = connect(dialer)
        val gate = CountDownLatch(1)
        val entered = CountDownLatch(1)
        try {
            val link = dialer.links.single()
            session.key(0x41, true)
            assertEquals(ClientMessage.Key(0x41, true), withTimeout(HANG_BOUND) { pressDelivered.await() })

            link.armOutputGate(gate, entered)
            session.key(0x42, true)
            assertTrue("writer did not reach the output gate", entered.await(5, TimeUnit.SECONDS))
            for (i in 0 until QUEUE_CAPACITY) {
                session.key(0x100 + i, true)
            }
            assertTrue("link closed while filling the queue before the key release", !link.isClosed)

            val releaseCall = async(Dispatchers.Default) { session.key(0x41, false) }
            withTimeout(2.seconds) { releaseCall.await() }
            val closed = events.next<VncEvent.Closed>(timeout = 2.seconds)
            assertEquals(VncCloseReason.Dropped(null), closed.reason)
            events.awaitEnd()
            assertTrue("link was not closed", link.isClosed)
            assertEquals(emptyList<ClientMessage>(), withTimeout(2.seconds) { closedMessages.await() })
            assertEquals("cleanup waited for the blocked writer", 1L, gate.count)
            session.close()
            session.routeLost()
            events.awaitEnd()
        } finally {
            gate.countDown()
            session.close()
            events.cancel()
        }
    }

    @Test
    fun aReleaseUnderAFullQueueEvictsADisposableMovementAndKeepsEveryKeyInOrder() = runBlocking {
        val pressDelivered = CompletableDeferred<ClientMessage>()
        val received = CompletableDeferred<List<ClientMessage>>()
        val server = newServer { conn, _ ->
            conn.handshake38(width = 8, height = 8)
            pressDelivered.complete(conn.readClientMessage())
            val after = ArrayList<ClientMessage>()
            repeat(1 + QUEUE_CAPACITY) { after += conn.readClientMessage() }
            received.complete(after)
            conn.awaitEof(5_000)
        }
        val dialer = GatedVncDialer { server.port }
        val (session, events) = connect(dialer)
        val gate = CountDownLatch(1)
        val entered = CountDownLatch(1)
        try {
            val link = dialer.links.single()
            session.pointer(1, 1, 1)
            assertEquals(ClientMessage.Pointer(1, 1, 1), withTimeout(HANG_BOUND) { pressDelivered.await() })

            link.armOutputGate(gate, entered)
            session.pointer(2, 1, 1)
            assertTrue("writer did not reach the output gate", entered.await(5, TimeUnit.SECONDS))
            session.pointer(3, 1, 1)
            for (i in 0 until QUEUE_CAPACITY - 1) {
                session.key(0x100 + i, true)
            }
            assertTrue("link closed while filling the queue before the release", !link.isClosed)
            session.pointer(2, 1, 0)
            assertTrue("session closed although a disposable movement could be evicted", !link.isClosed)

            gate.countDown()
            val after = withTimeout(HANG_BOUND) { received.await() }
            assertEquals(1 + QUEUE_CAPACITY, after.size)
            assertEquals(ClientMessage.Pointer(1, 2, 1), after.first())
            for (i in 0 until QUEUE_CAPACITY - 1) {
                assertEquals(ClientMessage.Key(0x100 + i, true), after[1 + i])
            }
            assertEquals(ClientMessage.Pointer(0, 2, 1), after.last())
            session.close()
            assertEquals(VncCloseReason.ClosedByOwner, events.next<VncEvent.Closed>().reason)
            events.awaitEnd()
        } finally {
            gate.countDown()
            session.close()
            events.cancel()
        }
    }

    @Test
    fun aKeyReleaseUnderAFullQueueEvictsADisposableMovementAndKeepsEveryKeyInOrder() = runBlocking {
        val pressDelivered = CompletableDeferred<ClientMessage>()
        val received = CompletableDeferred<List<ClientMessage>>()
        val server = newServer { conn, _ ->
            conn.handshake38(width = 8, height = 8)
            pressDelivered.complete(conn.readClientMessage())
            val after = ArrayList<ClientMessage>()
            repeat(1 + QUEUE_CAPACITY) { after += conn.readClientMessage() }
            received.complete(after)
            conn.awaitEof(5_000)
        }
        val dialer = GatedVncDialer { server.port }
        val (session, events) = connect(dialer)
        val gate = CountDownLatch(1)
        val entered = CountDownLatch(1)
        try {
            val link = dialer.links.single()
            session.key(0x41, true)
            assertEquals(ClientMessage.Key(0x41, true), withTimeout(HANG_BOUND) { pressDelivered.await() })

            link.armOutputGate(gate, entered)
            session.pointer(2, 1, 0)
            assertTrue("writer did not reach the output gate", entered.await(5, TimeUnit.SECONDS))
            session.pointer(3, 1, 0)
            for (i in 0 until QUEUE_CAPACITY - 1) {
                session.key(0x100 + i, true)
            }
            assertTrue("link closed while filling the queue before the key release", !link.isClosed)
            session.key(0x41, false)
            assertTrue("session closed although a disposable movement could be evicted", !link.isClosed)

            gate.countDown()
            val after = withTimeout(HANG_BOUND) { received.await() }
            assertEquals(1 + QUEUE_CAPACITY, after.size)
            assertEquals(ClientMessage.Pointer(0, 2, 1), after.first())
            for (i in 0 until QUEUE_CAPACITY - 1) {
                assertEquals(ClientMessage.Key(0x100 + i, true), after[1 + i])
            }
            assertEquals(ClientMessage.Key(0x41, false), after.last())
            session.close()
            assertEquals(VncCloseReason.ClosedByOwner, events.next<VncEvent.Closed>().reason)
            events.awaitEnd()
        } finally {
            gate.countDown()
            session.close()
            events.cancel()
        }
    }

    private class GatedOutputStream(private val delegate: OutputStream) : OutputStream() {
        @Volatile
        private var gate: CountDownLatch? = null

        @Volatile
        private var entered: CountDownLatch? = null

        fun arm(gate: CountDownLatch, entered: CountDownLatch) {
            this.gate = gate
            this.entered = entered
        }

        private fun blockIfArmed() {
            val current = gate ?: return
            entered?.countDown()
            if (!current.await(5, TimeUnit.SECONDS)) throw IOException("output gate timed out")
        }

        override fun write(b: Int) {
            blockIfArmed()
            delegate.write(b)
        }

        override fun write(b: ByteArray, off: Int, len: Int) {
            blockIfArmed()
            delegate.write(b, off, len)
        }

        override fun flush() = delegate.flush()

        override fun close() = delegate.close()
    }

    private class GatedVncLink(private val socket: Socket) : VncLink {
        private val gatedOutput = GatedOutputStream(socket.getOutputStream())

        override val input: InputStream = socket.getInputStream()
        override val output: OutputStream = gatedOutput
        private val closed = AtomicBoolean(false)
        val isClosed: Boolean get() = closed.get()

        fun armOutputGate(gate: CountDownLatch, entered: CountDownLatch) = gatedOutput.arm(gate, entered)

        override fun close() {
            if (closed.compareAndSet(false, true)) runCatching { socket.close() }
        }
    }

    private class GatedVncDialer(private val port: () -> Int) : VncDialer {
        val links = CopyOnWriteArrayList<GatedVncLink>()

        override suspend fun open(peer: VncPeer): VncLink {
            val socket = Socket()
            socket.tcpNoDelay = true
            socket.connect(InetSocketAddress(InetAddress.getByName("127.0.0.1"), port()), 5_000)
            return GatedVncLink(socket).also { links += it }
        }
    }

    private companion object {
        const val SENTINEL_KEY = 0x7f
        const val QUEUE_CAPACITY = 256
    }
}
