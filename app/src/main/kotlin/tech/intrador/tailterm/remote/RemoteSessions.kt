package tech.intrador.tailterm.remote

import tech.intrador.tailterm.TailnetRouteObserver
import tech.intrador.tailterm.session.MachineAddressResolver
import tech.intrador.tailterm.vnc.VncConnector
import tech.intrador.tailterm.vnc.VncDestination
import tech.intrador.tailterm.vnc.VncSession
import tech.intrador.tailterm.vnc.VncSessionConnector

/** Opens one remote attempt with the route-loss callback belonging to that attempt. */
internal fun interface RemoteSessionOpener {
    fun open(destination: VncDestination, onRouteLost: () -> Unit): VncSession
}

/**
 * The Android side of the accepted VNC contract: the connector's dialer verifies the VPN route
 * and socket origin for the exact resolved peer before the core may start RFB.
 */
internal fun remoteConnector(
    routes: TailnetRouteObserver,
    onRouteLost: () -> Unit,
): VncConnector = VncSessionConnector(
    dial = AndroidVncDialer(routes, onRouteLost),
    routeObservation = routes::observe,
    resolver = MachineAddressResolver.System,
)
