package tech.intrador.tailterm.vnc

import java.lang.management.ManagementFactory
import java.util.Locale
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import tech.intrador.tailterm.HANG_BOUND

class VncMemoryProbeTest {
    private fun usedMiB(): Double {
        repeat(3) {
            System.gc()
            Thread.sleep(100)
        }
        val used = ManagementFactory.getMemoryMXBean().heapMemoryUsage.used
        return used / (1024.0 * 1024.0)
    }

    @Test
    fun measureMaxFramebufferMemoryBudget() = runBlocking {
        val width = 8192
        val height = 1024
        val baseline = usedMiB()
        val sendSecond = CompletableDeferred<Unit>()
        val secondQueued = CompletableDeferred<Unit>()
        val server = FakeVncServer { conn, _ ->
            conn.handshake38(width = width, height = height)
            conn.sendFramebufferUpdate(rfbCopyRect(0, 0, width, height, 0, 0))
            conn.expectRequest(1, width, height)
            runBlocking { sendSecond.await() }
            conn.sendFramebufferUpdate(rfbCopyRect(0, 0, width, height, 0, 0))
            conn.expectRequest(1, width, height)
            secondQueued.complete(Unit)
            conn.drainUntilEof()
        }
        val session = vncConnector(FakeVncDialer({ server.port })).open(VncDestination(VNC_MACHINE))
        val delivered = Channel<VncEvent>(Channel.UNLIMITED)
        val firstFrameReceived = CompletableDeferred<VncEvent.Frame>()
        val releaseFirst = CompletableDeferred<Unit>()
        val collector = launch {
            session.events.collect { event ->
                if (event is VncEvent.Frame && !firstFrameReceived.isCompleted) {
                    firstFrameReceived.complete(event)
                    releaseFirst.await()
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
            val heldFrame = withTimeout(HANG_BOUND) { firstFrameReceived.await() }
            assertEquals(width * height, heldFrame.pixels.size)
            val withFirstFrame = usedMiB()

            sendSecond.complete(Unit)
            withTimeout(HANG_BOUND) { secondQueued.await() }
            val withPendingFrame = usedMiB()

            session.close()
            val afterClose = usedMiB()
            assertEquals(width * height, heldFrame.pixels.size)
            println(
                String.format(
                    Locale.ROOT,
                    "MEMORY_PROBE baseline=%.1f withFirstFrame=%.1f (+%.1f) withPendingFrame=%.1f (+%.1f) afterClose=%.1f (+%.1f)",
                    baseline,
                    withFirstFrame,
                    withFirstFrame - baseline,
                    withPendingFrame,
                    withPendingFrame - baseline,
                    afterClose,
                    afterClose - baseline,
                ),
            )
            releaseFirst.complete(Unit)
            Unit
        } finally {
            releaseFirst.complete(Unit)
            session.close()
            collector.cancel()
            server.close()
        }
    }
}
