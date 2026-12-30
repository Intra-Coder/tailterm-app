package tech.intrador.tailterm.vnc

import java.io.EOFException
import java.io.IOException
import java.io.InputStream
import kotlin.time.Duration
import kotlin.time.Duration.Companion.ZERO
import kotlin.time.TimeMark
import kotlin.time.TimeSource
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.session.MachineAddressResolver
import tech.intrador.tailterm.session.VpnRoute
import tech.intrador.tailterm.session.inTailnet

private const val MAX_PENDING_INPUTS = 256

private class HandshakeTimeout : Exception()

private class SessionStopped : Exception()

private class HandshakeBudget(private var left: Duration) {
    private var mark: TimeMark? = TimeSource.Monotonic.markNow()

    fun remaining(): Duration {
        val started = mark ?: return left
        val value = left - started.elapsedNow()
        return if (value < ZERO) ZERO else value
    }

    fun pause() {
        val started = mark ?: return
        val value = left - started.elapsedNow()
        left = if (value < ZERO) ZERO else value
        mark = null
    }

    fun resume() {
        if (mark == null) mark = TimeSource.Monotonic.markNow()
    }
}

private sealed interface AttemptOutcome {
    data class Final(val reason: VncCloseReason) : AttemptOutcome
    data class Retry(val reason: VncCloseReason) : AttemptOutcome
    data object Stopped : AttemptOutcome
}

private data class ServerSetup(val width: Int, val height: Int)

private class FramebufferSlot(var value: VncFramebuffer?)

private class PendingInput(
    val message: ByteArray,
    val pointerMask: Int? = null,
    val pointerTransition: Boolean = false,
)

/**
 * One VNC attempt and its authenticated session state machine. The Android dialer is the only
 * component that opens the socket; this engine reads and writes RFB only after [VncDialer.open]
 * returns a link bound to a filtered tailnet address.
 */
internal class VncSessionEngine(
    private val destination: VncDestination,
    private val dial: VncDialer,
    private val routeObservation: (Machine) -> VpnRoute,
    private val resolver: MachineAddressResolver,
    private val handshakeTimeout: Duration,
    dispatcher: CoroutineDispatcher,
) : VncSession {
    private val machine = destination.machine
    private val scope = CoroutineScope(SupervisorJob() + dispatcher)
    private val timerScope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val lock = Any()

    @Volatile
    private var finished = false
    private var connected = false
    private var awaitingPassword = false
    private var passwordProvided = false
    private var fbWidth = 0
    private var fbHeight = 0
    private var pendingKey: ByteArray? = null
    private val passwordReady = CompletableDeferred<Unit>()

    private val eventsQueue = mutableListOf<VncEvent>()
    private var eventsClosed = false
    private val eventSignal = Channel<Unit>(Channel.CONFLATED)

    private val inputQueue = mutableListOf<PendingInput>()
    private var lastPointerMask = 0
    private var pendingRequest: ByteArray? = null
    private val writerSignal = Channel<Unit>(Channel.CONFLATED)

    private var currentLink: VncLink? = null
    private var currentLinkClosed = false
    private var framebufferSlot: FramebufferSlot? = null

    override val events: Flow<VncEvent> = flow {
        while (true) {
            val event = nextEvent() ?: break
            emit(event)
        }
    }

    fun start() {
        scope.launch {
            val reason = try {
                connectAndServe()
            } catch (e: CancellationException) {
                val terminal = synchronized(lock) {
                    when {
                        finished -> null
                        connected -> VncCloseReason.Dropped(null)
                        else -> VncCloseReason.Unreachable("tentativa cancelada")
                    }
                }
                if (terminal != null) finish(terminal)
                return@launch
            } catch (_: Exception) {
                VncCloseReason.Dropped(null)
            }
            finish(reason)
        }
    }

    override fun providePassword(password: CharArray) {
        var accepted = false
        try {
            synchronized(lock) {
                if (!finished && awaitingPassword && !passwordProvided) {
                    awaitingPassword = false
                    passwordProvided = true
                    pendingKey?.fill(0)
                    pendingKey = VncAuth.keyFromPassword(password)
                    accepted = true
                }
            }
        } finally {
            password.fill('\u0000')
        }
        if (accepted) passwordReady.complete(Unit)
    }

    override fun pointer(x: Int, y: Int, buttons: Int) {
        var saturated = false
        synchronized(lock) {
            if (finished || !connected) return
            if (x < 0 || x >= fbWidth || y < 0 || y >= fbHeight) return
            saturated = offerInputLocked(RfbWire.pointerEvent(buttons and 0xff, x, y), pointer = true)
        }
        if (saturated) finish(VncCloseReason.Dropped(null))
    }

    override fun key(keysym: Int, pressed: Boolean) {
        var saturated = false
        synchronized(lock) {
            if (finished || !connected) return
            saturated = offerInputLocked(RfbWire.keyEvent(keysym, pressed), pointer = false)
        }
        if (saturated) finish(VncCloseReason.Dropped(null))
    }

    override fun close() {
        finish(VncCloseReason.ClosedByOwner)
    }

    override fun routeLost() {
        finish(VncCloseReason.RouteLost)
    }

    private suspend fun nextEvent(): VncEvent? {
        while (true) {
            var event: VncEvent? = null
            var done = false
            synchronized(lock) {
                event = if (eventsQueue.isEmpty()) null else eventsQueue.removeAt(0)
                if (event == null && eventsClosed) done = true
            }
            if (event != null) return event
            if (done) return null
            eventSignal.receive()
        }
    }

    private fun enqueueEventLocked(event: VncEvent) {
        eventsQueue.add(event)
        eventSignal.trySend(Unit)
    }

    private fun advertisePasswordRequired(): Boolean = synchronized(lock) {
        if (finished || eventsClosed) return@synchronized false
        awaitingPassword = true
        passwordProvided = false
        enqueueEventLocked(VncEvent.PasswordRequired)
        true
    }

    private fun markConnected(width: Int, height: Int, slot: FramebufferSlot): Boolean = synchronized(lock) {
        if (finished || eventsClosed) return@synchronized false
        connected = true
        fbWidth = width
        fbHeight = height
        framebufferSlot = slot
        enqueueEventLocked(VncEvent.Connected(width, height))
        true
    }

    private fun enqueueFrame(framebuffer: VncFramebuffer): Boolean = synchronized(lock) {
        if (finished || eventsClosed) return@synchronized false
        val lastIndex = eventsQueue.lastIndex
        val last = if (lastIndex >= 0) eventsQueue[lastIndex] else null
        val pixelCount = framebuffer.width * framebuffer.height
        if (last is VncEvent.Frame && last.pixels.size == pixelCount) {
            framebuffer.copyInto(last.pixels)
            return@synchronized true
        }
        if (last is VncEvent.Frame) eventsQueue.removeAt(lastIndex)
        val pixels = IntArray(pixelCount)
        framebuffer.copyInto(pixels)
        eventsQueue.add(VncEvent.Frame(framebuffer.width, framebuffer.height, pixels))
        eventSignal.trySend(Unit)
        true
    }

    private fun enqueueRequest(message: ByteArray) {
        synchronized(lock) {
            if (finished || !connected) return
            pendingRequest = message
            writerSignal.trySend(Unit)
        }
    }

    /** Returns true when an essential event found a full queue with no disposable movement. */
    private fun offerInputLocked(message: ByteArray, pointer: Boolean): Boolean {
        if (finished || !connected) return false
        if (!pointer) {
            if (!enqueueEssentialLocked(PendingInput(message))) return true
            writerSignal.trySend(Unit)
            return false
        }
        val mask = message[1].toInt() and 0xff
        val last = inputQueue.lastOrNull()
        if (last?.pointerMask == mask && !last.pointerTransition) {
            inputQueue[inputQueue.lastIndex] = PendingInput(message, mask, pointerTransition = false)
            writerSignal.trySend(Unit)
            return false
        }
        val transition = mask != lastPointerMask
        if (!transition) {
            if (inputQueue.size >= MAX_PENDING_INPUTS) return false
            inputQueue.add(PendingInput(message, mask, pointerTransition = false))
            writerSignal.trySend(Unit)
            return false
        }
        if (!enqueueEssentialLocked(PendingInput(message, mask, pointerTransition = true))) return true
        lastPointerMask = mask
        writerSignal.trySend(Unit)
        return false
    }

    private fun enqueueEssentialLocked(input: PendingInput): Boolean {
        if (inputQueue.size >= MAX_PENDING_INPUTS) {
            val disposable = inputQueue.indexOfFirst { it.pointerMask != null && !it.pointerTransition }
            if (disposable < 0) return false
            inputQueue.removeAt(disposable)
        }
        inputQueue.add(input)
        return true
    }

    private fun isFinished(): Boolean = finished

    private fun finish(reason: VncCloseReason) {
        val claimed = synchronized(lock) {
            if (finished) return@synchronized false
            finished = true
            connected = false
            awaitingPassword = false
            pendingKey?.fill(0)
            pendingKey = null
            inputQueue.clear()
            pendingRequest = null
            framebufferSlot?.value = null
            framebufferSlot = null
            if (reason == VncCloseReason.ClosedByOwner || reason == VncCloseReason.RouteLost) {
                eventsQueue.removeAll { it is VncEvent.Frame }
            }
            if (!eventsClosed) {
                eventsQueue.add(VncEvent.Closed(reason))
                eventsClosed = true
                eventSignal.trySend(Unit)
            }
            true
        }
        if (!claimed) return
        closeCurrentLink()
        timerScope.cancel()
        scope.cancel()
    }

    private fun attachLink(link: VncLink): Boolean {
        var close = false
        synchronized(lock) {
            if (finished) {
                close = true
            } else {
                currentLink = link
                currentLinkClosed = false
            }
        }
        if (close) {
            closeQuietly(link)
            return false
        }
        return true
    }

    private fun closeCurrentLink() {
        val link = synchronized(lock) {
            val current = currentLink
            if (current == null || currentLinkClosed) return@synchronized null
            currentLinkClosed = true
            currentLink = null
            current
        }
        if (link != null) closeQuietly(link)
    }

    private fun closeQuietly(link: VncLink) {
        try {
            link.close()
        } catch (_: Exception) {
            // Best-effort socket cleanup.
        }
    }

    private suspend fun connectAndServe(): VncCloseReason {
        if (isFinished()) return VncCloseReason.ClosedByOwner
        val route = try {
            routeObservation(machine)
        } catch (e: CancellationException) {
            if (!isFinished()) finish(VncCloseReason.Unreachable("tentativa cancelada"))
            throw e
        } catch (_: Exception) {
            VpnRoute.Unknown
        }
        when (route) {
            VpnRoute.Absent -> return VncCloseReason.RouteUnavailable
            VpnRoute.Unknown -> return VncCloseReason.RouteUnverified
            VpnRoute.Present -> Unit
        }
        if (isFinished()) return VncCloseReason.ClosedByOwner

        val budget = HandshakeBudget(handshakeTimeout)
        val resolved = try {
            val remaining = budget.remaining()
            if (remaining <= ZERO) return VncCloseReason.Unreachable("tempo esgotado")
            withTimeoutOrNull(remaining) { resolver.resolve(machine.address) }
                ?: return VncCloseReason.Unreachable("tempo esgotado")
        } catch (e: CancellationException) {
            if (!isFinished()) finish(VncCloseReason.Unreachable("tentativa cancelada"))
            throw e
        } catch (_: Exception) {
            emptyList()
        }
        if (isFinished()) return VncCloseReason.ClosedByOwner

        val candidates = resolved.filter(::inTailnet).distinct()
        if (candidates.isEmpty()) {
            return if (resolved.isEmpty()) {
                VncCloseReason.Unreachable("endereço não resolveu")
            } else {
                VncCloseReason.OutsideTailnet
            }
        }

        var lastReason: VncCloseReason = VncCloseReason.Unreachable(null)
        for (address in candidates) {
            if (isFinished()) return VncCloseReason.ClosedByOwner
            if (budget.remaining() <= ZERO) return VncCloseReason.Unreachable("tempo esgotado")
            when (val outcome = attemptAddress(VncPeer(address, destination.port), budget)) {
                is AttemptOutcome.Final -> return outcome.reason
                is AttemptOutcome.Retry -> lastReason = outcome.reason
                AttemptOutcome.Stopped -> return VncCloseReason.ClosedByOwner
            }
        }
        return lastReason
    }

    private suspend fun attemptAddress(peer: VncPeer, budget: HandshakeBudget): AttemptOutcome {
        if (budget.remaining() <= ZERO) return AttemptOutcome.Retry(VncCloseReason.Unreachable("tempo esgotado"))
        val link = try {
            withTimeoutOrNull(budget.remaining()) { dial.open(peer) }
                ?: return AttemptOutcome.Retry(VncCloseReason.Unreachable("tempo esgotado"))
        } catch (e: CancellationException) {
            if (!isFinished()) finish(VncCloseReason.Unreachable("tentativa cancelada"))
            throw e
        } catch (_: VncRouteRefusal.Unavailable) {
            return AttemptOutcome.Retry(VncCloseReason.RouteUnavailable)
        } catch (_: VncRouteRefusal.Unverified) {
            return AttemptOutcome.Retry(VncCloseReason.RouteUnverified)
        } catch (_: Exception) {
            return AttemptOutcome.Retry(VncCloseReason.Unreachable("falha ao conectar"))
        }
        if (budget.remaining() <= ZERO) {
            closeQuietly(link)
            return AttemptOutcome.Retry(VncCloseReason.Unreachable("tempo esgotado"))
        }
        if (!attachLink(link)) return AttemptOutcome.Stopped

        var rfbStarted = false
        try {
            val setup = try {
                handshake(link, budget) { rfbStarted = true }
            } catch (e: CancellationException) {
                if (!isFinished()) {
                    finish(
                        if (rfbStarted) {
                            VncCloseReason.Dropped(null)
                        } else {
                            VncCloseReason.Unreachable("tentativa cancelada")
                        },
                    )
                }
                throw e
            } catch (e: SessionStopped) {
                return AttemptOutcome.Stopped
            } catch (e: VncClosedReasonException) {
                return AttemptOutcome.Final(e.reason)
            } catch (_: HandshakeTimeout) {
                return if (rfbStarted) {
                    AttemptOutcome.Final(VncCloseReason.Unreachable("tempo esgotado"))
                } else {
                    AttemptOutcome.Retry(VncCloseReason.Unreachable("tempo esgotado"))
                }
            } catch (e: RfbProtocolException) {
                return AttemptOutcome.Final(VncCloseReason.ProtocolError(e.detail))
            } catch (_: EOFException) {
                return if (rfbStarted) {
                    AttemptOutcome.Final(VncCloseReason.Dropped("conexão encerrada"))
                } else {
                    AttemptOutcome.Retry(VncCloseReason.Unreachable("conexão encerrada"))
                }
            } catch (_: IOException) {
                return if (rfbStarted) {
                    AttemptOutcome.Final(VncCloseReason.Dropped(null))
                } else {
                    AttemptOutcome.Retry(VncCloseReason.Unreachable("falha de conexão"))
                }
            } catch (_: Exception) {
                return if (rfbStarted) {
                    AttemptOutcome.Final(VncCloseReason.Dropped(null))
                } else {
                    AttemptOutcome.Retry(VncCloseReason.Unreachable("falha de conexão"))
                }
            }
            if (isFinished()) return AttemptOutcome.Stopped
            val slot = FramebufferSlot(VncFramebuffer(setup.width, setup.height))
            if (!markConnected(setup.width, setup.height, slot)) return AttemptOutcome.Stopped
            startWriter(link)
            return AttemptOutcome.Final(serve(link, slot))
        } finally {
            closeCurrentLink()
        }
    }

    private suspend fun <T> withLinkDeadline(budget: HandshakeBudget, block: suspend () -> T): T {
        val remaining = budget.remaining()
        if (remaining <= ZERO) throw HandshakeTimeout()
        val timedOut = java.util.concurrent.atomic.AtomicBoolean(false)
        val timer = timerScope.launch {
            try {
                delay(remaining)
            } catch (_: CancellationException) {
                return@launch
            }
            if (timedOut.compareAndSet(false, true)) closeCurrentLink()
        }
        val result = try {
            block()
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            if (timedOut.get()) throw HandshakeTimeout()
            throw e
        } finally {
            timer.cancel()
        }
        if (timedOut.get() || budget.remaining() <= ZERO) throw HandshakeTimeout()
        return result
    }

    private suspend fun handshake(
        link: VncLink,
        budget: HandshakeBudget,
        onStarted: () -> Unit,
    ): ServerSetup {
        val input = link.input
        val output = link.output
        var negotiation: RfbVersionNegotiation? = null
        withLinkDeadline(budget) {
            val first = input.read()
            if (first < 0) throw EOFException("EOF before ProtocolVersion")
            onStarted()
            val rest = ByteArray(RFB_PROTOCOL_VERSION_LENGTH - 1)
            RfbWire.readExact(input, rest)
            val version = ByteArray(RFB_PROTOCOL_VERSION_LENGTH)
            version[0] = first.toByte()
            System.arraycopy(rest, 0, version, 1, rest.size)
            val parsed = RfbWire.negotiateVersion(version)
            negotiation = parsed
            output.write(parsed.reply.toByteArray(Charsets.US_ASCII))
            output.flush()
        }
        val negotiated = checkNotNull(negotiation)
        val challenge = withLinkDeadline(budget) {
            negotiateSecurity(input, output, negotiated.style)
        }
        var key: ByteArray? = null
        var response: ByteArray? = null
        try {
            budget.pause()
            if (!advertisePasswordRequired()) throw SessionStopped()
            passwordReady.await()
            budget.resume()
            val loadedKey = synchronized(lock) {
                val value = pendingKey
                pendingKey = null
                value
            } ?: throw SessionStopped()
            key = loadedKey
            val encrypted = VncAuth.encryptChallenge(challenge, loadedKey)
            response = encrypted
            loadedKey.fill(0)
            challenge.fill(0)
            return withLinkDeadline(budget) {
                output.write(encrypted)
                output.flush()
                val status = RfbWire.readU32(input)
                if (status != 0L) throw VncClosedReasonException(VncCloseReason.AuthenticationFailed)
                output.write(RfbWire.clientInit())
                output.flush()
                val setup = readServerInit(input)
                output.write(RfbWire.setPixelFormat())
                output.write(RfbWire.setEncodings(intArrayOf(0, 1)))
                output.write(
                    RfbWire.framebufferUpdateRequest(
                        incremental = false,
                        x = 0,
                        y = 0,
                        width = setup.width,
                        height = setup.height,
                    ),
                )
                output.flush()
                setup
            }
        } finally {
            key?.fill(0)
            challenge.fill(0)
            response?.fill(0)
        }
    }

    private fun negotiateSecurity(
        input: InputStream,
        output: java.io.OutputStream,
        style: RfbSecurityStyle,
    ): ByteArray {
        when (style) {
            RfbSecurityStyle.V33 -> {
                val type = RfbWire.readU32(input)
                when (type) {
                    2L -> Unit
                    1L -> throw VncClosedReasonException(VncCloseReason.UnauthenticatedRefused)
                    else -> throw VncClosedReasonException(VncCloseReason.UnsupportedAuthentication)
                }
            }
            RfbSecurityStyle.V37, RfbSecurityStyle.V38 -> {
                val count = RfbWire.readU8(input)
                if (count == 0) throw VncClosedReasonException(VncCloseReason.UnsupportedAuthentication)
                val types = ByteArray(count)
                RfbWire.readExact(input, types)
                var hasVncAuthentication = false
                var onlyNone = true
                for (byte in types) {
                    val type = byte.toInt() and 0xff
                    if (type == 2) hasVncAuthentication = true
                    if (type != 1) onlyNone = false
                }
                when {
                    hasVncAuthentication -> {
                        output.write(RfbWire.securityChoice(2))
                        output.flush()
                    }
                    onlyNone -> throw VncClosedReasonException(VncCloseReason.UnauthenticatedRefused)
                    else -> throw VncClosedReasonException(VncCloseReason.UnsupportedAuthentication)
                }
            }
        }
        val challenge = ByteArray(16)
        RfbWire.readExact(input, challenge)
        return challenge
    }

    private fun readServerInit(input: InputStream): ServerSetup {
        val width = RfbWire.readU16(input)
        val height = RfbWire.readU16(input)
        val pixelFormat = ByteArray(16)
        RfbWire.readExact(input, pixelFormat)
        val nameLength = RfbWire.readU32(input)
        if (width !in 1..RFB_MAX_FRAMEBUFFER_SIDE ||
            height !in 1..RFB_MAX_FRAMEBUFFER_SIDE ||
            width.toLong() * height.toLong() > RFB_MAX_FRAMEBUFFER_PIXELS
        ) {
            throw RfbProtocolException("dimensões do framebuffer fora dos limites")
        }
        if (!RfbWire.isValidServerPixelFormat(pixelFormat)) {
            throw RfbProtocolException("formato de pixel do servidor inválido")
        }
        if (nameLength > RFB_MAX_NAME_LENGTH) {
            throw RfbProtocolException("nome do servidor acima do limite")
        }
        RfbWire.discardExact(input, nameLength)
        return ServerSetup(width, height)
    }

    private fun startWriter(link: VncLink) {
        val start = synchronized(lock) { !finished }
        if (!start) return
        scope.launch {
            val output = link.output
            try {
                while (true) {
                    val next = synchronized(lock) {
                        if (finished) {
                            null
                        } else {
                            val request = pendingRequest
                            if (request != null) {
                                pendingRequest = null
                                request
                            } else if (inputQueue.isNotEmpty()) {
                                inputQueue.removeAt(0).message
                            } else {
                                null
                            }
                        }
                    }
                    if (next != null) {
                        if (isFinished()) break
                        output.write(next)
                        output.flush()
                        continue
                    }
                    if (isFinished()) break
                    writerSignal.receive()
                }
            } catch (e: CancellationException) {
                if (!isFinished()) closeCurrentLink()
                throw e
            } catch (_: Exception) {
                // The reader owns the terminal reason; closing the link unblocks it.
                closeCurrentLink()
            }
        }
    }

    private fun serve(link: VncLink, slot: FramebufferSlot): VncCloseReason {
        val input = link.input
        return try {
            while (!isFinished()) {
                val type = input.read()
                if (type < 0) {
                    return if (isFinished()) {
                        VncCloseReason.ClosedByOwner
                    } else {
                        VncCloseReason.Dropped("conexão encerrada")
                    }
                }
                when (type) {
                    RFB_SERVER_FRAMEBUFFER_UPDATE -> {
                        val framebuffer = slot.value ?: break
                        handleFramebufferUpdate(input, framebuffer)
                    }
                    RFB_SERVER_BELL -> Unit
                    RFB_SERVER_SERVER_CUT_TEXT -> handleServerCutText(input)
                    else -> throw RfbProtocolException("tipo de mensagem do servidor inesperado")
                }
            }
            VncCloseReason.ClosedByOwner
        } catch (e: CancellationException) {
            if (!isFinished()) finish(VncCloseReason.Dropped(null))
            throw e
        } catch (e: VncClosedReasonException) {
            e.reason
        } catch (e: RfbProtocolException) {
            VncCloseReason.ProtocolError(e.detail)
        } catch (_: EOFException) {
            VncCloseReason.Dropped("conexão encerrada")
        } catch (_: IOException) {
            VncCloseReason.Dropped(null)
        } catch (_: Exception) {
            VncCloseReason.Dropped(null)
        }
    }

    private fun handleFramebufferUpdate(input: InputStream, framebuffer: VncFramebuffer) {
        RfbWire.readU8(input) // padding
        val rectangleCount = RfbWire.readU16(input)
        var remainingPixels = framebuffer.updatePixelBudget
        repeat(rectangleCount) {
            val x = RfbWire.readU16(input)
            val y = RfbWire.readU16(input)
            val width = RfbWire.readU16(input)
            val height = RfbWire.readU16(input)
            val encoding = RfbWire.readS32(input)
            if (encoding != 0 && encoding != 1) {
                throw VncClosedReasonException(VncCloseReason.UnsupportedEncoding(encoding))
            }
            if (!framebuffer.isValidRect(x, y, width, height)) {
                throw RfbProtocolException("retângulo fora do framebuffer")
            }
            val area = width.toLong() * height.toLong()
            if (area > remainingPixels) {
                throw RfbProtocolException("orçamento de pixels do quadro excedido")
            }
            remainingPixels -= area
            when (encoding) {
                0 -> framebuffer.applyRaw(input, x, y, width, height)
                1 -> {
                    val srcX = RfbWire.readU16(input)
                    val srcY = RfbWire.readU16(input)
                    if (!framebuffer.isValidRect(srcX, srcY, width, height)) {
                        throw RfbProtocolException("retângulo de origem fora do framebuffer")
                    }
                    framebuffer.applyCopyRect(x, y, width, height, srcX, srcY)
                }
            }
        }
        if (enqueueFrame(framebuffer)) {
            enqueueRequest(
                RfbWire.framebufferUpdateRequest(
                    incremental = true,
                    x = 0,
                    y = 0,
                    width = framebuffer.width,
                    height = framebuffer.height,
                ),
            )
        }
    }

    private fun handleServerCutText(input: InputStream) {
        RfbWire.discardExact(input, 3)
        val length = RfbWire.readU32(input)
        if (length > RFB_MAX_CUT_TEXT_LENGTH) {
            throw RfbProtocolException("texto da área de transferência acima do limite")
        }
        RfbWire.discardExact(input, length)
    }
}
