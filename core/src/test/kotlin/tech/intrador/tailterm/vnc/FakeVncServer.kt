package tech.intrador.tailterm.vnc

import java.io.ByteArrayOutputStream
import java.io.Closeable
import java.io.EOFException
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.ConnectException
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.SocketTimeoutException
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.produceIn
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import tech.intrador.tailterm.HANG_BOUND
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.session.MachineAddressResolver

internal const val VNC_VERSION_33 = "RFB 003.003\n"
internal const val VNC_VERSION_37 = "RFB 003.007\n"
internal const val VNC_VERSION_38 = "RFB 003.008\n"
internal const val VNC_VERSION_APPLE = "RFB 003.889\n"

internal val VNC_CHALLENGE: ByteArray = hex("000102030405060708090a0b0c0d0e0f")
internal val VNC_PASSWORD_RESPONSE: ByteArray = hex("b866924125c8eebb9debc1db61c538e2")

internal fun ip(text: String): InetAddress = InetAddress.getByName(text)

internal fun hex(text: String): ByteArray {
    val clean = text.filterNot(Char::isWhitespace)
    require(clean.length % 2 == 0) { "odd hex length" }
    return ByteArray(clean.length / 2) { i -> clean.substring(i * 2, i * 2 + 2).toInt(16).toByte() }
}

internal fun ByteArray.hex(): String = joinToString("") { "%02x".format(it) }

internal fun argb(vararg rgb: Int): IntArray = IntArray(rgb.size) { 0xFF000000.toInt() or rgb[it] }

internal fun rfbU8(value: Int): ByteArray = byteArrayOf(value.toByte())
internal fun rfbU16(value: Int): ByteArray = byteArrayOf((value ushr 8).toByte(), value.toByte())
internal fun rfbU32(value: Long): ByteArray = byteArrayOf(
    (value ushr 24).toByte(),
    (value ushr 16).toByte(),
    (value ushr 8).toByte(),
    value.toByte(),
)
internal fun rfbS32(value: Int): ByteArray = rfbU32(value.toLong() and 0xffff_ffffL)

internal fun rfbPixelFormat(
    bitsPerPixel: Int = 32,
    depth: Int = 24,
    bigEndian: Boolean = false,
    trueColor: Boolean = true,
    redMax: Int = 255,
    greenMax: Int = 255,
    blueMax: Int = 255,
    redShift: Int = 16,
    greenShift: Int = 8,
    blueShift: Int = 0,
): ByteArray = ByteArrayOutputStream().apply {
    write(bitsPerPixel)
    write(depth)
    write(if (bigEndian) 1 else 0)
    write(if (trueColor) 1 else 0)
    write(rfbU16(redMax))
    write(rfbU16(greenMax))
    write(rfbU16(blueMax))
    write(redShift)
    write(greenShift)
    write(blueShift)
    write(byteArrayOf(0, 0, 0))
}.toByteArray()

internal val VNC_SERVER_PIXEL_FORMAT: ByteArray = rfbPixelFormat()

internal val VNC_CLIENT_SET_PIXEL_FORMAT: ByteArray =
    byteArrayOf(0, 0, 0, 0) + rfbPixelFormat()

internal val VNC_CLIENT_SET_ENCODINGS: ByteArray =
    ByteArrayOutputStream().apply {
        write(2)
        write(0)
        write(rfbU16(2))
        write(rfbS32(0))
        write(rfbS32(1))
    }.toByteArray()

internal fun rfbFramebufferRequest(incremental: Int, width: Int, height: Int, x: Int = 0, y: Int = 0): ByteArray =
    ByteArrayOutputStream().apply {
        write(3)
        write(incremental)
        write(rfbU16(x))
        write(rfbU16(y))
        write(rfbU16(width))
        write(rfbU16(height))
    }.toByteArray()

internal fun rfbClientInit(shared: Int = 1): ByteArray = rfbU8(shared)

internal fun rfbServerInit(
    width: Int,
    height: Int,
    pixelFormat: ByteArray = VNC_SERVER_PIXEL_FORMAT,
    name: String = "mac",
): ByteArray {
    val nameBytes = name.toByteArray(Charsets.US_ASCII)
    return ByteArrayOutputStream().apply {
        write(rfbU16(width))
        write(rfbU16(height))
        write(pixelFormat)
        write(rfbU32(nameBytes.size.toLong()))
        write(nameBytes)
    }.toByteArray()
}

internal fun rfbSecurityList(vararg types: Int): ByteArray = ByteArrayOutputStream().apply {
    write(types.size)
    types.forEach { write(it) }
}.toByteArray()

internal fun rfbSecurityResult(failed: Boolean): ByteArray = rfbU32(if (failed) 1L else 0L)

internal fun rfbRectHeader(x: Int, y: Int, width: Int, height: Int, encoding: Int): ByteArray =
    ByteArrayOutputStream().apply {
        write(rfbU16(x))
        write(rfbU16(y))
        write(rfbU16(width))
        write(rfbU16(height))
        write(rfbS32(encoding))
    }.toByteArray()

/** Wire bytes for 0x00RRGGBB pixels in the requested little-endian 32-bpp format. */
internal fun rfbRawPixels(vararg colors: Int): ByteArray = ByteArrayOutputStream().apply {
    colors.forEach { color ->
        val rgb = color and 0x00ff_ffff
        write(rgb and 0xff)
        write((rgb ushr 8) and 0xff)
        write((rgb ushr 16) and 0xff)
        write(0)
    }
}.toByteArray()

internal fun rfbRawRect(x: Int, y: Int, width: Int, height: Int, vararg colors: Int): ByteArray =
    rfbRectHeader(x, y, width, height, 0) + rfbRawPixels(*colors)

internal fun rfbCopyRect(x: Int, y: Int, width: Int, height: Int, srcX: Int, srcY: Int): ByteArray =
    rfbRectHeader(x, y, width, height, 1) + rfbU16(srcX) + rfbU16(srcY)

internal fun rfbFramebufferUpdate(vararg rectangles: ByteArray): ByteArray =
    ByteArrayOutputStream().apply {
        write(0)
        write(0)
        write(rfbU16(rectangles.size))
        rectangles.forEach { write(it) }
    }.toByteArray()

internal fun rfbServerCutText(length: Int, payload: ByteArray = ByteArray(length) { 0x41 }): ByteArray =
    ByteArrayOutputStream().apply {
        write(3)
        write(byteArrayOf(0, 0, 0))
        write(rfbU32(length.toLong() and 0xffff_ffffL))
        write(payload)
    }.toByteArray()

internal class FakeRfbConnection(private val socket: Socket) : Closeable {
    val input: InputStream = socket.getInputStream()
    val output: OutputStream = socket.getOutputStream()

    init {
        socket.tcpNoDelay = true
        socket.receiveBufferSize = 4096
        socket.soTimeout = 10_000
    }

    fun readExact(count: Int): ByteArray {
        val bytes = ByteArray(count)
        var offset = 0
        while (offset < count) {
            val read = input.read(bytes, offset, count - offset)
            if (read < 0) throw EOFException("EOF after $offset of $count bytes")
            offset += read
        }
        return bytes
    }

    fun readExpected(expected: ByteArray) {
        val actual = readExact(expected.size)
        if (!actual.contentEquals(expected)) {
            throw AssertionError("expected ${expected.hex()} but got ${actual.hex()}")
        }
    }

    fun readU8(): Int = readExact(1)[0].toInt() and 0xff

    fun readU16(): Int = (readU8() shl 8) or readU8()

    fun readU32(): Long =
        (readU8().toLong() shl 24) or
            (readU8().toLong() shl 16) or
            (readU8().toLong() shl 8) or
            readU8().toLong()

    fun readS32(): Int = readU32().toInt()

    fun writeBytes(bytes: ByteArray) {
        output.write(bytes)
        output.flush()
    }

    fun sendVersion(version: String) = writeBytes(version.toByteArray(Charsets.US_ASCII))

    fun expectVersion(version: String) = readExpected(version.toByteArray(Charsets.US_ASCII))

    fun sendSecurityList(vararg types: Int) = writeBytes(rfbSecurityList(*types))

    fun expectSecurityChoice(type: Int) = readExpected(rfbU8(type))

    fun sendSecurityType33(type: Int) = writeBytes(rfbU32(type.toLong()))

    fun sendChallenge(challenge: ByteArray = VNC_CHALLENGE) = writeBytes(challenge)

    fun expectVncResponse(expected: ByteArray = VNC_PASSWORD_RESPONSE) = readExpected(expected)

    fun sendSecurityResult(failed: Boolean) = writeBytes(rfbSecurityResult(failed))

    fun expectClientInit(shared: Int = 1) = readExpected(rfbClientInit(shared))

    fun sendServerInit(
        width: Int,
        height: Int,
        pixelFormat: ByteArray = VNC_SERVER_PIXEL_FORMAT,
        name: String = "mac",
    ) = writeBytes(rfbServerInit(width, height, pixelFormat, name))

    fun expectClientSetup(width: Int, height: Int, firstRequestIncremental: Int = 0) {
        readExpected(VNC_CLIENT_SET_PIXEL_FORMAT)
        readExpected(VNC_CLIENT_SET_ENCODINGS)
        expectRequest(firstRequestIncremental, width, height)
    }

    /** Server side of the standard RFB 3.8 + VNC Authentication handshake used by tests. */
    fun handshake38(
        width: Int = 2,
        height: Int = 1,
        name: String = "mac",
        expectedResponse: ByteArray = VNC_PASSWORD_RESPONSE,
    ) {
        handshake38ThroughClientInit(expectedResponse)
        sendServerInit(width, height, name = name)
        expectClientSetup(width, height)
    }

    /** RFB 3.8 VNC Auth up to ClientInit, leaving ServerInit to the caller. */
    fun handshake38ThroughClientInit(expectedResponse: ByteArray = VNC_PASSWORD_RESPONSE) {
        sendVersion(VNC_VERSION_38)
        expectVersion(VNC_VERSION_38)
        sendSecurityList(1, 2)
        expectSecurityChoice(2)
        sendChallenge()
        expectVncResponse(expectedResponse)
        sendSecurityResult(failed = false)
        expectClientInit()
    }

    fun expectRequest(incremental: Int, width: Int, height: Int) =
        readExpected(rfbFramebufferRequest(incremental, width, height))

    fun sendFramebufferUpdate(vararg rectangles: ByteArray) =
        writeBytes(rfbFramebufferUpdate(*rectangles))

    fun readClientMessage(): ClientMessage {
        return when (val type = readU8()) {
            3 -> ClientMessage.Request(
                incremental = readU8(),
                x = readU16(),
                y = readU16(),
                width = readU16(),
                height = readU16(),
            )
            4 -> {
                val down = readU8()
                readExact(2)
                ClientMessage.Key(keysym = readU32().toInt(), pressed = down != 0)
            }
            5 -> ClientMessage.Pointer(buttons = readU8(), x = readU16(), y = readU16())
            else -> ClientMessage.Other(type)
        }
    }

    fun expectPointer(buttons: Int, x: Int, y: Int) {
        readExpected(byteArrayOf(5, buttons.toByte()) + rfbU16(x) + rfbU16(y))
    }

    fun expectKey(keysym: Int, pressed: Boolean) {
        readExpected(byteArrayOf(4, if (pressed) 1 else 0, 0, 0) + rfbU32(keysym.toLong() and 0xffff_ffffL))
    }

    /** True when the client closes the connection without sending any byte first. */
    fun awaitEof(timeoutMs: Int = 3_000): Boolean {
        val previous = socket.soTimeout
        socket.soTimeout = timeoutMs
        return try {
            input.read() == -1
        } catch (_: SocketTimeoutException) {
            false
        } catch (_: IOException) {
            true
        } finally {
            runCatching { socket.soTimeout = previous }
        }
    }

    /** Reads and discards client bytes until EOF, so a test server keeps its connection open. */
    fun drainUntilEof() {
        try {
            while (input.read() != -1) Unit
        } catch (_: IOException) {
            // EOF/reset is the expected end.
        }
    }

    override fun close() {
        runCatching { socket.close() }
    }
}

internal sealed interface ClientMessage {
    data class Pointer(val buttons: Int, val x: Int, val y: Int) : ClientMessage
    data class Key(val keysym: Int, val pressed: Boolean) : ClientMessage
    data class Request(val incremental: Int, val x: Int, val y: Int, val width: Int, val height: Int) : ClientMessage
    data class Other(val type: Int) : ClientMessage
}

internal class FakeVncServer(
    private val handler: (FakeRfbConnection, Int) -> Unit,
) : Closeable {
    private val serverSocket = ServerSocket(0, 50, InetAddress.getByName("127.0.0.1"))
    val port: Int = serverSocket.localPort
    private val running = AtomicBoolean(true)
    private val connections = CopyOnWriteArrayList<FakeRfbConnection>()
    private val failure = AtomicReference<Throwable?>(null)
    private val acceptThread = Thread({ acceptLoop() }, "fake-vnc-server").apply {
        isDaemon = true
        start()
    }

    private fun acceptLoop() {
        var index = 0
        while (running.get()) {
            val socket = try {
                serverSocket.accept()
            } catch (_: Exception) {
                break
            }
            val connection = FakeRfbConnection(socket)
            connections += connection
            val connectionIndex = index++
            Thread({
                try {
                    handler(connection, connectionIndex)
                } catch (error: Throwable) {
                    failure.compareAndSet(null, error)
                } finally {
                    connection.close()
                }
            }, "fake-vnc-connection-$connectionIndex").apply {
                isDaemon = true
                start()
            }
        }
    }

    fun throwIfFailed() {
        failure.get()?.let { throw AssertionError("Fake VNC server handler failed", it) }
    }

    override fun close() {
        running.set(false)
        runCatching { serverSocket.close() }
        connections.forEach { it.close() }
    }
}

internal class FakeVncLink(private val socket: Socket) : VncLink {
    override val input: InputStream = socket.getInputStream()
    override val output: OutputStream = socket.getOutputStream()
    private val closed = AtomicBoolean(false)

    val isClosed: Boolean get() = closed.get()

    override fun close() {
        if (closed.compareAndSet(false, true)) {
            runCatching { socket.close() }
        }
    }
}

internal class FakeVncDialer(
    private val port: () -> Int,
    private val refusing: Set<InetAddress> = emptySet(),
    private val hanging: Set<InetAddress> = emptySet(),
    private val routeRefusals: Map<InetAddress, () -> VncRouteRefusal> = emptyMap(),
    private val onOpen: suspend (VncPeer) -> Unit = {},
) : VncDialer {
    val dialed = CopyOnWriteArrayList<VncPeer>()
    val links = CopyOnWriteArrayList<FakeVncLink>()

    override suspend fun open(peer: VncPeer): VncLink {
        dialed += peer
        onOpen(peer)
        routeRefusals[peer.address]?.let { throw it() }
        if (peer.address in hanging) awaitCancellation()
        if (peer.address in refusing) throw ConnectException("Connection refused")
        val socket = Socket()
        socket.tcpNoDelay = true
        socket.sendBufferSize = 4096
        socket.connect(InetSocketAddress(InetAddress.getByName("127.0.0.1"), port()), 5_000)
        return FakeVncLink(socket).also { links += it }
    }
}

internal class VncEventProbe(session: VncSession, scope: CoroutineScope) {
    private val channel = session.events.produceIn(scope)

    suspend fun nextAny(timeout: Duration = HANG_BOUND): VncEvent = withTimeout(timeout) { channel.receive() }

    suspend inline fun <reified T : VncEvent> next(timeout: Duration = HANG_BOUND): T {
        val event = nextAny(timeout)
        assertTrue("Expected ${T::class.simpleName} but got $event", event is T)
        return event as T
    }

    suspend fun awaitEnd() {
        val extra = withTimeout(HANG_BOUND) { channel.receiveCatching().getOrNull() }
        assertEquals("Unexpected event after Closed", null, extra)
    }

    fun cancel() = channel.cancel()
}

/** A tailnet Machine name used by the fixtures. */
internal val VNC_MACHINE = Machine(address = "mac", name = "mac", loginUser = "macuser")

/** Records a resolver call and answers with [answers]. */
internal class RecordingResolver(private val answers: List<InetAddress>) : MachineAddressResolver {
    val lookups = CopyOnWriteArrayList<String>()

    override suspend fun resolve(address: String): List<InetAddress> {
        lookups += address
        return answers
    }
}

internal fun vncConnector(
    dialer: VncDialer,
    resolver: MachineAddressResolver = RecordingResolver(listOf(InetAddress.getByName("100.64.0.10"))),
    route: (Machine) -> tech.intrador.tailterm.session.VpnRoute = { tech.intrador.tailterm.session.VpnRoute.Present },
    handshakeTimeout: Duration = 10.seconds,
) = VncSessionConnector(
    dial = dialer,
    routeObservation = route,
    resolver = resolver,
    handshakeTimeout = handshakeTimeout,
)

