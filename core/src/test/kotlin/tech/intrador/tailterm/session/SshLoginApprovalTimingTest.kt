package tech.intrador.tailterm.session

import kotlin.coroutines.CoroutineContext
import kotlin.coroutines.resume
import kotlinx.coroutines.CancellableContinuation
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Delay
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.InternalCoroutinesApi
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.onEach
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.connectbot.sshlib.transport.Transport
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import tech.intrador.tailterm.HANG_BOUND
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.fakessh.FakeTailscaleSshServer
import tech.intrador.tailterm.fakessh.HeldLogin

class SshLoginApprovalTimingTest {
    @Test
    fun denialSkipsLaterApprovalEvenWhenSshDisconnectForwardingIsHeld() = withHeldSession { login, events, timer, close ->
        login.sendBanner(LATER_BANNER)
        val expire = timer.awaitDeadline()
        // A Reject sends its banner first, then closes TCP. Hold sshlib's close processing
        // so the timer runs before it forwards the disconnect to the Session.
        login.drop()
        close.awaitStarted()
        expire()
        close.release()

        assertEquals(CloseReason.ApprovalDenied, events.next<SessionEvent.Closed>().reason)
        events.awaitEnd()
    }

    @Test
    fun aBareDropTriggeredByTheSecondApprovalIsDropped() = withHeldSession(
        onLaterApproval = { login, close ->
            login.drop()
            runBlocking { close.awaitStarted() }
        },
    ) { login, events, timer, close ->
        login.sendBanner(LATER_BANNER)
        timer.awaitDeadline()()
        assertEquals(SessionEvent.ApprovalRequired(LATER_URL), events.next<SessionEvent.ApprovalRequired>())
        close.release()

        val reason = events.next<SessionEvent.Closed>().reason
        assertTrue("Expected a dropped Session but got $reason", reason is CloseReason.Dropped)
        events.awaitEnd()
    }

    @Test
    fun theSameBannerOnAStillHeldLoginReportsAnotherApproval() = withHeldSession { login, events, timer, _ ->
        login.sendBanner(LATER_BANNER)
        timer.awaitDeadline()()
        assertEquals(SessionEvent.ApprovalRequired(LATER_URL), events.next<SessionEvent.ApprovalRequired>())

        login.grant()
        events.next<SessionEvent.Connected>()
    }

    private fun withHeldSession(
        onLaterApproval: (HeldLogin, CloseGate) -> Unit = { _, _ -> },
        test: suspend (HeldLogin, EventProbe, ApprovalTimerDispatcher, CloseGate) -> Unit,
    ) = runBlocking {
        FakeTailscaleSshServer(checkModeBanners = mapOf("macuser" to "Approve at $FIRST_URL")).use { server ->
            val dispatcher = ApprovalTimerDispatcher()
            val close = CloseGate()
            val session = SshSessionConnector(
                resolver = FakeTailnet.default.resolver, dial = close.dial, port = server.port, dispatcher = dispatcher,
            ).open(Machine(server.host, "macuser"))
            lateinit var login: HeldLogin
            val observed = object : Session by session {
                override val events = session.events.onEach {
                    if (it == SessionEvent.ApprovalRequired(LATER_URL)) {
                        onLaterApproval(login, close)
                    }
                }
            }
            // Deliver the event inline so the fake Machine can close before the publisher resumes.
            val events = EventProbe(observed, CoroutineScope(coroutineContext + Dispatchers.Unconfined))
            try {
                events.next<SessionEvent.HostKeyReceived>()
                session.acceptHostKey()
                assertEquals(SessionEvent.ApprovalRequired(FIRST_URL), events.next<SessionEvent.ApprovalRequired>())
                login = server.awaitHeldLogin(HANG_BOUND)
                test(login, events, dispatcher, close)
            } finally {
                close.release()
                session.close()
            }
        }
    }

    private class CloseGate {
        private val started = CompletableDeferred<Unit>()
        private val finish = CompletableDeferred<Unit>()
        val dial = Dial { address, port ->
            val connected = FakeTailnet.default.dial.connect(address, port)
            object : Transport by connected {
                override suspend fun close() {
                    started.complete(Unit)
                    finish.await()
                    connected.close()
                }
            }
        }

        suspend fun awaitStarted() = withTimeout(HANG_BOUND) { started.await() }

        fun release() {
            finish.complete(Unit)
        }
    }

    /** Runs Session work normally and lets the test finish the delayed publication before teardown. */
    @OptIn(InternalCoroutinesApi::class)
    private class ApprovalTimerDispatcher : CoroutineDispatcher(), Delay {
        private val delayed = Channel<CancellableContinuation<Unit>>(Channel.UNLIMITED)
        private val expired = ThreadLocal<Boolean>()

        override fun dispatch(context: CoroutineContext, block: Runnable) {
            if (expired.get() == true) block.run() else Dispatchers.IO.dispatch(context, block)
        }

        override fun scheduleResumeAfterDelay(timeMillis: Long, continuation: CancellableContinuation<Unit>) {
            check(delayed.trySend(continuation).isSuccess)
        }

        suspend fun awaitDeadline(): () -> Unit {
            val continuation = withTimeout(HANG_BOUND) { delayed.receive() }
            return {
                expired.set(true)
                try {
                    continuation.resume(Unit)
                } finally {
                    expired.remove()
                }
            }
        }
    }

    private companion object {
        const val FIRST_URL = "https://login.tailscale.com/a/first"
        const val LATER_URL = "https://login.tailscale.com/a/later"
        const val LATER_BANNER = "For more about this access request, see $LATER_URL"
    }
}
