package tech.intrador.tailterm.session

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.fakessh.FakeShell
import tech.intrador.tailterm.fakessh.FakeTailscaleSshServer

/** What a drag over the terminal sends to the program, as the Machine receives it. */
class TerminalScrollTest {
    private val server = FakeTailscaleSshServer()
    private val connector = SshSessionConnector(resolver = FakeTailnet.default.resolver, dial = FakeTailnet.default.dial, port = server.port)

    @After
    fun stopServer() = server.close()

    @Test
    fun aPlainShellLeavesScrollingToTheTerminal() = scrolling {
        program("$ ")
        assertFalse(session.takesScroll)
        session.scroll(9, 0, 0)
        expectInput("")
    }

    @Test
    fun theAlternateScreenGetsOneArrowPerRow() = scrolling {
        program("\u001b[?1049h")
        assertTrue(session.takesScroll)
        session.scroll(2, 0, 0)
        session.scroll(-1, 0, 0)
        expectInput("\u001b[A\u001b[A\u001b[B")
    }

    @Test
    fun applicationCursorKeysChangeTheArrows() = scrolling {
        program("\u001b[?1h\u001b[?1047h")
        session.scroll(1, 0, 0)
        session.scroll(-1, 0, 0)
        expectInput("\u001bOA\u001bOB")
    }

    @Test
    fun aProgramCanTurnAlternateScrollOff() = scrolling {
        program("\u001b[?1049h\u001b[?1007l")
        assertFalse(session.takesScroll)
        session.scroll(3, 0, 0)
        expectInput("")
    }

    @Test
    fun leavingTheAlternateScreenReturnsScrollingToTheTerminal() = scrolling {
        program("\u001b[?1049h")
        program("\u001b[?1049l")
        assertFalse(session.takesScroll)
    }

    @Test
    fun sgrMouseReportsOneWheelNotchPerThreeRowsAtThePointedCell() = scrolling {
        program("\u001b[?1049h\u001b[?1000h\u001b[?1006h")
        session.scroll(2, 4, 9)
        session.scroll(4, 4, 9)
        session.scroll(-3, 0, 0)
        expectInput("\u001b[<64;5;10M\u001b[<64;5;10M\u001b[<65;1;1M")
    }

    @Test
    fun mouseReportingWorksOnThePrimaryScreenInTheLegacyEncoding() = scrolling {
        program("\u001b[?1002h")
        assertTrue(session.takesScroll)
        session.scroll(3, 0, 1)
        expectInput("\u001b[M`!\"")
    }

    @Test
    fun modesSetInOneSequenceOrSplitAcrossPacketsAreSeen() = scrolling {
        program("\u001b[?10")
        program("00;1006h")
        session.scroll(3, 0, 0)
        expectInput("\u001b[<64;1;1M")
    }

    @Test
    fun aDragScrollsOneRowForEachRowOfFingerTravelTowardsOlderContentWhenItGoesDown() = scrolling {
        program("\u001b[?1049h")
        // 80 by 24 cells on 800 by 480 pixels: each row is 20 pixels tall.
        val drag = ScrollDrag(session, WindowSize(columns = 80, rows = 24), widthPixels = 800, heightPixels = 480)
        drag.move(x = 0f, y = 0f, dy = 15f)
        drag.move(x = 0f, y = 0f, dy = 30f)
        drag.move(x = 0f, y = 0f, dy = -30f)
        expectInput("\u001b[A\u001b[A\u001b[B")
    }

    @Test
    fun aDragPointsTheWheelAtTheCellUnderTheFinger() = scrolling {
        program("\u001b[?1000h\u001b[?1006h")
        val drag = ScrollDrag(session, WindowSize(columns = 80, rows = 24), widthPixels = 800, heightPixels = 480)
        drag.move(x = 45f, y = 185f, dy = 60f)
        drag.move(x = 900f, y = -5f, dy = 60f)
        expectInput("\u001b[<64;5;10M\u001b[<64;80;1M")
    }

    @Test
    fun anEndedSessionLeavesScrollingToTheTerminal() = scrolling {
        program("\u001b[?1049h")
        shell.exit(0)
        events.next<SessionEvent.Closed>()
        assertFalse(session.takesScroll)
    }

    @Test
    fun theOtherMouseProtocolsAreSpokenAsAsked() = scrolling {
        program("\u001b[?1003h\u001b[?1015h")
        session.scroll(3, 0, 0)
        program("\u001b[?1005h")
        session.scroll(3, 199, 0)
        expectInput("\u001b[96;1;1M\u001b[M`\u00e8!")
    }

    @Test
    fun aSoftResetEndsMouseReporting() = scrolling {
        program("\u001b[?1000h")
        program("\u001b[!p")
        assertFalse(session.takesScroll)
    }

    @Test
    fun resettingMouseReportingReturnsToArrowsOnTheAlternateScreen() = scrolling {
        program("\u001b[?1049h\u001b[?1000h")
        program("\u001b[?1000l")
        session.scroll(1, 0, 0)
        expectInput("\u001b[A")
    }

    @Test
    fun aTerminalResetForgetsTheModes() = scrolling {
        program("\u001b[?1h\u001b[?1000h")
        program("\u001bc")
        assertFalse(session.takesScroll)
    }

    @Test
    fun aTerminalResetInsideAnUnfinishedStringForgetsTheModes() = scrolling {
        program("\u001b[?1000h")
        // Binary output can open a title and never end it; the ESC of the reset cancels it.
        program("\u001b]0;title\u001bc")
        assertFalse(session.takesScroll)
        program("\u001b[?1000h")
        program("\u001b]52;c;aGk=\u001bc")
        assertFalse(session.takesScroll)
    }

    @Test
    fun aTerminalResetAfterAKilledProgramKeepsDragsAwayFromTheShell() = scrolling {
        program("\u001b[?1049h\u001b[?1007l")
        program("\u001bc$ ")
        assertFalse(session.takesScroll)
        session.scroll(3, 0, 0)
        // The next program starts from the defaults, alternate scroll included.
        program("\u001b[?1049h")
        assertTrue(session.takesScroll)
        expectInput("")
    }

    @Test
    fun aSoftResetWithAParameterEndsMouseReporting() = scrolling {
        program("\u001b[?1000h")
        program("\u001b[0!p")
        assertFalse(session.takesScroll)
    }

    @Test
    fun aModeChangePaddedWithZerosStillCounts() = scrolling {
        program("\u001b[?1049h")
        program("\u001b[?${"0".repeat(100)}1049l")
        assertFalse(session.takesScroll)
    }

    @Test
    fun aModeChangeSeparatedByColonsStillCounts() = scrolling {
        program("\u001b[?1000:1006h")
        session.scroll(3, 0, 0)
        expectInput("\u001b[<64;1;1M")
    }

    @Test
    fun sequencesTheTerminalIgnoresAreNotModes() = scrolling {
        program("\u001b[?1000;1\$h")
        program("\u001b[??1;1000h")
        // libvterm keeps 15 parameters; the sixteenth is dropped.
        program("\u001b[?${"0;".repeat(15)}1000h")
        assertFalse(session.takesScroll)
    }

    @Test
    fun modesQuotedInAWindowTitleAreNotModes() = scrolling {
        program("\u001b]0;?1049h [?1049h\u0007")
        assertFalse(session.takesScroll)
    }

    private inner class Scrolling(val session: Session, val events: EventProbe, val shell: FakeShell) {
        private var markers = 0

        /** The program writes [output]; returns once the Session has passed it on. */
        suspend fun program(output: String) {
            val marker = "<${markers++}>"
            shell.send(output)
            // A marker after a split sequence would end it, so only whole output gets one.
            if (output.endsWith("?10")) return
            shell.send(marker)
            events.awaitOutput(marker)
        }

        fun expectInput(expected: String) {
            session.write("|end".toByteArray())
            shell.awaitInput("|end")
            assertEquals("$expected|end", shell.receivedInput().decodeToString())
        }
    }

    private fun scrolling(test: suspend Scrolling.() -> Unit) = runBlocking<Unit> {
        val session = connector.open(Machine(server.host))
        val events = EventProbe(session, this as CoroutineScope)
        try {
            events.next<SessionEvent.HostKeyReceived>()
            session.acceptHostKey()
            events.next<SessionEvent.Connected>()
            Scrolling(session, events, server.awaitShell()).test()
        } finally {
            session.close()
            events.cancel()
        }
    }
}
