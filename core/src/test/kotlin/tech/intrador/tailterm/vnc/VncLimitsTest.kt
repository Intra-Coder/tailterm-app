package tech.intrador.tailterm.vnc

import java.util.concurrent.CopyOnWriteArrayList
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class VncLimitsTest {
    private val servers = CopyOnWriteArrayList<FakeVncServer>()

    @After
    fun stopServers() {
        servers.forEach { it.close() }
        servers.forEach { it.throwIfFailed() }
    }

    private fun newServer(handler: (FakeRfbConnection, Int) -> Unit): FakeVncServer =
        FakeVncServer(handler).also { servers += it }

    private suspend fun CoroutineScope.collectUntilClosed(session: VncSession): List<VncEvent> {
        val probe = VncEventProbe(session, this)
        val events = mutableListOf<VncEvent>()
        try {
            while (true) {
                val event = probe.nextAny()
                if (event is VncEvent.PasswordRequired) {
                    session.providePassword("password".toCharArray())
                    continue
                }
                events += event
                if (event is VncEvent.Closed) {
                    probe.awaitEnd()
                    break
                }
            }
        } finally {
            probe.cancel()
            session.close()
        }
        return events
    }

    private suspend fun CoroutineScope.sessionEvents(
        server: FakeVncServer,
    ): List<VncEvent> = collectUntilClosed(
        vncConnector(FakeVncDialer(port = { server.port })).open(VncDestination(VNC_MACHINE)),
    )

    private fun serverClosingAfter(
        width: Int,
        height: Int,
        vararg messages: ByteArray,
        configure: FakeRfbConnection.() -> Unit = {},
    ): FakeVncServer = newServer { conn, _ ->
        conn.handshake38(width, height)
        conn.configure()
        messages.forEach(conn::writeBytes)
    }

    private fun serverSendsThenDrains(
        width: Int,
        height: Int,
        vararg messages: ByteArray,
    ): FakeVncServer = newServer { conn, _ ->
        conn.handshake38(width, height)
        messages.forEach(conn::writeBytes)
        conn.drainUntilEof()
    }

    private fun serverInitDrains(
        serverInit: ByteArray,
        afterInit: FakeRfbConnection.() -> Unit = { drainUntilEof() },
    ): FakeVncServer = newServer { conn, _ ->
        conn.handshake38ThroughClientInit()
        conn.writeBytes(serverInit)
        conn.afterInit()
    }

    private fun assertSameReason(expected: VncCloseReason, actual: VncCloseReason) {
        val same = when {
            expected is VncCloseReason.ProtocolError && actual is VncCloseReason.ProtocolError -> true
            expected is VncCloseReason.Dropped && actual is VncCloseReason.Dropped -> true
            expected is VncCloseReason.Unreachable && actual is VncCloseReason.Unreachable -> true
            else -> expected == actual
        }
        assertTrue("Expected $expected but got $actual", same)
    }

    private suspend fun CoroutineScope.assertMessagesClose(
        width: Int,
        height: Int,
        vararg messages: ByteArray,
        expected: VncCloseReason,
    ) {
        val server = serverSendsThenDrains(width, height, *messages)
        val events = sessionEvents(server)
        assertTrue("Expected Connected first, got $events", events.firstOrNull() is VncEvent.Connected)
        val closed = events.last()
        assertTrue("Expected Closed last, got $closed", closed is VncEvent.Closed)
        assertSameReason(expected, (closed as VncEvent.Closed).reason)
        assertTrue(
            "No Frame should be published for a rejected message",
            events.none { it is VncEvent.Frame },
        )
    }

    private suspend fun CoroutineScope.assertAcceptedMessages(
        width: Int,
        height: Int,
        vararg messages: ByteArray,
        expectedPixels: IntArray? = null,
        configure: FakeRfbConnection.() -> Unit = {},
    ): List<VncEvent> {
        val server = serverClosingAfter(width, height, *messages, configure = configure)
        val events = sessionEvents(server)
        assertTrue("Expected Connected first, got $events", events.firstOrNull() is VncEvent.Connected)
        val closed = events.last()
        assertTrue("Expected Dropped after server close, got $closed", (closed as VncEvent.Closed).reason is VncCloseReason.Dropped)
        if (expectedPixels != null) {
            val frames = events.filterIsInstance<VncEvent.Frame>()
            assertEquals("expected one complete frame", 1, frames.size)
            assertArrayEquals(expectedPixels, frames.single().pixels)
        }
        return events
    }

    private suspend fun CoroutineScope.assertServerInitRejected(serverInit: ByteArray) {
        val events = sessionEvents(serverInitDrains(serverInit))
        assertTrue("Expected no Connected, got $events", events.none { it is VncEvent.Connected })
        val closed = events.last()
        assertTrue("Expected Closed last, got $closed", closed is VncEvent.Closed)
        val reason = (closed as VncEvent.Closed).reason
        assertTrue("Expected ProtocolError, got $reason", reason is VncCloseReason.ProtocolError)
    }

    @Test
    fun framebufferDimensionsAndPixelCountAcceptTheExactLimitsAndRejectAbove() = runBlocking {
        for ((width, height) in listOf(8192 to 1, 8192 to 1024)) {
            val server = newServer { conn, _ ->
                conn.handshake38(width, height)
            }
            val events = sessionEvents(server)
            val connected = events.first()
            assertTrue("Expected Connected for ${width}x$height, got $connected", connected is VncEvent.Connected)
            assertEquals(width, (connected as VncEvent.Connected).width)
            assertEquals(height, connected.height)
            assertTrue((events.last() as VncEvent.Closed).reason is VncCloseReason.Dropped)
        }
        for ((width, height) in listOf(0 to 1, 1 to 0, 8193 to 1, 1 to 8193, 8192 to 1025, 4096 to 2049)) {
            assertServerInitRejected(rfbServerInit(width, height))
        }
    }

    @Test
    fun serverNameAtTheLimitIsDiscardedAndAboveItIsRejectedWithoutWaitingForTheName() = runBlocking {
        val allowed = newServer { conn, _ ->
            conn.handshake38(width = 2, height = 1, name = "n".repeat(4096))
        }
        val allowedEvents = sessionEvents(allowed)
        assertTrue(allowedEvents.first() is VncEvent.Connected)
        assertTrue((allowedEvents.last() as VncEvent.Closed).reason is VncCloseReason.Dropped)

        for (length in listOf(4097L, 0xffff_ffffL)) {
            val header = rfbU16(2) + rfbU16(1) + VNC_SERVER_PIXEL_FORMAT + rfbU32(length)
            assertServerInitRejected(header)
        }
    }

    @Test
    fun serverInitPixelFormatMustBeTrueColorWithValidChannels() = runBlocking {
        val invalid = listOf(
            rfbPixelFormat(trueColor = false),
            rfbPixelFormat(redMax = 0),
            rfbPixelFormat(greenMax = 0),
            rfbPixelFormat(blueMax = 0),
            rfbPixelFormat(bitsPerPixel = 7),
            rfbPixelFormat(depth = 0),
            rfbPixelFormat(redShift = 30),
            rfbPixelFormat(greenShift = 40),
            rfbPixelFormat(blueShift = 60),
        )
        for (format in invalid) {
            assertServerInitRejected(rfbServerInit(2, 1, pixelFormat = format))
        }
    }

    @Test
    fun rawRectanglesMustFitTheFramebufferAndCopyRectSourceToo() = runBlocking {
        val bad = listOf(
            rfbFramebufferUpdate(rfbRectHeader(3, 0, 2, 1, 0)),
            rfbFramebufferUpdate(rfbRectHeader(0, 2, 1, 2, 0)),
            rfbFramebufferUpdate(rfbRectHeader(0, 0, 0, 1, 0)),
            rfbFramebufferUpdate(rfbRectHeader(0, 0, 1, 0, 0)),
            rfbFramebufferUpdate(rfbRectHeader(65535, 65535, 65535, 65535, 0)),
            rfbFramebufferUpdate(rfbRectHeader(0, 0, 2, 1, 1) + rfbU16(3) + rfbU16(0)),
            rfbFramebufferUpdate(rfbRectHeader(0, 0, 2, 1, 1) + rfbU16(65535) + rfbU16(65535)),
        )
        for (update in bad) {
            assertMessagesClose(4, 3, update, expected = VncCloseReason.ProtocolError())
        }
    }

    @Test
    fun unsupportedEncodingClosesWithThatEncodingAndPublishesNoPartialFrame() = runBlocking {
        assertMessagesClose(
            2, 1,
            rfbFramebufferUpdate(rfbRectHeader(0, 0, 2, 1, 16)),
            expected = VncCloseReason.UnsupportedEncoding(16),
        )

        val good = rfbFramebufferUpdate(rfbRawRect(0, 0, 2, 1, 0x112233, 0x445566))
        val badSecond = rfbFramebufferUpdate(rfbRectHeader(0, 0, 2, 1, 7))
        val server = serverSendsThenDrains(2, 1, good, badSecond)
        val events = sessionEvents(server)
        val frames = events.filterIsInstance<VncEvent.Frame>()
        assertEquals(1, frames.size)
        assertArrayEquals(argb(0x112233, 0x445566), frames.single().pixels)
        assertEquals(VncCloseReason.UnsupportedEncoding(7), (events.last() as VncEvent.Closed).reason)
    }

    @Test
    fun pixelBudgetPerUpdateAllowsFourFramebuffersAndRejectsTheNextRectangleWithoutPartialFrame() = runBlocking {
        val rects = listOf(
            rfbRawRect(0, 0, 2, 2, 0x010101, 0x010102, 0x010103, 0x010104),
            rfbRawRect(0, 0, 2, 2, 0x020101, 0x020102, 0x020103, 0x020104),
            rfbRawRect(0, 0, 2, 2, 0x030101, 0x030102, 0x030103, 0x030104),
            rfbRawRect(0, 0, 2, 2, 0x040101, 0x040102, 0x040103, 0x040104),
        )
        assertAcceptedMessages(
            2, 2,
            rfbFramebufferUpdate(*rects.toTypedArray()),
            expectedPixels = argb(0x040101, 0x040102, 0x040103, 0x040104),
        )
        assertMessagesClose(
            2, 2,
            rfbFramebufferUpdate(*(rects + rfbRectHeader(0, 0, 1, 1, 0)).toTypedArray()),
            expected = VncCloseReason.ProtocolError(),
        )
    }

    @Test
    fun copyRectHandlesOverlappingRegionsAsARectangleCopy() = runBlocking {
        assertAcceptedMessages(
            3, 1,
            rfbFramebufferUpdate(
                rfbRawRect(0, 0, 3, 1, 0x112233, 0x445566, 0x778899),
                rfbCopyRect(1, 0, 2, 1, 0, 0),
            ),
            expectedPixels = argb(0x112233, 0x112233, 0x445566),
        )
        assertAcceptedMessages(
            1, 3,
            rfbFramebufferUpdate(
                rfbRawRect(0, 0, 1, 3, 0x112233, 0x445566, 0x778899),
                rfbCopyRect(0, 1, 1, 2, 0, 0),
            ),
            expectedPixels = argb(0x112233, 0x112233, 0x445566),
        )
        Unit
    }

    @Test
    fun bellIsIgnoredAndServerCutTextAtLimitIsDiscardedBeforeTheNextFrame() = runBlocking {
        val events = assertAcceptedMessages(
            2, 1,
            byteArrayOf(2),
            rfbServerCutText(65_536),
            rfbFramebufferUpdate(rfbRawRect(0, 0, 2, 1, 0xabcdef, 0x123456)),
            expectedPixels = argb(0xabcdef, 0x123456),
        )
        assertEquals(3, events.size) // Connected, one Frame, Closed — no clipboard event.
        assertTrue(events.none { it !is VncEvent.Connected && it !is VncEvent.Frame && it !is VncEvent.Closed })
    }

    @Test
    fun serverCutTextAboveLimitAndHugeDeclaredLengthAreProtocolErrorsWithoutAllocation() = runBlocking {
        assertMessagesClose(
            2, 1,
            rfbServerCutText(65_537, payload = ByteArray(0)),
            expected = VncCloseReason.ProtocolError(),
        )
        assertMessagesClose(
            2, 1,
            byteArrayOf(3, 0, 0, 0) + rfbU32(0xffff_ffffL),
            expected = VncCloseReason.ProtocolError(),
        )
    }

    @Test
    fun setColorMapEntriesAndUnknownServerMessagesAreProtocolErrors() = runBlocking {
        for (message in listOf(byteArrayOf(1), byteArrayOf(99), byteArrayOf(0xff.toByte()))) {
            assertMessagesClose(2, 1, message, expected = VncCloseReason.ProtocolError())
        }
    }

    @Test
    fun truncatedUpdateDoesNotPublishAPartialFrame() = runBlocking {
        val header = rfbFramebufferUpdate(rfbRectHeader(0, 0, 2, 1, 0))
        val partialPixels = byteArrayOf(0x11, 0x22, 0x33, 0x44)
        val server = serverClosingAfter(2, 1, header + partialPixels)
        val events = sessionEvents(server)
        assertTrue(events.first() is VncEvent.Connected)
        assertTrue(events.none { it is VncEvent.Frame })
        assertTrue((events.last() as VncEvent.Closed).reason is VncCloseReason.Dropped)
    }

    @Test
    fun truncatedServerInitNameClosesDroppedWithoutConnected() = runBlocking {
        val header = rfbU16(2) + rfbU16(1) + VNC_SERVER_PIXEL_FORMAT + rfbU32(10)
        val server = newServer { conn, _ ->
            conn.handshake38ThroughClientInit()
            conn.writeBytes(header + "abc".toByteArray(Charsets.US_ASCII))
        }
        val events = sessionEvents(server)
        assertTrue(events.none { it is VncEvent.Connected })
        val closed = events.single()
        assertTrue(closed is VncEvent.Closed)
        assertTrue((closed as VncEvent.Closed).reason is VncCloseReason.Dropped)
    }
}
