package tech.intrador.tailterm.remote

import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.emptyFlow
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.remoteinput.RemoteButtons
import tech.intrador.tailterm.remoteinput.RemoteKeysyms
import tech.intrador.tailterm.remoteinput.RemoteSpecialKey
import tech.intrador.tailterm.vnc.VncCloseReason
import tech.intrador.tailterm.vnc.VncDestination
import tech.intrador.tailterm.vnc.VncEvent
import tech.intrador.tailterm.vnc.VncRouteRefusal
import tech.intrador.tailterm.vnc.VncSession

class RemoteSessionControllerTest {
    private val machine = Machine("pine", name = "pine")

    private class FakeSession(
        private val log: MutableList<String>,
        private val port: Int,
    ) : VncSession {
        var closeCount = 0
        var routeLostCount = 0
        var providedCopy: CharArray? = null
        var providedRef: CharArray? = null
        val pointers = mutableListOf<Triple<Int, Int, Int>>()
        val keys = mutableListOf<Pair<Int, Boolean>>()

        override val events: Flow<VncEvent> = emptyFlow()

        override fun providePassword(password: CharArray) {
            providedCopy = password.copyOf()
            providedRef = password
        }

        override fun pointer(x: Int, y: Int, buttons: Int) {
            pointers += Triple(x, y, buttons)
        }

        override fun key(keysym: Int, pressed: Boolean) {
            keys += keysym to pressed
        }

        override fun close() {
            closeCount++
            log += "close:$port"
        }

        override fun routeLost() {
            routeLostCount++
        }
    }

    private class FakeOpener {
        val log = mutableListOf<String>()
        val ports = mutableListOf<Int>()
        val sessions = mutableListOf<FakeSession>()
        val callbacks = mutableListOf<() -> Unit>()
        var hook: (Int, FakeSession, () -> Unit) -> Unit = { _, _, _ -> }

        fun open(destination: VncDestination, onRouteLost: () -> Unit): VncSession {
            val port = destination.port
            val session = FakeSession(log, port)
            ports += port
            sessions += session
            callbacks += onRouteLost
            log += "open:$port"
            hook(port, session, onRouteLost)
            return session
        }
    }

    private fun controller(
        opener: FakeOpener,
        onSessionOpened: MutableList<VncSession>? = null,
    ): RemoteSessionController {
        val controller = RemoteSessionController(
            machine = machine,
            open = opener::open,
            onSessionOpened = { session -> onSessionOpened?.add(session) },
        )
        controller.start()
        return controller
    }

    private fun state(controller: RemoteSessionController) = controller.state.value

    @Test
    fun startsWithAnAttemptToTheDefaultPortAndConnectingState() {
        val opener = FakeOpener()
        val controller = controller(opener)

        assertEquals(listOf(5900), opener.ports)
        assertEquals(5900, state(controller).port)
        assertEquals(RemotePhase.Connecting, state(controller).phase)
        assertNull(state(controller).frame)
    }

    @Test
    fun followsTheAttemptStatesAndKeepsOnlyTheActiveAttemptFrame() {
        val opener = FakeOpener()
        val controller = controller(opener)
        val session = opener.sessions.single()

        controller.onEvent(session, VncEvent.PasswordRequired)
        assertEquals(RemotePhase.PasswordRequired, state(controller).phase)

        controller.onEvent(session, VncEvent.Connected(1280, 720))
        assertEquals(RemotePhase.Active(1280, 720), state(controller).phase)
        assertNull(state(controller).frame)

        val pixels = intArrayOf(0xFFFF0000.toInt(), 0xFF00FF00.toInt())
        controller.onEvent(session, VncEvent.Frame(2, 1, pixels))
        val frame = state(controller).frame
        assertEquals(2, frame?.width)
        assertEquals(1, frame?.height)
        assertSame(pixels, frame?.pixels)

        controller.onEvent(session, VncEvent.Closed(VncCloseReason.Unreachable("recusado")))
        assertEquals(RemotePhase.Ended(VncCloseReason.Unreachable("recusado")), state(controller).phase)
        assertNull(state(controller).frame)
    }

    @Test
    fun eventsFromAnEarlierAttemptAreIgnoredAfterReconnect() {
        val opener = FakeOpener()
        val controller = controller(opener)
        val first = opener.sessions.single()
        controller.onEvent(first, VncEvent.Connected(10, 10))
        controller.disconnect()
        controller.onEvent(first, VncEvent.Closed(VncCloseReason.ClosedByOwner))
        assertEquals(RemotePhase.Ended(VncCloseReason.ClosedByOwner), state(controller).phase)

        controller.retry()
        val second = opener.sessions.last()
        assertEquals(2, opener.ports.size)
        assertEquals(RemotePhase.Connecting, state(controller).phase)

        controller.onEvent(first, VncEvent.PasswordRequired)
        controller.onEvent(first, VncEvent.Connected(1, 1))
        controller.onEvent(first, VncEvent.Frame(1, 1, intArrayOf(1)))
        controller.onEvent(first, VncEvent.Closed(VncCloseReason.Dropped("antiga")))

        assertEquals(RemotePhase.Connecting, state(controller).phase)
        assertNull(state(controller).frame)

        controller.onEvent(second, VncEvent.Connected(20, 30))
        controller.onEvent(first, VncEvent.Frame(1, 1, intArrayOf(2)))
        assertNull(state(controller).frame)

        val pixels = intArrayOf(7)
        controller.onEvent(second, VncEvent.Frame(1, 1, pixels))
        assertSame(pixels, state(controller).frame?.pixels)
    }

    @Test
    fun ownerDisconnectClosesTheOldSessionBeforeAnyReconnect() {
        val opener = FakeOpener()
        val controller = controller(opener)
        val first = opener.sessions.single()
        controller.onEvent(first, VncEvent.Connected(10, 10))

        controller.disconnect()
        assertEquals(1, first.closeCount)
        assertEquals(listOf(5900), opener.ports)
        controller.retry()
        assertEquals("retry before Closed must not open another attempt", listOf(5900), opener.ports)

        controller.onEvent(first, VncEvent.Closed(VncCloseReason.ClosedByOwner))
        assertEquals(RemotePhase.Ended(VncCloseReason.ClosedByOwner), state(controller).phase)
        assertEquals(listOf("open:5900", "close:5900"), opener.log)

        controller.retry()
        val second = opener.sessions.last()
        assertEquals(listOf(5900, 5900), opener.ports)
        assertEquals(listOf("open:5900", "close:5900", "open:5900"), opener.log)
        controller.onEvent(second, VncEvent.Connected(4, 5))
        assertEquals(RemotePhase.Active(4, 5), state(controller).phase)
    }

    @Test
    fun backgroundCloseWaitsForClosedAndEndsAsBackgrounded() {
        val opener = FakeOpener()
        val controller = controller(opener)
        val session = opener.sessions.single()
        controller.onEvent(session, VncEvent.Connected(10, 10))

        controller.onAppBackground()
        assertEquals(1, session.closeCount)

        controller.onEvent(session, VncEvent.Closed(VncCloseReason.Dropped("caiu")))
        assertEquals(RemotePhase.Ended(VncCloseReason.ClosedByOwner, backgrounded = true), state(controller).phase)
        assertNull(state(controller).frame)
    }

    @Test
    fun portOverrideIsValidatedAndOpensOnlyAfterTheOldAttemptClosed() {
        val opener = FakeOpener()
        val controller = controller(opener)
        val first = opener.sessions.single()
        controller.onEvent(first, VncEvent.Connected(10, 10))

        assertEquals(false, controller.applyPort("0"))
        assertEquals(false, controller.applyPort("65536"))
        assertEquals(false, controller.applyPort("abc"))
        assertEquals(listOf(5900), opener.ports)
        assertEquals(5900, state(controller).port)
        assertEquals(RemotePhase.Active(10, 10), state(controller).phase)

        assertTrue(controller.applyPort("65535"))
        assertEquals(1, first.closeCount)
        assertEquals(listOf(5900), opener.ports)
        assertEquals(65535, state(controller).port)
        assertEquals(RemotePhase.Connecting, state(controller).phase)
        assertNull(state(controller).frame)

        controller.onEvent(first, VncEvent.Connected(1, 1))
        assertEquals(RemotePhase.Connecting, state(controller).phase)
        assertEquals(listOf(5900), opener.ports)

        controller.onEvent(first, VncEvent.Closed(VncCloseReason.ClosedByOwner))
        val second = opener.sessions.last()
        assertEquals(listOf(5900, 65535), opener.ports)
        assertEquals(listOf("open:5900", "close:5900", "open:65535"), opener.log)
        controller.onEvent(second, VncEvent.Connected(2, 3))
        assertEquals(RemotePhase.Active(2, 3), state(controller).phase)
    }

    @Test
    fun closingWhileWaitingForAReplacementAttemptStopsItFromOpening() {
        val opener = FakeOpener()
        val controller = controller(opener)
        val first = opener.sessions.single()
        controller.onEvent(first, VncEvent.Connected(10, 10))
        assertTrue(controller.applyPort("5901"))
        assertEquals(1, first.closeCount)

        controller.close()
        controller.onEvent(first, VncEvent.Closed(VncCloseReason.ClosedByOwner))

        assertEquals(listOf(5900), opener.ports)
        assertTrue(opener.sessions.none { it !== first })
    }

    @Test
    fun routeLossDuringOpenIsDeliveredOnceTheSessionIsAssigned() {
        val opener = FakeOpener()
        opener.hook = { _, _, onRouteLost -> onRouteLost() }
        val opened = mutableListOf<VncSession>()
        val controller = controller(opener, opened)

        val session = opener.sessions.single()
        assertEquals(1, session.routeLostCount)
        assertEquals(listOf<VncSession>(session), opened)
        assertEquals(RemotePhase.Connecting, state(controller).phase)

        controller.onEvent(session, VncEvent.Closed(VncCloseReason.RouteLost))
        assertEquals(RemotePhase.Ended(VncCloseReason.RouteLost), state(controller).phase)
    }

    @Test
    fun routeLossCallbacksFromAnInvalidatedAttemptDoNotTouchTheNewAttempt() {
        val opener = FakeOpener()
        val controller = controller(opener)
        val first = opener.sessions.single()
        controller.onEvent(first, VncEvent.Connected(10, 10))
        val firstLost = opener.callbacks[0]

        assertTrue(controller.applyPort("5901"))
        controller.onEvent(first, VncEvent.Closed(VncCloseReason.ClosedByOwner))
        val second = opener.sessions.last()
        val secondLost = opener.callbacks[1]

        firstLost()
        assertEquals(0, first.routeLostCount)
        assertEquals(0, second.routeLostCount)

        secondLost()
        assertEquals(1, second.routeLostCount)
        assertEquals(0, first.routeLostCount)
    }

    @Test
    fun anAttemptInvalidatedWhileOpeningIsClosedAndIgnored() {
        val opener = FakeOpener()
        val opened = mutableListOf<VncSession>()
        var controller: RemoteSessionController? = null
        opener.hook = { port, _, _ ->
            if (port == 5900) controller?.applyPort("5901")
        }
        controller = RemoteSessionController(machine, opener::open) { opened += it }
        controller.start()

        val stale = opener.sessions[0]
        val current = opener.sessions[1]
        assertEquals(listOf(5900, 5901), opener.ports)
        assertEquals(listOf<VncSession>(current), opened)
        assertEquals(1, stale.closeCount)
        assertEquals(0, stale.routeLostCount)
        assertEquals(0, current.closeCount)

        controller.onEvent(stale, VncEvent.Connected(1, 1))
        assertEquals(5901, state(controller).port)
        assertEquals(RemotePhase.Connecting, state(controller).phase)

        controller.onEvent(current, VncEvent.Connected(2, 2))
        assertEquals(RemotePhase.Active(2, 2), state(controller).phase)
    }

    @Test
    fun routeLossWhileOpeningAnAttemptThatIsThenInvalidatedIsIgnored() {
        val opener = FakeOpener()
        val opened = mutableListOf<VncSession>()
        var controller: RemoteSessionController? = null
        opener.hook = { port, _, onRouteLost ->
            if (port == 5900) {
                onRouteLost()
                controller?.close()
            }
        }
        controller = RemoteSessionController(machine, opener::open) { opened += it }
        controller.start()

        val stale = opener.sessions.single()
        assertEquals(1, stale.closeCount)
        assertEquals(0, stale.routeLostCount)
        assertTrue(opened.isEmpty())
    }

    @Test
    fun passwordIsProvidedOnlyWhileWaitingAndTheArrayIsCleared() {
        val opener = FakeOpener()
        val controller = controller(opener)
        val session = opener.sessions.single()

        controller.submitPassword("cedo")
        assertNull(session.providedCopy)

        controller.onEvent(session, VncEvent.PasswordRequired)
        controller.submitPassword("segredo")

        assertArrayEquals("segredo".toCharArray(), session.providedCopy)
        assertTrue(session.providedRef!!.all { it == '\u0000' })
        assertEquals(RemotePhase.Connecting, state(controller).phase)

        controller.submitPassword("outra")
        assertArrayEquals("segredo".toCharArray(), session.providedCopy)
    }

    @Test
    fun inputIsForwardedOnlyWhileActive() {
        val opener = FakeOpener()
        val controller = controller(opener)
        val session = opener.sessions.single()

        controller.pointer(1, 2, RemoteButtons.LEFT)
        controller.key(RemoteKeysyms.ESCAPE, true)
        controller.typeText("a")
        controller.tapKey(RemoteSpecialKey.Enter)
        assertTrue(session.pointers.isEmpty())
        assertTrue(session.keys.isEmpty())

        controller.onEvent(session, VncEvent.Connected(10, 10))
        controller.pointer(3, 4, RemoteButtons.LEFT)
        controller.key(RemoteKeysyms.ESCAPE, true)
        controller.typeText("a")
        controller.tapKey(RemoteSpecialKey.Enter)

        assertEquals(listOf(Triple(3, 4, RemoteButtons.LEFT)), session.pointers)
        assertEquals(
            listOf(
                0xFF1B to true,
                0x61 to true,
                0x61 to false,
                0xFF0D to true,
                0xFF0D to false,
            ),
            session.keys,
        )

        session.pointers.clear()
        session.keys.clear()
        controller.onEvent(session, VncEvent.Closed(VncCloseReason.Dropped("fim")))
        controller.pointer(5, 6, RemoteButtons.LEFT)
        controller.key(RemoteKeysyms.ESCAPE, true)
        controller.typeText("b")
        controller.tapKey(RemoteSpecialKey.Tab)

        assertTrue(session.pointers.isEmpty())
        assertTrue(session.keys.isEmpty())
    }

    @Test
    fun visibleEnterAndBackspaceButtonsUseTheCompositionSemanticsOfTheIme() {
        val opener = FakeOpener()
        val controller = controller(opener)
        val session = opener.sessions.single()
        controller.onEvent(session, VncEvent.Connected(10, 10))

        controller.ime.setComposingText("😀a")
        controller.tapKey(RemoteSpecialKey.Backspace)
        assertTrue(session.keys.isEmpty())
        controller.tapKey(RemoteSpecialKey.Backspace)
        assertTrue(session.keys.isEmpty())
        controller.tapKey(RemoteSpecialKey.Backspace)
        assertEquals(
            listOf(RemoteKeysyms.BACKSPACE to true, RemoteKeysyms.BACKSPACE to false),
            session.keys,
        )

        session.keys.clear()
        controller.ime.setComposingText("x")
        controller.tapKey(RemoteSpecialKey.Enter)
        assertEquals(
            listOf(
                0x78 to true, 0x78 to false,
                RemoteKeysyms.RETURN to true, RemoteKeysyms.RETURN to false,
            ),
            session.keys,
        )
    }

    @Test
    fun openRefusalsMapToEndedStatesAndRetryStartsAnotherAttempt() {
        val attempts = mutableListOf<Int>()
        var failure: Throwable? = VncRouteRefusal.Unavailable()
        val log = mutableListOf<String>()
        val sessions = mutableListOf<FakeSession>()
        val controller = RemoteSessionController(
            machine = machine,
            open = { destination, _ ->
                attempts += destination.port
                failure?.let { throw it }
                FakeSession(log, destination.port).also { sessions += it }
            },
        )
        controller.start()
        assertEquals(RemotePhase.Ended(VncCloseReason.RouteUnavailable), state(controller).phase)

        failure = VncRouteRefusal.Unverified()
        controller.retry()
        assertEquals(RemotePhase.Ended(VncCloseReason.RouteUnverified), state(controller).phase)

        failure = IllegalStateException("falha")
        controller.retry()
        assertEquals(RemotePhase.Ended(VncCloseReason.Dropped(null)), state(controller).phase)

        failure = null
        controller.retry()
        assertEquals(listOf(5900, 5900, 5900, 5900), attempts)
        assertEquals(RemotePhase.Connecting, state(controller).phase)
        assertEquals(1, sessions.size)
    }

    @Test
    fun closeIsIdempotentAndLateEventsAreIgnored() {
        val opener = FakeOpener()
        val controller = controller(opener)
        val session = opener.sessions.single()
        controller.onEvent(session, VncEvent.Connected(10, 10))

        controller.close()
        controller.close()

        assertEquals(1, session.closeCount)
        controller.onEvent(session, VncEvent.Frame(1, 1, intArrayOf(1)))
        controller.onEvent(session, VncEvent.Closed(VncCloseReason.Dropped("tarde")))
        assertNull(state(controller).frame)
        assertEquals(RemotePhase.Active(10, 10), state(controller).phase)
    }
}
