package tech.intrador.tailterm.vnc

import java.io.Closeable
import java.io.InputStream
import java.io.OutputStream
import java.net.InetAddress
import kotlinx.coroutines.flow.Flow
import tech.intrador.tailterm.Machine

/** The Machine and port the owner asked to open; [port] is a valid TCP port. */
data class VncDestination(
    val machine: Machine,
    val port: Int = DEFAULT_PORT,
) {
    init {
        require(port in 1..65535) { "porta VNC fora de 1..65535" }
    }

    companion object {
        const val DEFAULT_PORT: Int = 5900
    }
}

/** Opens VNC sessions. */
fun interface VncConnector {
    /** Starts the attempt immediately; events begin with the connection state. */
    fun open(destination: VncDestination): VncSession
}

/**
 * One VNC session. There is one event collector per session; [events] always ends with a single
 * [VncEvent.Closed] and emits nothing after it.
 */
interface VncSession {
    val events: Flow<VncEvent>

    /** Accepts the VNC password only while waiting in [VncEvent.PasswordRequired]; always clears [password]. */
    fun providePassword(password: CharArray)

    /** Sends a pointer position; ignored outside [VncEvent.Connected] or out of bounds. */
    fun pointer(x: Int, y: Int, buttons: Int)

    /** Sends an X11 keysym; ignored outside [VncEvent.Connected]. */
    fun key(keysym: Int, pressed: Boolean)

    /** Ends the session from this side; idempotent. */
    fun close()

    /** Ends the session because its verified private route went away; idempotent. */
    fun routeLost()
}

/** Everything a VNC session reports, in the order it happens. */
sealed interface VncEvent {
    /** The server chose VNC Authentication; the session waits for [VncSession.providePassword]. */
    data object PasswordRequired : VncEvent

    /** Authenticated and initialised; frames arrive only after this event. */
    data class Connected(val width: Int, val height: Int) : VncEvent

    /**
     * A complete framebuffer snapshot in ARGB_8888 (`0xFFRRGGBB`). The collector owns [pixels];
     * the session never changes it after emitting it.
     */
    class Frame(val width: Int, val height: Int, val pixels: IntArray) : VncEvent

    /** The last event; nothing is emitted after it. */
    data class Closed(val reason: VncCloseReason) : VncEvent
}

/** Why a VNC session ended. */
sealed interface VncCloseReason {
    data object ClosedByOwner : VncCloseReason

    /** No private route to the destination. */
    data object RouteUnavailable : VncCloseReason

    /** The private route could not be confirmed for the socket. */
    data object RouteUnverified : VncCloseReason

    /** The private route went away during the attempt or the session. */
    data object RouteLost : VncCloseReason

    /** The Machine's name resolved only to addresses outside the tailnet. */
    data object OutsideTailnet : VncCloseReason

    /** The Machine could not be reached or its handshake did not finish in time. */
    data class Unreachable(val detail: String? = null) : VncCloseReason

    /** The connection ended after RFB began. */
    data class Dropped(val detail: String? = null) : VncCloseReason

    data object UnsupportedVersion : VncCloseReason

    data object UnauthenticatedRefused : VncCloseReason

    data object UnsupportedAuthentication : VncCloseReason

    data object AuthenticationFailed : VncCloseReason

    data class UnsupportedEncoding(val encoding: Int) : VncCloseReason

    data class ProtocolError(val detail: String? = null) : VncCloseReason
}

/** A resolved tailnet address of a Machine, already checked by the address policy. */
data class VncPeer(val address: InetAddress, val port: Int)

/** A route refusal raised by the dialer before any RFB byte leaves the client. */
sealed class VncRouteRefusal(message: String) : Exception(message) {
    class Unavailable : VncRouteRefusal("rota privada ausente")
    class Unverified : VncRouteRefusal("rota privada não confirmada")
}

/** A TCP stream already opened over a verified route and bound to the exact [VncPeer]. */
interface VncLink : Closeable {
    val input: InputStream
    val output: OutputStream
    override fun close()
}

/**
 * Android's private-route boundary: verifies the route for [open]'s peer, connects the socket to
 * the literal address and confirms the socket's local address before returning the link.
 */
fun interface VncDialer {
    suspend fun open(peer: VncPeer): VncLink
}
