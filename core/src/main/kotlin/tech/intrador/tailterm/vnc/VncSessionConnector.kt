package tech.intrador.tailterm.vnc

import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.session.MachineAddressResolver
import tech.intrador.tailterm.session.VpnRoute

/**
 * Opens VNC sessions over the private-route dialer.
 *
 * @param dial Android's verified private-route socket boundary.
 * @param routeObservation Whether the app currently sees a tailnet route to the Machine.
 * @param resolver Resolves the Machine's address once per attempt; only tailnet answers are dialed.
 * @param handshakeTimeout Limit for resolving, opening, RFB negotiation and authentication.
 * @param dispatcher Runs the session's network I/O.
 */
class VncSessionConnector(
    private val dial: VncDialer,
    private val routeObservation: (Machine) -> VpnRoute = { VpnRoute.Unknown },
    private val resolver: MachineAddressResolver = MachineAddressResolver.System,
    private val handshakeTimeout: Duration = 30.seconds,
    private val dispatcher: CoroutineDispatcher = Dispatchers.IO,
) : VncConnector {
    override fun open(destination: VncDestination): VncSession =
        VncSessionEngine(
            destination = destination,
            dial = dial,
            routeObservation = routeObservation,
            resolver = resolver,
            handshakeTimeout = handshakeTimeout,
            dispatcher = dispatcher,
        ).also { it.start() }
}
