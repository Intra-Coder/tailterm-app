package tech.intrador.tailterm.vnc

import java.util.concurrent.CopyOnWriteArrayList
import kotlin.time.Duration.Companion.milliseconds
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import tech.intrador.tailterm.HANG_BOUND

class VncSessionTest {
    private val servers = CopyOnWriteArrayList<FakeVncServer>()

    @After
    fun stopServers() {
        servers.forEach { it.close() }
        servers.forEach { it.throwIfFailed() }
    }

    private fun newServer(handler: (FakeRfbConnection, Int) -> Unit): FakeVncServer =
        FakeVncServer(handler).also { servers += it }

    private fun basicVersionServer(
        serverVersion: String,
        expectedClientVersion: String,
        width: Int = 2,
        height: Int = 1,
        pixels: IntArray = intArrayOf(0x112233, 0x445566),
        security: (FakeRfbConnection) -> Unit,
    ): FakeVncServer = newServer { conn, _ ->
        conn.sendVersion(serverVersion)
        conn.expectVersion(expectedClientVersion)
        security(conn)
        conn.sendSecurityResult(failed = false)
        conn.expectClientInit()
        conn.sendServerInit(width, height)
        conn.expectClientSetup(width, height)
        conn.sendFramebufferUpdate(rfbRawRect(0, 0, width, height, *pixels))
        conn.drainUntilEof()
    }

    private suspend fun CoroutineScope.assertConnects(server: FakeVncServer) {
        val session = vncConnector(FakeVncDialer({ server.port })).open(VncDestination(VNC_MACHINE, 5900))
        val events = VncEventProbe(session, this)
        try {
            events.next<VncEvent.PasswordRequired>()
            val password = "password".toCharArray()
            session.providePassword(password)
            assertTrue("password array was not cleared", password.all { it == '\u0000' })
            val connected = events.next<VncEvent.Connected>()
            assertEquals(2, connected.width)
            assertEquals(1, connected.height)
            val frame = events.next<VncEvent.Frame>()
            assertArrayEquals(argb(0x112233, 0x445566), frame.pixels)
            session.close()
            assertEquals(VncCloseReason.ClosedByOwner, events.next<VncEvent.Closed>().reason)
            events.awaitEnd()
        } finally {
            session.close()
            events.cancel()
        }
    }

    private fun vncAuth38(conn: FakeRfbConnection) {
        conn.sendSecurityList(1, 2)
        conn.expectSecurityChoice(2)
        conn.sendChallenge()
        conn.expectVncResponse()
    }

    @Test
    fun authenticatedSessionObservesRawAndCopyRectPixelsAndSendsPointerAndKeys() = runBlocking {
        val inputSeen = CompletableDeferred<List<ClientMessage>>()
        val firstFrameRead = CompletableDeferred<Unit>()
        val server = newServer { conn, _ ->
            conn.sendVersion(VNC_VERSION_38)
            conn.expectVersion(VNC_VERSION_38)
            conn.sendSecurityList(1, 2)
            conn.expectSecurityChoice(2)
            conn.sendChallenge()
            conn.expectVncResponse()
            conn.sendSecurityResult(failed = false)
            conn.expectClientInit()
            // The name is server text and must never reach events or close reasons.
            conn.sendServerInit(4, 3, name = "Mac privado do dono")
            conn.expectClientSetup(4, 3)

            conn.sendFramebufferUpdate(
                rfbRawRect(
                    0, 0, 4, 3,
                    0x102030, 0x405060, 0x708090, 0xa0b0c0,
                    0x010203, 0x040506, 0x070809, 0x0a0b0c,
                    0x111213, 0x141516, 0x171819, 0x1a1b1c,
                ),
            )
            conn.expectRequest(1, 4, 3)
            runBlocking { firstFrameRead.await() }
            conn.sendFramebufferUpdate(
                rfbRawRect(0, 0, 2, 2, 0xffffff, 0x123456, 0xabcdef, 0x0000ff),
                rfbCopyRect(2, 0, 2, 1, 0, 0),
            )
            conn.expectRequest(1, 4, 3)
            inputSeen.complete(
                listOf(
                    conn.readClientMessage(),
                    conn.readClientMessage(),
                    conn.readClientMessage(),
                ),
            )
            conn.awaitEof(5_000)
        }
        val dialer = FakeVncDialer(port = { server.port })

        val session = vncConnector(dialer).open(VncDestination(VNC_MACHINE, 5900))
        val events = VncEventProbe(session, this)
        try {
            // Input before Connected is ignored, not queued for later.
            session.pointer(1, 1, 1)
            session.key(0x41, true)

            val passwordRequired = events.next<VncEvent.PasswordRequired>()
            assertEquals(VncEvent.PasswordRequired, passwordRequired)
            session.pointer(2, 2, 0)
            session.key(0x42, true)
            val password = "password".toCharArray()
            session.providePassword(password)
            assertTrue("provided password array was not cleared", password.all { it == '\u0000' })

            val connected = events.next<VncEvent.Connected>()
            assertEquals(4, connected.width)
            assertEquals(3, connected.height)
            val firstFrame = events.next<VncEvent.Frame>()
            assertArrayEquals(
                argb(
                    0x102030, 0x405060, 0x708090, 0xa0b0c0,
                    0x010203, 0x040506, 0x070809, 0x0a0b0c,
                    0x111213, 0x141516, 0x171819, 0x1a1b1c,
                ),
                firstFrame.pixels,
            )
            val firstSnapshot = firstFrame.pixels.copyOf()
            firstFrameRead.complete(Unit)
            val secondFrame = events.next<VncEvent.Frame>()
            assertArrayEquals(
                argb(
                    0xffffff, 0x123456, 0xffffff, 0x123456,
                    0xabcdef, 0x0000ff, 0x070809, 0x0a0b0c,
                    0x111213, 0x141516, 0x171819, 0x1a1b1c,
                ),
                secondFrame.pixels,
            )
            assertArrayEquals("an earlier Frame was mutated", firstSnapshot, firstFrame.pixels)

            session.pointer(2, 1, 3)
            session.key(0x41, true)
            session.key(0x41, false)
            val received = withTimeout(HANG_BOUND) { inputSeen.await() }
            assertEquals(
                listOf(
                    ClientMessage.Pointer(3, 2, 1),
                    ClientMessage.Key(0x41, true),
                    ClientMessage.Key(0x41, false),
                ),
                received,
            )

            session.providePassword("ignored".toCharArray())
            session.close()
            assertEquals(VncCloseReason.ClosedByOwner, events.next<VncEvent.Closed>().reason)
            events.awaitEnd()
            assertTrue(dialer.links.all { it.isClosed })
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun version33NegotiatesWithU32SecurityType() = runBlocking {
        val server = basicVersionServer(VNC_VERSION_33, VNC_VERSION_33) { conn ->
            conn.sendSecurityType33(2)
            conn.sendChallenge()
            conn.expectVncResponse()
        }
        assertConnects(server)
    }

    @Test
    fun version37NegotiatesAs37() = runBlocking {
        val server = basicVersionServer(VNC_VERSION_37, VNC_VERSION_37) { conn ->
            conn.sendSecurityList(2)
            conn.expectSecurityChoice(2)
            conn.sendChallenge()
            conn.expectVncResponse()
        }
        assertConnects(server)
    }

    @Test
    fun version38NegotiatesAs38() = runBlocking {
        val server = basicVersionServer(VNC_VERSION_38, VNC_VERSION_38) { conn ->
            conn.sendSecurityList(1, 2)
            conn.expectSecurityChoice(2)
            conn.sendChallenge()
            conn.expectVncResponse()
        }
        assertConnects(server)
    }

    @Test
    fun unknown3xMinorNegotiatesAs33() = runBlocking {
        val server = basicVersionServer("RFB 003.005\n", VNC_VERSION_33) { conn ->
            conn.sendSecurityType33(2)
            conn.sendChallenge()
            conn.expectVncResponse()
        }
        assertConnects(server)
    }

    @Test
    fun apple889MinorAnswers38ToGetSecurityList() = runBlocking {
        val server = basicVersionServer(VNC_VERSION_APPLE, VNC_VERSION_38) { conn ->
            conn.sendSecurityList(2)
            conn.expectSecurityChoice(2)
            conn.sendChallenge()
            conn.expectVncResponse()
        }
        assertConnects(server)
    }

    @Test
    fun majorVersionOtherThan3IsUnsupportedWithoutAnswering() = runBlocking {
        val eof = CompletableDeferred<Boolean>()
        val server = newServer { conn, _ ->
            conn.sendVersion("RFB 004.000\n")
            eof.complete(conn.awaitEof())
        }
        val session = vncConnector(FakeVncDialer({ server.port })).open(VncDestination(VNC_MACHINE))
        val events = VncEventProbe(session, this)
        try {
            assertEquals(VncCloseReason.UnsupportedVersion, events.next<VncEvent.Closed>().reason)
            events.awaitEnd()
            assertTrue("client wrote after an unsupported version", withTimeout(HANG_BOUND) { eof.await() })
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun malformedVersionIsProtocolError() = runBlocking {
        val server = newServer { conn, _ ->
            conn.writeBytes("NOT-A-VERSION".toByteArray(Charsets.US_ASCII))
            conn.awaitEof()
        }
        val session = vncConnector(FakeVncDialer({ server.port })).open(VncDestination(VNC_MACHINE))
        val events = VncEventProbe(session, this)
        try {
            val closed = events.next<VncEvent.Closed>()
            assertTrue("Expected ProtocolError but got ${closed.reason}", closed.reason is VncCloseReason.ProtocolError)
            events.awaitEnd()
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun onlyNoneSecurityTypeIsRefusedWithoutChoiceOrInput() = runBlocking {
        val eof = CompletableDeferred<Boolean>()
        val server = newServer { conn, _ ->
            conn.sendVersion(VNC_VERSION_38)
            conn.expectVersion(VNC_VERSION_38)
            conn.sendSecurityList(1)
            eof.complete(conn.awaitEof())
        }
        val session = vncConnector(FakeVncDialer({ server.port })).open(VncDestination(VNC_MACHINE))
        val events = VncEventProbe(session, this)
        try {
            session.pointer(1, 1, 1)
            session.key(0x41, true)
            assertEquals(VncCloseReason.UnauthenticatedRefused, events.next<VncEvent.Closed>().reason)
            events.awaitEnd()
            assertTrue("client chose a security mode or sent input", withTimeout(HANG_BOUND) { eof.await() })
            val password = "none".toCharArray()
            session.providePassword(password)
            assertTrue(password.all { it == '\u0000' })
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun emptySecurityListWithReasonIsUnsupportedAuthentication() = runBlocking {
        val eof = CompletableDeferred<Boolean>()
        val server = newServer { conn, _ ->
            conn.sendVersion(VNC_VERSION_38)
            conn.expectVersion(VNC_VERSION_38)
            conn.writeBytes(rfbU8(0))
            // No reason bytes follow: a client that reads the reason would never see EOF promptly.
            eof.complete(conn.awaitEof(2_000))
        }
        val session = vncConnector(FakeVncDialer({ server.port })).open(VncDestination(VNC_MACHINE))
        val events = VncEventProbe(session, this)
        try {
            assertEquals(VncCloseReason.UnsupportedAuthentication, events.next<VncEvent.Closed>().reason)
            events.awaitEnd()
            assertTrue("client waited for or answered the empty-list reason", withTimeout(HANG_BOUND) { eof.await() })
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun securityListWithoutVncAuthButWithOtherTypesIsUnsupportedAuthentication() = runBlocking {
        val eof = CompletableDeferred<Boolean>()
        val server = newServer { conn, _ ->
            conn.sendVersion(VNC_VERSION_38)
            conn.expectVersion(VNC_VERSION_38)
            conn.sendSecurityList(1, 30, 36)
            eof.complete(conn.awaitEof())
        }
        val session = vncConnector(FakeVncDialer({ server.port })).open(VncDestination(VNC_MACHINE))
        val events = VncEventProbe(session, this)
        try {
            assertEquals(VncCloseReason.UnsupportedAuthentication, events.next<VncEvent.Closed>().reason)
            events.awaitEnd()
            assertTrue(withTimeout(HANG_BOUND) { eof.await() })
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun version33SecurityType1IsUnauthenticatedRefused() = runBlocking {
        val eof = CompletableDeferred<Boolean>()
        val server = newServer { conn, _ ->
            conn.sendVersion(VNC_VERSION_33)
            conn.expectVersion(VNC_VERSION_33)
            conn.sendSecurityType33(1)
            eof.complete(conn.awaitEof())
        }
        val session = vncConnector(FakeVncDialer({ server.port })).open(VncDestination(VNC_MACHINE))
        val events = VncEventProbe(session, this)
        try {
            assertEquals(VncCloseReason.UnauthenticatedRefused, events.next<VncEvent.Closed>().reason)
            events.awaitEnd()
            assertTrue(withTimeout(HANG_BOUND) { eof.await() })
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun version33UnknownSecurityTypeIsUnsupportedAuthentication() = runBlocking {
        val eof = CompletableDeferred<Boolean>()
        val server = newServer { conn, _ ->
            conn.sendVersion(VNC_VERSION_33)
            conn.expectVersion(VNC_VERSION_33)
            conn.sendSecurityType33(30)
            eof.complete(conn.awaitEof())
        }
        val session = vncConnector(FakeVncDialer({ server.port })).open(VncDestination(VNC_MACHINE))
        val events = VncEventProbe(session, this)
        try {
            assertEquals(VncCloseReason.UnsupportedAuthentication, events.next<VncEvent.Closed>().reason)
            events.awaitEnd()
            assertTrue(withTimeout(HANG_BOUND) { eof.await() })
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun wrongPasswordIsAuthenticationFailedWithoutReadingReasonOrSendingClientInitOrInput() = runBlocking {
        val receivedResponse = CompletableDeferred<ByteArray>()
        val eof = CompletableDeferred<Boolean>()
        val server = newServer { conn, _ ->
            conn.sendVersion(VNC_VERSION_38)
            conn.expectVersion(VNC_VERSION_38)
            conn.sendSecurityList(2)
            conn.expectSecurityChoice(2)
            conn.sendChallenge()
            receivedResponse.complete(conn.readExact(16))
            conn.writeBytes(rfbSecurityResult(failed = true) + rfbU32(14L) + "MOTIVO-SECRETO".toByteArray(Charsets.US_ASCII))
            eof.complete(conn.awaitEof(3_000))
        }
        val session = vncConnector(FakeVncDialer({ server.port })).open(VncDestination(VNC_MACHINE))
        val events = VncEventProbe(session, this)
        try {
            events.next<VncEvent.PasswordRequired>()
            session.pointer(3, 4, 1)
            session.key(0x41, true)
            val wrong = "wrong".toCharArray()
            session.providePassword(wrong)
            assertTrue("wrong password array was not cleared", wrong.all { it == '\u0000' })
            val closed = events.next<VncEvent.Closed>()
            assertEquals(VncCloseReason.AuthenticationFailed, closed.reason)
            events.awaitEnd()
            assertNotEquals(VNC_PASSWORD_RESPONSE.toList(), withTimeout(HANG_BOUND) { receivedResponse.await() }.toList())
            assertTrue("client sent ClientInit or input after failed authentication", withTimeout(HANG_BOUND) { eof.await() })
            session.pointer(1, 1, 1)
            session.key(0x41, true)
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun passwordEncodingTruncationPaddingAndLatin1MatchIndependentDesVectors() = runBlocking {
        val cases = listOf(
            "" to "491e890de9ace932838a49792f2213f3",
            "abc" to "9c22b4f2088c3465a1562c4b9d6edb04",
            "123456789" to "83dd2b4dbd04367f28578fdd5b142740",
            "p\u00e1ss" to "5fb02f4e6ec9fda06c41df1f35015138",
            "a\u0000b" to "3d2772a167f306f5a1c80e394b57d309",
        )
        for ((password, expectedHex) in cases) {
            val server = newServer { conn, _ ->
                conn.handshake38(width = 2, height = 1, expectedResponse = hex(expectedHex))
                conn.drainUntilEof()
            }
            val session = vncConnector(FakeVncDialer({ server.port })).open(VncDestination(VNC_MACHINE))
            val events = VncEventProbe(session, this)
            try {
                events.next<VncEvent.PasswordRequired>()
                val chars = password.toCharArray()
                session.providePassword(chars)
                assertTrue("password array was not cleared", chars.all { it == '\u0000' })
                events.next<VncEvent.Connected>()
                session.close()
                assertEquals(VncCloseReason.ClosedByOwner, events.next<VncEvent.Closed>().reason)
                events.awaitEnd()
            } finally {
                session.close()
                events.cancel()
            }
        }
    }

    @Test
    fun waitingForTheOwnerPasswordDoesNotCountAgainstTheHandshakeTimeout() = runBlocking {
        val server = newServer { conn, _ ->
            conn.handshake38(width = 2, height = 1)
            conn.drainUntilEof()
        }
        val session = vncConnector(
            FakeVncDialer({ server.port }),
            handshakeTimeout = 1.seconds,
        ).open(VncDestination(VNC_MACHINE))
        val events = VncEventProbe(session, this)
        try {
            events.next<VncEvent.PasswordRequired>()
            delay(1_500)
            session.providePassword("password".toCharArray())
            events.next<VncEvent.Connected>()
            session.close()
            assertEquals(VncCloseReason.ClosedByOwner, events.next<VncEvent.Closed>().reason)
            events.awaitEnd()
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun theDeadlineStillAppliesAfterThePasswordWithoutCountingTheOwnerWait() = runBlocking {
        val eof = CompletableDeferred<Boolean>()
        val server = newServer { conn, _ ->
            conn.sendVersion(VNC_VERSION_38)
            conn.expectVersion(VNC_VERSION_38)
            conn.sendSecurityList(2)
            conn.expectSecurityChoice(2)
            conn.sendChallenge()
            conn.expectVncResponse()
            // Stall before SecurityResult, after RFB has started and the password was sent.
            eof.complete(conn.awaitEof(5_000))
        }
        val dialer = FakeVncDialer(port = { server.port })
        val session = vncConnector(
            dialer,
            handshakeTimeout = 500.milliseconds,
        ).open(VncDestination(VNC_MACHINE))
        val events = VncEventProbe(session, this)
        try {
            events.next<VncEvent.PasswordRequired>()
            delay(700)
            session.providePassword("password".toCharArray())
            val closed = events.next<VncEvent.Closed>()
            assertTrue("Expected Unreachable but got ${closed.reason}", closed.reason is VncCloseReason.Unreachable)
            events.awaitEnd()
            assertTrue("link was not closed", dialer.links.single().isClosed)
            assertTrue("server did not see the link close", withTimeout(HANG_BOUND) { eof.await() })
        } finally {
            session.close()
            events.cancel()
        }
    }
}
