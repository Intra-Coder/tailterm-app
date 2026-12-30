package tech.intrador.tailterm.remote

import android.net.Network
import java.io.InputStream
import java.io.OutputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import tech.intrador.tailterm.ObservedRouteNetwork
import tech.intrador.tailterm.TailnetRouteObserver
import tech.intrador.tailterm.remoteinput.RemotePort
import tech.intrador.tailterm.session.inTailnet
import tech.intrador.tailterm.vnc.VncDialer
import tech.intrador.tailterm.vnc.VncLink
import tech.intrador.tailterm.vnc.VncPeer
import tech.intrador.tailterm.vnc.VncRouteRefusal

private const val CONNECT_TIMEOUT_MILLIS = 15_000

/**
 * Opens the TCP link to a resolved peer only through a verified VPN route.
 *
 * Before dialling, a network with the VPN transport must have a non-default unicast route covering
 * [VncPeer.address] and at least one interface address inside the tailnet. After connecting, the
 * same network must still carry that route and the socket's local address must be one of its
 * interface addresses in the tailnet. The socket goes to the literal address, without a second
 * DNS lookup. This proves route and socket origin, never the VPN provider's identity.
 *
 * Once linked, the chosen network is watched; if its route, VPN transport or tailnet interface
 * address disappears while the link is open, [onRouteLost] is called once. [VncLink.close]
 * cancels that observation and closes the socket. Cancellation during the blocking connect closes
 * the socket immediately without waiting for the connect to return.
 */
internal class AndroidVncDialer(
    private val routes: TailnetRouteObserver,
    private val onRouteLost: () -> Unit,
) : VncDialer {
    override suspend fun open(peer: VncPeer): VncLink {
        if (!RemotePort.isValid(peer.port) || !inTailnet(peer.address)) {
            throw VncRouteRefusal.Unverified()
        }
        val before = routes.routeNetworks()
        val network = RouteEligibility.select(before, peer.address)
            ?: throw RouteEligibility.refusal(before, peer.address)
        val socket = Socket()
        try {
            socket.tcpNoDelay = true
            connectSocket(socket, InetSocketAddress(peer.address, peer.port), CONNECT_TIMEOUT_MILLIS)
            val after = routes.routeNetworks()
            val local = socket.localAddress
            if (local == null || !RouteEligibility.hasOrigin(after, network, peer.address, local)) {
                throw RouteEligibility.refusal(after, peer.address)
            }
            return VerifiedLink(socket, routes, network, peer.address, local, onRouteLost)
        } catch (failure: Throwable) {
            closeQuietly(socket)
            throw failure
        }
    }
}

/**
 * The single rule set deciding whether a visible network may carry the private route to a peer.
 * A VPN network qualifies when a non-default unicast route covers the exact peer address and the
 * interface has a tailnet link address; after connect the socket's local address must be one of
 * those tailnet link addresses on the same network.
 */
private object RouteEligibility {
    private fun covers(network: ObservedRouteNetwork, address: InetAddress): Boolean =
        network.vpn == true && network.routes?.any { it.prefixLength > 0 && address in it } == true

    private fun hasTailnetLink(network: ObservedRouteNetwork): Boolean =
        network.linkAddresses?.any(::inTailnet) == true

    fun select(snapshot: List<ObservedRouteNetwork>, address: InetAddress): Network? =
        snapshot.firstOrNull { covers(it, address) && hasTailnetLink(it) }?.network

    fun hasOrigin(
        snapshot: List<ObservedRouteNetwork>,
        network: Network,
        address: InetAddress,
        localAddress: InetAddress,
    ): Boolean {
        val current = snapshot.firstOrNull { it.network == network } ?: return false
        return covers(current, address) &&
            hasTailnetLink(current) &&
            current.linkAddresses?.contains(localAddress) == true &&
            inTailnet(localAddress)
    }

    fun refusal(snapshot: List<ObservedRouteNetwork>, address: InetAddress): VncRouteRefusal {
        val cover = snapshot.any { covers(it, address) }
        val unobservable = snapshot.any { network ->
            network.vpn == null || (network.vpn == true && network.routes == null)
        }
        return if (cover || unobservable) VncRouteRefusal.Unverified() else VncRouteRefusal.Unavailable()
    }
}

private class VerifiedLink(
    private val socket: Socket,
    private val routes: TailnetRouteObserver,
    private val network: Network,
    private val peer: InetAddress,
    private val localAddress: InetAddress,
    private val onRouteLost: () -> Unit,
) : VncLink {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val lost = AtomicBoolean(false)
    private val watcher = scope.launch {
        routes.networkChanges.collect {
            if (!RouteEligibility.hasOrigin(routes.routeNetworks(), network, peer, localAddress) &&
                lost.compareAndSet(false, true)
            ) {
                onRouteLost()
                scope.cancel()
            }
        }
    }

    override val input: InputStream get() = socket.getInputStream()
    override val output: OutputStream get() = socket.getOutputStream()

    override fun close() {
        watcher.cancel()
        scope.cancel()
        closeQuietly(socket)
    }
}
