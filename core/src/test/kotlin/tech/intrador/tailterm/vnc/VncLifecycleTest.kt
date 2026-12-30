package tech.intrador.tailterm.vnc

import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.io.OutputStream
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.cancel
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.withTimeoutOrNull
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import tech.intrador.tailterm.HANG_BOUND
import tech.intrador.tailterm.session.MachineAddressResolver

class VncLifecycleTest {
    private val servers = CopyOnWriteArrayList<FakeVncServer>()

    @After
    fun stopServers() {
        servers.forEach { it.close() }
        servers.forEach { it.throwIfFailed() }
    }

    private fun newServer(handler: (FakeRfbConnection, Int) -> Unit): FakeVncServer =
        FakeVncServer(handler).also { servers += it }

    private fun awaitingPasswordServer(conn: FakeRfbConnection, eof: CompletableDeferred<Boolean>) {
        conn.sendVersion(VNC_VERSION_38)
        conn.expectVersion(VNC_VERSION_38)
        conn.sendSecurityList(2)
        conn.expectSecurityChoice(2)
        conn.sendChallenge()
        eof.complete(conn.awaitEof(5_000))
    }

    private suspend fun VncEventProbe.connect(session: VncSession, width: Int = 2, height: Int = 1) {
        next<VncEvent.PasswordRequired>()
        session.providePassword("password".toCharArray())
        val connected = next<VncEvent.Connected>()
        assertEquals(width, connected.width)
        assertEquals(height, connected.height)
    }

    @Test
    fun closeWhileWaitingForPasswordClosesLinkEmitsClosedOnceAndNeverSendsThePassword() = runBlocking {
        val eof = CompletableDeferred<Boolean>()
        val server = newServer { conn, _ -> awaitingPasswordServer(conn, eof) }
        val dialer = FakeVncDialer(port = { server.port })
        val session = vncConnector(dialer).open(VncDestination(VNC_MACHINE))
        val events = VncEventProbe(session, this)
        try {
            events.next<VncEvent.PasswordRequired>()
            session.close()
            session.close()
            val closed = events.next<VncEvent.Closed>()
            assertEquals(VncCloseReason.ClosedByOwner, closed.reason)
            events.awaitEnd()
            assertTrue("link was not closed", dialer.links.single().isClosed)
            assertTrue("client sent bytes after close", withTimeout(HANG_BOUND) { eof.await() })
            val latePassword = "late".toCharArray()
            session.providePassword(latePassword)
            assertTrue(latePassword.all { it == '\u0000' })
            session.pointer(1, 1, 1)
            session.key(0x41, true)
            session.routeLost()
            events.awaitEnd()
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun routeLostWhileWaitingForPasswordEmitsRouteLostOnceAndClosesLink() = runBlocking {
        val eof = CompletableDeferred<Boolean>()
        val server = newServer { conn, _ -> awaitingPasswordServer(conn, eof) }
        val dialer = FakeVncDialer(port = { server.port })
        val session = vncConnector(dialer).open(VncDestination(VNC_MACHINE))
        val events = VncEventProbe(session, this)
        try {
            events.next<VncEvent.PasswordRequired>()
            session.routeLost()
            session.routeLost()
            session.close()
            assertEquals(VncCloseReason.RouteLost, events.next<VncEvent.Closed>().reason)
            events.awaitEnd()
            assertTrue(dialer.links.single().isClosed)
            assertTrue("client answered after route loss", withTimeout(HANG_BOUND) { eof.await() })
            events.awaitEnd()
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun routeLostWhileReadingBlockedClosesTheSocketAndEmitsRouteLostLast() = runBlocking {
        val eof = CompletableDeferred<Boolean>()
        val server = newServer { conn, _ ->
            conn.handshake38(width = 4, height = 3)
            eof.complete(conn.awaitEof(5_000))
        }
        val dialer = FakeVncDialer(port = { server.port })
        val session = vncConnector(dialer).open(VncDestination(VNC_MACHINE))
        val events = VncEventProbe(session, this)
        try {
            events.connect(session, 4, 3)
            session.routeLost()
            session.routeLost()
            session.close()
            assertEquals(VncCloseReason.RouteLost, events.next<VncEvent.Closed>().reason)
            events.awaitEnd()
            assertTrue(dialer.links.single().isClosed)
            assertTrue(withTimeout(HANG_BOUND) { eof.await() })
            session.pointer(1, 1, 1)
            session.key(0x41, true)
            events.awaitEnd()
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun closeWhileReadingBlockedClosesTheSocketAndEmitsClosedByOwner() = runBlocking {
        val eof = CompletableDeferred<Boolean>()
        val server = newServer { conn, _ ->
            conn.handshake38(width = 4, height = 3)
            eof.complete(conn.awaitEof(5_000))
        }
        val dialer = FakeVncDialer(port = { server.port })
        val session = vncConnector(dialer).open(VncDestination(VNC_MACHINE))
        val events = VncEventProbe(session, this)
        try {
            events.connect(session, 4, 3)
            session.close()
            session.close()
            session.routeLost()
            assertEquals(VncCloseReason.ClosedByOwner, events.next<VncEvent.Closed>().reason)
            events.awaitEnd()
            assertTrue(dialer.links.single().isClosed)
            assertTrue(withTimeout(HANG_BOUND) { eof.await() })
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun aServerDropEmitsDroppedOnceAndLaterCloseOrRouteLostDoesNotEmitAgain() = runBlocking {
        val server = newServer { conn, _ ->
            conn.handshake38(width = 2, height = 1)
        }
        val dialer = FakeVncDialer(port = { server.port })
        val session = vncConnector(dialer).open(VncDestination(VNC_MACHINE))
        val events = VncEventProbe(session, this)
        try {
            events.connect(session)
            val closed = events.next<VncEvent.Closed>()
            assertTrue("Expected Dropped but got ${closed.reason}", closed.reason is VncCloseReason.Dropped)
            events.awaitEnd()
            session.close()
            session.routeLost()
            events.awaitEnd()
            assertTrue(dialer.links.single().isClosed)
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun closeDuringDialCancelsTheAttemptWithoutLeakingALink() = runBlocking {
        val entered = CompletableDeferred<Unit>()
        val cancelled = CompletableDeferred<Unit>()
        val dialer = VncDialer { _ ->
            entered.complete(Unit)
            try {
                kotlinx.coroutines.awaitCancellation()
            } finally {
                cancelled.complete(Unit)
            }
        }
        val session = vncConnector(dialer, RecordingResolver(listOf(ip("100.64.0.10")))).open(VncDestination(VNC_MACHINE))
        val events = VncEventProbe(session, this)
        try {
            withTimeout(HANG_BOUND) { entered.await() }
            session.close()
            assertEquals(VncCloseReason.ClosedByOwner, events.next<VncEvent.Closed>().reason)
            events.awaitEnd()
            withTimeout(HANG_BOUND) { cancelled.await() }
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun closeDuringResolutionCancelsAndNeverCallsTheDialer() = runBlocking {
        val entered = CompletableDeferred<Unit>()
        val cancelled = CompletableDeferred<Unit>()
        val resolver = MachineAddressResolver {
            entered.complete(Unit)
            try {
                kotlinx.coroutines.awaitCancellation()
            } finally {
                cancelled.complete(Unit)
            }
        }
        val dialer = FakeVncDialer(port = { 1 })
        val session = vncConnector(dialer, resolver).open(VncDestination(VNC_MACHINE))
        val events = VncEventProbe(session, this)
        try {
            withTimeout(HANG_BOUND) { entered.await() }
            session.close()
            assertEquals(VncCloseReason.ClosedByOwner, events.next<VncEvent.Closed>().reason)
            events.awaitEnd()
            withTimeout(HANG_BOUND) { cancelled.await() }
            assertEquals(emptyList<VncPeer>(), dialer.dialed)
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun slowCollectorGetsOnlyTheLastCompleteFrameAndEarlierFramesStayImmutable() = runBlocking {
        val firstCaptured = CompletableDeferred<Unit>()
        val allApplied = CompletableDeferred<Unit>()
        val colors = listOf(
            intArrayOf(0x010000, 0x010001),
            intArrayOf(0x020000, 0x020001),
            intArrayOf(0x030000, 0x030001),
            intArrayOf(0x040000, 0x040001),
        )
        val server = newServer { conn, _ ->
            conn.handshake38(width = 2, height = 1)
            conn.sendFramebufferUpdate(rfbRawRect(0, 0, 2, 1, *colors[0]))
            conn.expectRequest(1, 2, 1)
            runBlocking { firstCaptured.await() }
            conn.sendFramebufferUpdate(rfbRawRect(0, 0, 2, 1, *colors[1]))
            conn.expectRequest(1, 2, 1)
            conn.sendFramebufferUpdate(rfbRawRect(0, 0, 2, 1, *colors[2]))
            conn.expectRequest(1, 2, 1)
            conn.sendFramebufferUpdate(rfbRawRect(0, 0, 2, 1, *colors[3]))
            conn.expectRequest(1, 2, 1)
            allApplied.complete(Unit)
            conn.awaitEof(10_000)
        }
        val session = vncConnector(FakeVncDialer({ server.port })).open(VncDestination(VNC_MACHINE))
        val delivered = Channel<VncEvent>(Channel.UNLIMITED)
        val firstFrame = CompletableDeferred<VncEvent.Frame>()
        val releaseFirstFrame = CompletableDeferred<Unit>()
        val collector = launch {
            session.events.collect { event ->
                if (event is VncEvent.Frame && !firstFrame.isCompleted) {
                    firstFrame.complete(event)
                    releaseFirstFrame.await()
                }
                delivered.send(event)
            }
        }
        try {
            val passwordRequired = withTimeout(HANG_BOUND) { delivered.receive() }
            assertEquals(VncEvent.PasswordRequired, passwordRequired)
            session.providePassword("password".toCharArray())
            val connected = withTimeout(HANG_BOUND) { delivered.receive() }
            assertTrue(connected is VncEvent.Connected)

            val first = withTimeout(HANG_BOUND) { firstFrame.await() }
            val firstPixels = first.pixels.copyOf()
            assertArrayEquals(argb(*colors[0]), firstPixels)
            firstCaptured.complete(Unit)
            withTimeout(HANG_BOUND) { allApplied.await() }

            releaseFirstFrame.complete(Unit)
            val firstDelivered = withTimeout(HANG_BOUND) { delivered.receive() }
            assertTrue(firstDelivered === first)
            val latest = withTimeout(HANG_BOUND) { delivered.receive() }
            assertTrue(latest is VncEvent.Frame)
            assertArrayEquals(argb(*colors[3]), (latest as VncEvent.Frame).pixels)
            assertArrayEquals("a delivered Frame was mutated", firstPixels, first.pixels)
            assertEquals("an intermediate frame was delivered", null, withTimeoutOrNull(300) { delivered.receive() })

            session.close()
            val closed = withTimeout(HANG_BOUND) { delivered.receive() }
            assertEquals(VncCloseReason.ClosedByOwner, (closed as VncEvent.Closed).reason)
            collector.join()
        } finally {
            releaseFirstFrame.complete(Unit)
            session.close()
            collector.cancel()
        }
    }

    @Test
    fun inputFloodDoesNotBlockTheCallerCoalescesPointersAndKeepsTheFinalKey() = runBlocking {
        val gate = CountDownLatch(1)
        val received = CompletableDeferred<Int>()
        val server = newServer { conn, _ ->
            conn.handshake38(width = 4, height = 3)
            gate.await(10, TimeUnit.SECONDS)
            var pointers = 0
            var sawFinalPointer = false
            while (true) {
                val message = conn.readClientMessage()
                if (message is ClientMessage.Pointer) {
                    pointers++
                    if (message.buttons == 0 && message.x == 3 && message.y == 2) sawFinalPointer = true
                } else if (message is ClientMessage.Key) {
                    if (!sawFinalPointer || message.keysym != 0x41 || !message.pressed) {
                        throw AssertionError("final pointer did not arrive before the key: seen=$sawFinalPointer, key=$message")
                    }
                    received.complete(pointers)
                    break
                }
            }
            conn.awaitEof(5_000)
        }
        val session = vncConnector(FakeVncDialer({ server.port })).open(VncDestination(VNC_MACHINE))
        val events = VncEventProbe(session, this)
        var flood: kotlinx.coroutines.Job? = null
        try {
            events.connect(session, 4, 3)
            val floodJob = launch(Dispatchers.Default) {
                for (i in 0 until 100_000) {
                    session.pointer(i % 4, (i / 4) % 3, 1)
                }
                session.pointer(3, 2, 0)
                session.key(0x41, true)
            }
            flood = floodJob
            val finished = withTimeoutOrNull(2.seconds) { floodJob.join(); true } ?: false
            gate.countDown()
            assertTrue("pointer/key calls blocked the caller", finished)
            val pointerCount = withTimeout(HANG_BOUND) { received.await() }
            assertTrue("expected pointer coalescing, got $pointerCount pointer messages", pointerCount < 50_000)
            session.close()
            assertEquals(VncCloseReason.ClosedByOwner, events.next<VncEvent.Closed>().reason)
            events.awaitEnd()
        } finally {
            gate.countDown()
            session.close()
            flood?.cancel()
            events.cancel()
        }
    }

    @Test
    fun invalidPointerInputIsDiscardedAndValidKeysymsAreSentAsU32() = runBlocking {
        val received = CompletableDeferred<Unit>()
        val server = newServer { conn, _ ->
            conn.handshake38(width = 4, height = 3)
            conn.expectPointer(255, 3, 2)
            conn.expectKey(0x1008ff11, true)
            conn.expectKey(0x80000000.toInt(), false)
            received.complete(Unit)
            conn.awaitEof(5_000)
        }
        val session = vncConnector(FakeVncDialer({ server.port })).open(VncDestination(VNC_MACHINE))
        val events = VncEventProbe(session, this)
        try {
            events.connect(session, 4, 3)
            session.pointer(-1, 0, 0)
            session.pointer(4, 0, 0)
            session.pointer(0, 3, 0)
            session.pointer(0, -1, 0)
            session.pointer(3, 2, 0x1ff)
            session.key(0x1008ff11, true)
            session.key(0x80000000.toInt(), false)
            withTimeout(HANG_BOUND) { received.await() }
            session.close()
            assertEquals(VncCloseReason.ClosedByOwner, events.next<VncEvent.Closed>().reason)
            events.awaitEnd()
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun aCancellationExceptionFromTheResolverClosesOnceAndDoesNotDial() = runBlocking {
        val resolver = MachineAddressResolver { throw CancellationException("resolver cancelado") }
        val dialer = FakeVncDialer(port = { 1 })
        val session = vncConnector(dialer, resolver).open(VncDestination(VNC_MACHINE))
        val events = VncEventProbe(session, this)
        try {
            val closed = events.next<VncEvent.Closed>(timeout = 3.seconds)
            assertTrue("Expected Unreachable but got ${closed.reason}", closed.reason is VncCloseReason.Unreachable)
            events.awaitEnd()
            assertEquals(emptyList<VncPeer>(), dialer.dialed)
            session.close()
            session.routeLost()
            events.awaitEnd()
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun aCancellationExceptionFromTheDialerClosesOnceAndCleansUp() = runBlocking {
        val dialer = VncDialer { throw CancellationException("dialer cancelado") }
        val session = vncConnector(dialer, RecordingResolver(listOf(ip("100.64.0.10")))).open(VncDestination(VNC_MACHINE))
        val events = VncEventProbe(session, this)
        try {
            val closed = events.next<VncEvent.Closed>(timeout = 3.seconds)
            assertTrue("Expected Unreachable but got ${closed.reason}", closed.reason is VncCloseReason.Unreachable)
            events.awaitEnd()
            session.close()
            session.routeLost()
            events.awaitEnd()
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun aCancellationExceptionDuringHandshakeBeforeRfbStartsClosesTheLinkOnce() = runBlocking {
        val link = bytesThenThrowLink("", CancellationException("cancelado antes do RFB"))
        val dialer = VncDialer { link }
        val session = vncConnector(dialer, RecordingResolver(listOf(ip("100.64.0.10")))).open(VncDestination(VNC_MACHINE))
        val events = VncEventProbe(session, this)
        try {
            val closed = events.next<VncEvent.Closed>(timeout = 3.seconds)
            assertTrue("Expected Unreachable but got ${closed.reason}", closed.reason is VncCloseReason.Unreachable)
            events.awaitEnd()
            assertTrue("link was not closed", link.isClosed)
            session.close()
            session.routeLost()
            events.awaitEnd()
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun aCancellationExceptionDuringHandshakeAfterRfbStartsClosesTheLinkOnce() = runBlocking {
        val link = bytesThenThrowLink(VNC_VERSION_38, CancellationException("cancelado no handshake"))
        val dialer = VncDialer { link }
        val session = vncConnector(dialer, RecordingResolver(listOf(ip("100.64.0.10")))).open(VncDestination(VNC_MACHINE))
        val events = VncEventProbe(session, this)
        try {
            val closed = events.next<VncEvent.Closed>(timeout = 3.seconds)
            assertTrue("Expected Dropped but got ${closed.reason}", closed.reason is VncCloseReason.Dropped)
            events.awaitEnd()
            assertTrue("link was not closed", link.isClosed)
            session.close()
            session.routeLost()
            events.awaitEnd()
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun finishingDropsAnUndeliveredPendingFrameAndStillEndsWithClosed() = runBlocking {
        val frameQueued = CompletableDeferred<Unit>()
        val server = newServer { conn, _ ->
            conn.handshake38(width = 2, height = 1)
            conn.sendFramebufferUpdate(rfbRawRect(0, 0, 2, 1, 0x112233, 0x445566))
            conn.expectRequest(1, 2, 1)
            frameQueued.complete(Unit)
            conn.drainUntilEof()
        }
        val session = vncConnector(FakeVncDialer({ server.port })).open(VncDestination(VNC_MACHINE))
        val connectedSeen = CompletableDeferred<Unit>()
        val releaseConnected = CompletableDeferred<Unit>()
        val delivered = Channel<VncEvent>(Channel.UNLIMITED)
        val collector = launch {
            session.events.collect { event ->
                if (event is VncEvent.Connected) {
                    connectedSeen.complete(Unit)
                    releaseConnected.await()
                }
                delivered.send(event)
            }
        }
        try {
            val passwordRequired = withTimeout(HANG_BOUND) { delivered.receive() }
            assertEquals(VncEvent.PasswordRequired, passwordRequired)
            session.providePassword("password".toCharArray())
            withTimeout(HANG_BOUND) { connectedSeen.await() }
            withTimeout(HANG_BOUND) { frameQueued.await() }

            session.close()
            releaseConnected.complete(Unit)

            val connected = withTimeout(HANG_BOUND) { delivered.receive() }
            assertTrue(connected is VncEvent.Connected)
            val next = withTimeout(HANG_BOUND) { delivered.receive() }
            assertTrue("Expected Closed without a pending Frame, got $next", next is VncEvent.Closed)
            assertEquals(VncCloseReason.ClosedByOwner, (next as VncEvent.Closed).reason)
            collector.join()
        } finally {
            releaseConnected.complete(Unit)
            session.close()
            collector.cancel()
        }
    }

    @Test
    fun routeLostDuringHandshakeClosesTheLinkAndKeepsRouteLostAsTheOnlyClosed() = runBlocking {
        val replied = CompletableDeferred<Unit>()
        val eof = CompletableDeferred<Boolean>()
        val server = newServer { conn, _ ->
            conn.sendVersion(VNC_VERSION_38)
            conn.expectVersion(VNC_VERSION_38)
            replied.complete(Unit)
            eof.complete(conn.awaitEof(5_000))
        }
        val dialer = FakeVncDialer(port = { server.port })
        val session = vncConnector(dialer).open(VncDestination(VNC_MACHINE))
        val events = VncEventProbe(session, this)
        try {
            withTimeout(HANG_BOUND) { replied.await() }
            session.routeLost()
            session.close()
            assertEquals(VncCloseReason.RouteLost, events.next<VncEvent.Closed>().reason)
            events.awaitEnd()
            assertTrue("link was not closed", dialer.links.single().isClosed)
            assertTrue("server did not see the link close", withTimeout(HANG_BOUND) { eof.await() })
            events.awaitEnd()
        } finally {
            session.close()
            events.cancel()
        }
    }
}

private class ScriptedVncLink(
    override val input: InputStream,
    override val output: OutputStream = ByteArrayOutputStream(),
) : VncLink {
    private val closed = AtomicBoolean(false)
    val isClosed: Boolean get() = closed.get()

    override fun close() {
        closed.set(true)
    }
}

private fun bytesThenThrowLink(prefix: String, failure: Throwable): ScriptedVncLink {
    val bytes = prefix.toByteArray(Charsets.US_ASCII)
    return ScriptedVncLink(
        object : InputStream() {
            private var index = 0
            override fun read(): Int {
                if (index < bytes.size) return bytes[index++].toInt() and 0xff
                throw failure
            }
        },
    )
}
