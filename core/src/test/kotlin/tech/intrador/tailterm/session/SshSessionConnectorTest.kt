package tech.intrador.tailterm.session

import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.produceIn
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import tech.intrador.tailterm.HANG_BOUND
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.fakessh.AuthAttempt
import tech.intrador.tailterm.fakessh.FakeTailscaleSshServer
import tech.intrador.tailterm.fakessh.PtySize

class SshSessionConnectorTest {
    private val server = FakeTailscaleSshServer()
    private val connector = SshSessionConnector(resolver = FakeTailnet.default.resolver, dial = FakeTailnet.default.dial, port = server.port)

    @After
    fun stopServer() = server.close()

    @Test
    fun fiveLinesPasteImmediatelyWithMixedEndingsAndNoExtraLineForTrailingNewline() = runBlocking {
        val (session, events) = connected()
        try {
            val shell = server.awaitShell()
            val text = "one\r\ntwo\rthree\nfour\r\nfive\n"
            val confirmation = session.requestPaste(text) { session.write(it.toByteArray()) }
            assertEquals(null, confirmation)
            shell.awaitInput("one\rtwo\rthree\rfour\rfive\r")
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun sixLinesSendNothingUntilConfirmedAndCancellationSendsNothing() = runBlocking {
        val (session, events) = connected()
        try {
            val shell = server.awaitShell()
            val cancelled = "do not paste\na\nb\nc\nd\ne"
            val approved = "paste this\ra\r\nb\nc\rd\ne"
            val send = { text: String -> session.write(text.toByteArray()) }
            assertEquals(6, checkNotNull(session.requestPaste(cancelled, send)).lineCount)
            val pending = checkNotNull(session.requestPaste(approved, send))
            assertEquals(6, pending.lineCount)

            session.write("before|".toByteArray())
            shell.awaitInput("before|")
            assertEquals("before|", shell.receivedInput().decodeToString())

            pending.confirm()
            val typed = "paste this\ra\rb\rc\rd\re"
            shell.awaitInput(typed)
            assertEquals("before|$typed", shell.receivedInput().decodeToString())
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun pastedControlsThatCouldRunCommandsBecomeSpaces() = runBlocking {
        val (session, events) = connected()
        try {
            val shell = server.awaitShell()
            session.requestPaste("a\u001b[201~b\u0000c\u0004d\u0005e\bf\u007fg\th") { session.write(it.toByteArray()) }
            shell.awaitInput("a [201~b c d e f g\th")
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun aMachineFloodingOutputIsHeldBackUntilItIsRead() = runBlocking {
        val (session, events) = connected()
        try {
            val shell = server.awaitShell()
            val block = ByteArray(64 * 1024) { 'x'.code.toByte() }
            val blocks = 512
            val sent = CountDownLatch(1)
            val sender = Thread { repeat(blocks) { shell.send(block) }; sent.countDown() }.apply { isDaemon = true; start() }

            assertEquals("32 MiB left the Machine with nobody reading", false, sent.await(3, TimeUnit.SECONDS))

            var received = 0
            withTimeout(HANG_BOUND) {
                while (received < blocks * block.size) received += events.next<SessionEvent.Output>().bytes.size
            }
            assertEquals(blocks * block.size, received)
            sender.join()
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun ctrlCAndResizeReachAMachineWhoseOutputIsHeldBack() = runBlocking {
        val (session, events) = connected()
        try {
            val shell = server.awaitShell()
            val sent = CountDownLatch(1)
            val block = ByteArray(64 * 1024) { 'x'.code.toByte() }
            // Closing the Session at the end makes the flood fail, which is not what is tested.
            Thread {
                try {
                    repeat(512) { shell.send(block) }
                } catch (_: java.io.IOException) {
                }
                sent.countDown()
            }.apply { isDaemon = true; start() }
            assertEquals("the flood was not held back", false, sent.await(2, TimeUnit.SECONDS))

            session.write(byteArrayOf(3))
            shell.awaitInput("\u0003")
            session.resize(WindowSize(columns = 90, rows = 33))
            shell.awaitPtySize(PtySize(columns = 90, rows = 33))
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun aFloodOfClipboardWritesIsHeldBackToo() = runBlocking {
        val (session, events) = connected()
        try {
            val shell = server.awaitShell()
            val copy = "\u001b]52;c;${"eHh4".repeat(16 * 1024)}\u0007".toByteArray()
            val copies = 512
            val sent = CountDownLatch(1)
            val sender = Thread { repeat(copies) { shell.send(copy) }; sent.countDown() }.apply { isDaemon = true; start() }

            assertEquals("32 MiB left the Machine with nobody reading", false, sent.await(3, TimeUnit.SECONDS))

            repeat(copies) { events.next<SessionEvent.ClipboardCopy>() }
            sender.join()
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun aFloodOfEmptyClipboardWritesIsHeldBackToo() = runBlocking {
        val (session, events) = connected()
        try {
            val shell = server.awaitShell()
            // Nothing in them weighs but the events themselves.
            val copies = "\u001b]52;c;\u0007".repeat(8 * 1024).toByteArray()
            val sent = CountDownLatch(1)
            Thread {
                try {
                    repeat(256) { shell.send(copies) }
                } catch (_: java.io.IOException) {
                }
                sent.countDown()
            }.apply { isDaemon = true; start() }

            assertEquals("2 million events left the Machine with nobody reading", false, sent.await(5, TimeUnit.SECONDS))
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun outputAlreadyReceivedSurvivesADropWhileTheReaderIsBehind() = runBlocking {
        val session = connector.open(Machine(server.host))
        val resume = CompletableDeferred<Unit>()
        val connected = CompletableDeferred<Unit>()
        val received = java.io.ByteArrayOutputStream()
        // A screen that stops taking output for a moment, such as while the app redraws.
        val reader = launch(Dispatchers.Default) {
            session.events.collect { event ->
                when (event) {
                    is SessionEvent.HostKeyReceived -> session.acceptHostKey()
                    is SessionEvent.Connected -> connected.complete(Unit)
                    is SessionEvent.Output -> {
                        resume.await()
                        received.write(event.bytes)
                    }
                    else -> Unit
                }
            }
        }
        try {
            withTimeout(HANG_BOUND) { connected.await() }
            val shell = server.awaitShell()
            val lines = (1..200).map { "line $it\r\n" }
            for (line in lines) {
                shell.send(line)
                delay(2)
            }
            delay(500)
            shell.dropConnection()
            delay(500)
            resume.complete(Unit)

            withTimeout(HANG_BOUND) { reader.join() }
            assertEquals(lines.joinToString(""), received.toByteArray().decodeToString())
        } finally {
            session.close()
            reader.cancel()
        }
    }

    @Test
    fun whatTheMachineSaysOnStderrBeforeEndingSurvivesAStalledReader() = runBlocking {
        val (session, events) = connected()
        try {
            val shell = server.awaitShell()
            val lines = (1..100).map { "line $it;".padEnd(1024, '.') }
            for (line in lines) {
                shell.sendError(line)
                Thread.sleep(10)
            }
            shell.exit(0)
            // Longer than the wait for a stream left open.
            Thread.sleep(7_000)

            val received = StringBuilder()
            while (true) {
                val event = events.nextAny()
                if (event is SessionEvent.Closed) break
                received.append((event as SessionEvent.Output).bytes.decodeToString())
            }
            assertEquals(lines.joinToString(""), received.toString())
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun defaultSessionRequestsALoginShell() = runBlocking {
        val (session, events) = connected()
        try {
            assertEquals(null, server.awaitShell().command)
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun credentialFreeLoginReachesConnected() = runBlocking {
        val session = connector.open(Machine(server.host, "alex"))
        val events = EventProbe(session, this)

        events.next<SessionEvent.HostKeyReceived>()
        session.acceptHostKey()

        events.next<SessionEvent.Connected>()
        assertEquals(listOf(AuthAttempt("alex", "none")), server.authAttempts)
        session.close()
        events.cancel()
    }

    @Test
    fun twoMachinesExchangeOutputWhileOpenAndCloseIndependently() = runBlocking {
        FakeTailscaleSshServer().use { secondServer ->
            val (first, firstEvents) = connected()
            val second = SshSessionConnector(resolver = FakeTailnet.default.resolver, dial = FakeTailnet.default.dial, port = secondServer.port).open(Machine(secondServer.host, "alex"))
            try {
                val secondEvents = EventProbe(second, this)
                secondEvents.next<SessionEvent.HostKeyReceived>()
                second.acceptHostKey()
                secondEvents.next<SessionEvent.Connected>()
                val firstShell = server.awaitShell()
                val secondShell = secondServer.awaitShell()

                firstShell.send("primeira sessão")
                secondShell.send("segunda sessão")
                firstEvents.awaitOutput("primeira sessão")
                secondEvents.awaitOutput("segunda sessão")

                first.close()
                assertEquals(CloseReason.ClosedByOwner, firstEvents.next<SessionEvent.Closed>().reason)
                firstEvents.awaitEnd()
                second.write("ainda conectada\r".toByteArray())
                secondShell.awaitInput("ainda conectada\r")
                secondShell.send("continua aberta")
                secondEvents.awaitOutput("continua aberta")
            } finally {
                first.close()
                second.close()
            }
        }
    }

    @Test
    fun errorOutputSentJustBeforeTheMachineClosesArrivesBeforeClosed() = runBlocking {
        val executor = Executors.newSingleThreadExecutor()
        executor.asCoroutineDispatcher().use { oneThread ->
            val session = SshSessionConnector(resolver = FakeTailnet.default.resolver, dial = FakeTailnet.default.dial, port = server.port, dispatcher = oneThread).open(Machine(server.host))
            val events = EventProbe(session, this)
            events.next<SessionEvent.HostKeyReceived>()
            session.acceptHostKey()
            events.next<SessionEvent.Connected>()
            val shell = server.awaitShell()
            // The Session's thread is busy while the Machine sends its last stderr and closes,
            // so the client holds the end of stdout and unread stderr at once.
            val busy = CountDownLatch(1)
            executor.execute { busy.await() }
            // Tailscale SSH explains why it ends a Session on stderr, then closes it.
            val line = "tailscale: session terminated\r\n"
            repeat(50) { shell.sendError(line) }
            shell.exit(0)
            delay(500)
            busy.countDown()

            assertEquals(line.repeat(50), events.outputUntilClosed())
        }
    }

    @Test
    fun remoteOutputIsDelivered() = runBlocking {
        val (session, events) = connected()
        val shell = server.awaitShell()

        shell.send("olá, 世界\r\n")

        events.awaitOutput("olá, 世界\r\n")
        session.close()
        events.cancel()
    }

    @Test
    fun clipboardReadIsRemovedWithoutAnsweringTheMachine() = runBlocking {
        val (session, events) = connected()
        val shell = server.awaitShell()
        try {
            shell.send("\u001b]52;c;?\u0007after")
            assertEquals("after", events.next<SessionEvent.Output>().bytes.decodeToString())
            session.write("owner input".encodeToByteArray())
            shell.awaitInput("owner input")
            assertEquals("owner input", shell.receivedInput().decodeToString())
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun clipboardWriteWithBellDeliversDecodedTextAndPreservesOutput() = runBlocking {
        val (_, events) = connected()
        val shell = server.awaitShell()
        shell.send("before\u001b]52;c;b2zDoQ==\u0007after")
        shell.exit(0)

        events.expectExactOutput("before")
        assertEquals("olá", events.next<SessionEvent.ClipboardCopy>().text)
        events.expectExactOutput("after")
        events.next<SessionEvent.Closed>()
        events.awaitEnd()
    }

    @Test
    fun clipboardWriteSurvivesSplitPrefixPayloadAndStringTerminator() = runBlocking {
        val (session, events) = connected()
        val shell = server.awaitShell()
        try {
            shell.send("before\u001b]")
            events.expectExactOutput("before")
            shell.send("52;c;aG")
            shell.send("VsbG8=\u001b")
            shell.send("\\after")
            assertEquals("hello", events.next<SessionEvent.ClipboardCopy>().text)
            events.expectExactOutput("after")
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun malformedAndOversizedClipboardWritesLeaveSurroundingOutputIntact() = runBlocking {
        val (_, events) = connected()
        val shell = server.awaitShell()
        shell.send("before\u001b]52;c;%%%\u0007\u001b]52;c;${"AAAA".repeat(30_000)}\u001b\\after")
        shell.exit(0)

        events.expectExactOutput("beforeafter")
        events.next<SessionEvent.Closed>()
        events.awaitEnd()
    }

    @Test
    fun canAndSubCancelClipboardSequencesWithoutSwallowingOutput() = runBlocking {
        val (_, events) = connected()
        val shell = server.awaitShell()
        shell.send("before\u001b]52;c;aGk=\u0018middle\u001b]52;c;aGk=\u001aafter")
        shell.exit(0)

        // CAN and SUB still reach the terminal: libvterm runs its cancel handling for them.
        assertEquals("before\u0018middle\u001aafter", events.outputUntilClosed())
    }

    @Test
    fun zeroPaddedClipboardCommandsAreFilteredLike52() = runBlocking {
        val (session, events) = connected()
        val shell = server.awaitShell()
        try {
            shell.send("\u001b]052;c;?\u0007\u001b]00052;c;aGk=\u0007after")
            assertEquals("hi", events.next<SessionEvent.ClipboardCopy>().text)
            events.expectExactOutput("after")
            session.write("owner input".encodeToByteArray())
            shell.awaitInput("owner input")
            assertEquals("owner input", shell.receivedInput().decodeToString())
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun clipboardReadWithIgnoredCommandBytesNeverReachesTheTerminal() = runBlocking {
        val (session, events) = connected()
        val shell = server.awaitShell()
        try {
            shell.send("before\u001b\u0000]0\u007f5\u00002\u007f;c;?\u001b\u0000\\after")
            events.expectExactOutput("beforeafter")
            session.write("owner input".encodeToByteArray())
            shell.awaitInput("owner input")
            assertEquals("owner input", shell.receivedInput().decodeToString())
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun oversizedCommandNumberOnAnotherOscStillReachesTheTerminal() = runBlocking {
        val (_, events) = connected()
        val shell = server.awaitShell()
        shell.send("before\u001b]${"0".repeat(120_000)}2;title\u0007after")
        shell.exit(0)

        val output = events.outputUntilClosed()
        assertTrue(
            "Expected OSC 2 with its title between the surrounding output, got ${output.take(80)}",
            Regex("before\u001b]0*2;title\u0007after").matches(output),
        )
    }

    @Test
    fun oversizedCommandNumberOn52IsDiscardedWithoutWritingTheClipboard() = runBlocking {
        val (_, events) = connected()
        val shell = server.awaitShell()
        shell.send("before\u001b]${"0".repeat(120_000)}52;c;aGk=\u0007after")
        shell.exit(0)

        assertEquals("beforeafter", events.outputUntilClosed())
    }

    @Test
    fun longOtherOscStreamsThroughUnchanged() = runBlocking {
        val (_, events) = connected()
        val shell = server.awaitShell()
        val osc = "\u001b]1337;File=inline=1:${"QUFB".repeat(60_000)}\u0007"
        shell.send("before${osc}after")
        shell.exit(0)

        assertEquals("before${osc}after", events.outputUntilClosed())
    }

    @Test
    fun escapeAbortingAClipboardSequenceKeepsItsTerminalEffect() = runBlocking {
        val (_, events) = connected()
        val shell = server.awaitShell()
        // libvterm cancels the string (replayed as CAN), then runs the ESC and the byte after it
        // as an ordinary escape: ESC 7 saves the cursor, ESC ( B selects a charset, and ESC ]
        // inside a string is a no-op escape, so "52;c;?" after it is plain text, not a new OSC.
        shell.send(
            "A\u001b]52;c;aGk=\u001b7B" +
                "\u001b]52;c;aGk=\u001b(BC" +
                "\u001b]52;c;aGk=\u001b]52;c;?\u0007D",
        )
        shell.exit(0)

        assertEquals(
            "A\u0018\u001b7B\u0018\u001b(BC\u001852;c;?\u0007D",
            events.outputUntilClosed(),
        )
    }

    @Test
    fun escapeFollowedByAControlBeforeTheTerminatorSpoilsTheClipboardWrite() = runBlocking {
        val (_, events) = connected()
        val shell = server.awaitShell()
        // libvterm runs the CR but keeps the ESC before it in the string, so the payload is no
        // longer valid base64 and nothing may be copied.
        shell.send("before\u001b]52;c;aGk=\u001b\r\\after")
        shell.exit(0)

        assertEquals("before\rafter", events.outputUntilClosed())
    }

    @Test
    fun noTerminalWriteEndsRightAfterAControlThatFollowsAnEscapeInsideAString() = runBlocking {
        val (session, events) = connected()
        val shell = server.awaitShell()
        try {
            // Before termlib 0.5.0, libvterm underflowed the string length when a write ends in a string
            // with ESC pending and a control, NUL or DEL as its last byte. A trailing ESC, which
            // libvterm ignores there, preserves the write-boundary safeguard.
            shell.send("\u001b]0;title\u001b\r")
            assertEquals("\u001b]0;title\u001b\r\u001b", events.next<SessionEvent.Output>().bytes.decodeToString())
            shell.send("\\after")
            events.expectExactOutput("\\after")
            shell.send("\u001bPq\u001b\u0000")
            assertEquals("\u001bPq\u001b\u0000\u001b", events.next<SessionEvent.Output>().bytes.decodeToString())
            shell.send("\\end")
            events.expectExactOutput("\\end")
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun clipboardSequenceInterruptingAControlSequenceLeavesTheTerminalOutsideIt() = runBlocking {
        val (_, events) = connected()
        val shell = server.awaitShell()
        // The ESC that starts the OSC cancels the pending CSI; "m" after it is text, not SGR.
        shell.send("\u001b[1\u001b]52;c;?\u0007m")
        shell.exit(0)

        assertEquals("\u001b[1\u001b\\m", events.outputUntilClosed())
    }

    @Test
    fun clipboardSequenceSplitAcrossStdoutAndStderrIsFilteredInDeliveryOrder() = runBlocking {
        val (session, events) = connected()
        val shell = server.awaitShell()
        try {
            shell.send("before\u001b]5")
            events.expectExactOutput("before")
            shell.sendError("2;c;?\u0007after\u001b]52;c;aG")
            events.expectExactOutput("after")
            shell.send("k=\u0007end")
            assertEquals("hi", events.next<SessionEvent.ClipboardCopy>().text)
            events.expectExactOutput("end")
        } finally {
            session.close()
            events.cancel()
        }
    }

    @Test
    fun inputBytesReachTheServerInOrder() = runBlocking {
        val (session, events) = connected()
        val shell = server.awaitShell()

        session.write("ls ".toByteArray())
        session.write("-la\r".toByteArray())

        shell.awaitInput("ls -la\r")
        session.close()
        events.cancel()
    }

    @Test
    fun windowSizeChangesReachTheServer() = runBlocking {
        val (session, events) = connected()
        val shell = server.awaitShell()

        session.resize(WindowSize(columns = 120, rows = 40))
        shell.awaitPtySize(PtySize(columns = 120, rows = 40))

        session.resize(WindowSize(columns = 80, rows = 24))
        shell.awaitPtySize(PtySize(columns = 80, rows = 24))
        session.close()
        events.cancel()
    }

    @Test
    fun terminalAdvertises256ColoursAndTruecolor() = runBlocking {
        val (session, events) = connected()
        val shell = server.awaitShell()

        assertEquals("xterm-256color", shell.terminalType)
        assertEquals("truecolor", shell.environment["COLORTERM"])
        session.close()
        events.cancel()
    }

    @Test
    fun sizeKnownBeforeConnectingSetsTheInitialTerminal() = runBlocking {
        val session = connector.open(Machine(server.host, "alex"))
        val events = EventProbe(session, this)
        session.resize(WindowSize(columns = 100, rows = 50))
        events.next<SessionEvent.HostKeyReceived>()
        session.acceptHostKey()
        events.next<SessionEvent.Connected>()

        assertEquals(PtySize(columns = 100, rows = 50), server.awaitShell().ptySizes.first())
        session.close()
        events.cancel()
    }

    @Test
    fun remoteExitClosesWithItsStatus() = runBlocking {
        val (_, events) = connected()
        val shell = server.awaitShell()

        shell.send("logout\r\n")
        shell.exit(3)

        events.awaitOutput("logout\r\n")
        assertEquals(CloseReason.RemoteExit(3), events.next<SessionEvent.Closed>().reason)
        events.awaitEnd()
    }

    @Test
    fun droppedConnectionEndsTheSessionAsDropped() = runBlocking {
        val (_, events) = connected()
        val shell = server.awaitShell()

        shell.dropConnection()

        val reason = events.next<SessionEvent.Closed>().reason
        assertTrue("Expected Dropped but got $reason", reason is CloseReason.Dropped)
        events.awaitEnd()
    }

    @Test
    fun hostKeyFingerprintIsReportedBeforeAnyLoginAttempt() = runBlocking {
        val session = connector.open(Machine(server.host, "alex"))
        val events = EventProbe(session, this)

        val hostKey = events.next<SessionEvent.HostKeyReceived>().hostKey

        assertEquals(server.hostKeyFingerprint, hostKey.fingerprint)
        assertEquals("ecdsa-sha2-nistp256", hostKey.algorithm)
        assertEquals(emptyList<AuthAttempt>(), server.authAttempts)
        session.acceptHostKey()
        events.next<SessionEvent.Connected>()
        session.close()
        events.cancel()
    }

    @Test
    fun decliningTheHostKeyPreventsTheLogin() = runBlocking {
        val session = connector.open(Machine(server.host, "alex"))
        val events = EventProbe(session, this)
        events.next<SessionEvent.HostKeyReceived>()

        session.declineHostKey()

        assertEquals(CloseReason.HostKeyDeclined, events.next<SessionEvent.Closed>().reason)
        events.awaitEnd()
        assertEquals(emptyList<AuthAttempt>(), server.authAttempts)
        assertTrue(server.noShellStarted())
    }

    @Test
    fun tailnetPolicyDenialClosesWithPolicyReason() = assertBannerRefusal(
        "tailscale: tailnet policy does not permit you to SSH as user \"alex\"\n",
        CloseReason.PolicyDenied,
    )

    @Test
    fun tailnetPolicyDenialForMachineClosesWithPolicyReason() = assertBannerRefusal(
        "tailscale: tailnet policy does not permit you to SSH to this node\n",
        CloseReason.PolicyDenied,
    )

    @Test
    fun missingLoginUserClosesWithUnknownLoginUserReason() = assertBannerRefusal(
        "tailscale: failed to look up local user \"alex\" \n",
        CloseReason.UnknownLoginUser,
    )

    private fun assertBannerRefusal(banner: String, expected: CloseReason) = runBlocking {
        FakeTailscaleSshServer(refusalBanners = mapOf("alex" to banner)).use { refusing ->
            val session = SshSessionConnector(resolver = FakeTailnet.default.resolver, dial = FakeTailnet.default.dial, port = refusing.port).open(Machine(refusing.host, "alex"))
            try {
                val events = EventProbe(session, this)
                events.next<SessionEvent.HostKeyReceived>()
                session.acceptHostKey()

                assertEquals(expected, events.next<SessionEvent.Closed>().reason)
                events.awaitEnd()
                assertEquals(listOf(AuthAttempt("alex", "none")), refusing.authAttempts)
            } finally {
                session.close()
            }
        }
    }

    @Test
    fun refusedLoginTriesNoOtherAuthMethod() = runBlocking {
        FakeTailscaleSshServer(acceptedUsers = emptySet()).use { refusing ->
            val session = SshSessionConnector(resolver = FakeTailnet.default.resolver, dial = FakeTailnet.default.dial, port = refusing.port).open(Machine(refusing.host, "alex"))
            val events = EventProbe(session, this)
            events.next<SessionEvent.HostKeyReceived>()

            session.acceptHostKey()

            assertEquals(CloseReason.LoginRefused, events.next<SessionEvent.Closed>().reason)
            events.awaitEnd()
            assertEquals(listOf(AuthAttempt("alex", "none")), refusing.authAttempts)
        }
    }

    @Test
    fun closingEndsTheSessionAsClosedByOwner() = runBlocking {
        val (session, events) = connected()
        server.awaitShell()

        session.close()

        assertEquals(CloseReason.ClosedByOwner, events.next<SessionEvent.Closed>().reason)
        events.awaitEnd()
    }

    @Test
    fun failedConnectionWithoutVpnRouteClosesAsVpnOff() = runBlocking {
        val machine = Machine(server.host)
        val port = server.port
        server.close()
        val connector = SshSessionConnector(resolver = FakeTailnet.default.resolver, dial = FakeTailnet.default.dial, port = port, routeObservation = { VpnRoute.Absent })
        val events = EventProbe(connector.open(machine), this)

        assertEquals(CloseReason.VpnOff, events.next<SessionEvent.Closed>().reason)
        events.awaitEnd()
        assertEquals(CommandResult.Failed(CloseReason.VpnOff), connector.runCommand(machine, "tailscale status --json"))
    }

    @Test
    fun noNetworkReportsVpnOff() = assertClosedFor(emptyList(), CloseReason.VpnOff)

    @Test
    fun vpnWithoutATailnetRouteReportsVpnOff() = assertClosedFor(
        listOf(ObservedNetwork(vpn = true, routes = listOf(IpRoute("10.0.0.0", 8))), wifi),
        CloseReason.VpnOff,
    )

    @Test
    fun aTailnetRouteOnANetworkThatIsNotAVpnReportsVpnOff() = assertClosedFor(
        listOf(ObservedNetwork(vpn = false, routes = listOf(IpRoute("100.64.0.0", 10)))),
        CloseReason.VpnOff,
    )

    @Test
    fun aTailnetRouteOnAVpnBesideTheDefaultNetworkIsNotVpnOff() = assertClosedFor(
        listOf(wifi, ObservedNetwork(vpn = true, routes = listOf(IpRoute("100.64.0.0", 10)))),
        unreachable = true,
    )

    @Test
    fun aRouteToTheMachinesOwnAddressCountsAsATailnetRoute() = assertClosedFor(
        listOf(ObservedNetwork(vpn = true, routes = listOf(IpRoute("100.64.0.9", 32)))),
        unreachable = true,
    )

    @Test
    fun aVpnWhoseRoutesCannotBeReadIsNotVpnOff() = assertClosedFor(
        listOf(wifi, ObservedNetwork(vpn = true, routes = null)),
        unreachable = true,
    )

    private val wifi = ObservedNetwork(vpn = false, routes = listOf(IpRoute("0.0.0.0", 0), IpRoute("192.168.1.0", 24)))

    /** A failed connection to a Machine at 100.64.0.9 while the app sees [networks]. */
    private fun assertClosedFor(
        networks: List<ObservedNetwork>,
        expected: CloseReason? = null,
        unreachable: Boolean = false,
    ) = runBlocking {
        val machine = Machine(server.host, tailnetAddresses = listOf("100.64.0.9"))
        val port = server.port
        server.close()
        val connector = SshSessionConnector(resolver = FakeTailnet.default.resolver, dial = FakeTailnet.default.dial, port = port, routeObservation = { tailnetRoute(it, networks) })
        val events = EventProbe(connector.open(machine), this)

        val reason = events.next<SessionEvent.Closed>().reason
        val command = (connector.runCommand(machine, "tailscale status --json") as CommandResult.Failed).reason
        if (unreachable) {
            assertTrue("Expected Unreachable but got $reason", reason is CloseReason.Unreachable)
            assertTrue("Expected Unreachable but got $command", command is CloseReason.Unreachable)
        } else {
            assertEquals(expected, reason)
            assertEquals(expected, command)
        }
        events.awaitEnd()
    }

    @Test
    fun unreachableMachineClosesAsUnreachable() = runBlocking {
        val closedPort = java.net.ServerSocket(0).use { it.localPort }
        val session = SshSessionConnector(resolver = FakeTailnet.default.resolver, dial = FakeTailnet.default.dial, port = closedPort, routeObservation = { VpnRoute.Present }).open(Machine("127.0.0.1", "alex"))
        val events = EventProbe(session, this)

        val reason = events.next<SessionEvent.Closed>().reason

        assertTrue("Expected Unreachable but got $reason", reason is CloseReason.Unreachable)
        events.awaitEnd()
    }

    @Test
    fun commandRunsWithoutPromptOrTerminalAndReturnsAllItsOutput() = runBlocking {
        val output = "{\"Peer\": \"" + "x".repeat(200_000) + "\"}\n"
        val result = async(Dispatchers.IO) {
            connector.runCommand(Machine(server.host, "alex"), "tailscale status --json")
        }
        val exec = server.awaitShell()

        exec.send(output)
        exec.exit(0)

        assertEquals(CommandResult.Completed(exitStatus = 0, output = output), result.await())
        assertEquals("tailscale status --json", exec.command)
        assertEquals(null, exec.terminalType)
        assertEquals(listOf(AuthAttempt("alex", "none")), server.authAttempts)
    }

    @Test
    fun commandReportsANonZeroExitStatus() = runBlocking {
        val result = async(Dispatchers.IO) { connector.runCommand(Machine(server.host, "alex"), "false") }
        server.awaitShell().exit(1)

        assertEquals(CommandResult.Completed(exitStatus = 1, output = ""), result.await())
    }

    @Test
    fun commandWithRefusedLoginFailsWithoutTryingCredentials() = runBlocking {
        FakeTailscaleSshServer(acceptedUsers = emptySet()).use { refusing ->
            val result = SshSessionConnector(resolver = FakeTailnet.default.resolver, dial = FakeTailnet.default.dial, port = refusing.port)
                .runCommand(Machine(refusing.host, "alex"), "tailscale status --json")

            assertEquals(CommandResult.Failed(CloseReason.LoginRefused), result)
            assertEquals(listOf(AuthAttempt("alex", "none")), refusing.authAttempts)
            assertTrue(refusing.noShellStarted())
        }
    }

    @Test
    fun commandOnUnreachableMachineFailsAsUnreachable() = runBlocking {
        val closedPort = java.net.ServerSocket(0).use { it.localPort }
        val result = SshSessionConnector(resolver = FakeTailnet.default.resolver, dial = FakeTailnet.default.dial, port = closedPort).runCommand(Machine("127.0.0.1", "alex"), "true")

        assertTrue("Expected Unreachable but got $result", (result as? CommandResult.Failed)?.reason is CloseReason.Unreachable)
    }

    private suspend fun CoroutineScope.connected(machine: Machine = Machine(server.host)): Pair<Session, EventProbe> {
        val session = connector.open(machine)
        val events = EventProbe(session, this)
        events.next<SessionEvent.HostKeyReceived>()
        session.acceptHostKey()
        events.next<SessionEvent.Connected>()
        return session to events
    }
}

/** Reads a Session's events one at a time; [HANG_BOUND] only bounds a hang. */
internal class EventProbe(session: Session, scope: CoroutineScope) {
    private val channel = session.events.produceIn(scope)

    suspend fun nextAny(): SessionEvent = withTimeout(HANG_BOUND) { channel.receive() }

    suspend fun expectExactOutput(text: String) {
        val received = java.io.ByteArrayOutputStream()
        while (received.size() < text.encodeToByteArray().size) {
            received.write(next<SessionEvent.Output>().bytes)
        }
        assertEquals(text, received.toByteArray().decodeToString())
    }

    /** Collects Output until Closed; fails on any other event, such as a clipboard write. */
    suspend fun outputUntilClosed(): String {
        val received = java.io.ByteArrayOutputStream()
        while (true) {
            when (val event = nextAny()) {
                is SessionEvent.Output -> received.write(event.bytes)
                is SessionEvent.Closed -> break
                else -> throw AssertionError("Unexpected event $event")
            }
        }
        awaitEnd()
        return received.toByteArray().decodeToString()
    }

    suspend inline fun <reified T : SessionEvent> next(): T {
        val event = nextAny()
        assertTrue("Expected ${T::class.simpleName} but got $event", event is T)
        return event as T
    }

    /** Reads Output events until their bytes, decoded as UTF-8, contain [text]. */
    suspend fun awaitOutput(text: String) {
        val received = java.io.ByteArrayOutputStream()
        while (!String(received.toByteArray(), Charsets.UTF_8).contains(text)) {
            received.write(next<SessionEvent.Output>().bytes)
        }
    }

    /** Asserts the event stream completes with no further events. */
    suspend fun awaitEnd() {
        val extra = withTimeout(HANG_BOUND) { channel.receiveCatching().getOrNull() }
        assertEquals(null, extra)
    }

    fun cancel() = channel.cancel()
}
