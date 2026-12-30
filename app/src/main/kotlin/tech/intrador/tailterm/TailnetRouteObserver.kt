package tech.intrador.tailterm

import android.content.Context
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.RouteInfo
import android.os.Build
import java.net.InetAddress
import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.update
import tech.intrador.tailterm.session.IpRoute
import tech.intrador.tailterm.session.ObservedNetwork
import tech.intrador.tailterm.session.VpnRoute
import tech.intrador.tailterm.session.tailnetRoute

/**
 * One network as the dialer sees it: the VPN flag, its unicast routes, and the addresses assigned
 * to its interface. Any field is null when Android did not report it.
 */
internal data class ObservedRouteNetwork(
    val network: Network,
    val vpn: Boolean?,
    val routes: List<IpRoute>?,
    val linkAddresses: List<InetAddress>?,
)

/**
 * Observes the routes of every network Tailterm can see, not the identity or status of the VPN
 * provider. One instance lives as long as the app; its callback is never unregistered.
 */
internal class TailnetRouteObserver(context: Context) {
    private val manager = context.getSystemService(ConnectivityManager::class.java)
    private val capabilities = ConcurrentHashMap<Network, NetworkCapabilities>()
    private val links = ConcurrentHashMap<Network, LinkProperties>()
    private val changes = MutableStateFlow(0)

    init {
        // No capability required: every network that applies to this app, VPNs included.
        val everyNetwork = NetworkRequest.Builder().clearCapabilities().build()
        manager.registerNetworkCallback(
            everyNetwork,
            object : ConnectivityManager.NetworkCallback() {
                override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) {
                    capabilities[network] = caps
                    changes.update { it + 1 }
                }

                override fun onLinkPropertiesChanged(network: Network, properties: LinkProperties) {
                    links[network] = properties
                    changes.update { it + 1 }
                }

                override fun onLost(network: Network) {
                    capabilities.remove(network)
                    links.remove(network)
                    changes.update { it + 1 }
                }
            },
        )
    }

    fun observe(machine: Machine): VpnRoute = tailnetRoute(machine, networks())

    /** Returns once a network carries a tailnet route for any of [machines]. */
    suspend fun awaitRoute(machines: List<Machine>) {
        changes.first { machines.any { observe(it) == VpnRoute.Present } }
    }

    /** Emits after every capability, link-properties or network-loss change. */
    internal val networkChanges: Flow<Int> get() = changes

    /** A snapshot of every visible network, including its interface addresses. */
    internal fun routeNetworks(): List<ObservedRouteNetwork> {
        // The callback reports existing networks asynchronously after registration; the default
        // network is read directly too, so a check made right after startup still sees it.
        val seen = (capabilities.keys + links.keys + listOfNotNull(manager.activeNetwork)).toSet()
        return seen.map { network ->
            val caps = capabilities[network] ?: manager.getNetworkCapabilities(network)
            val properties = links[network] ?: manager.getLinkProperties(network)
            ObservedRouteNetwork(
                network = network,
                vpn = caps?.hasTransport(NetworkCapabilities.TRANSPORT_VPN),
                routes = properties?.routes
                    ?.filter(::isUnicast)
                    ?.map { IpRoute(it.destination.address, it.destination.prefixLength) },
                linkAddresses = properties?.linkAddresses?.map { it.address },
            )
        }
    }

    private fun networks(): List<ObservedNetwork> =
        routeNetworks().map { ObservedNetwork(vpn = it.vpn, routes = it.routes) }
}

/**
 * Whether [route] sends traffic, as opposed to an unreachable or throw route.
 *
 * `RouteInfo.getType()` and `RTN_UNICAST` are public only from API 33
 * (https://developer.android.com/reference/android/net/RouteInfo#getType()); on API 31–32 the type
 * cannot be read, and every route counts as unicast. A VpnService app such as Tailscale can only add
 * unicast routes there: `VpnService.Builder.excludeRoute`, which makes throw routes, is API 33
 * (https://developer.android.com/reference/android/net/VpnService.Builder#excludeRoute(android.net.IpPrefix)).
 * The other routes Android 12 puts on a VPN are an unreachable default route for a blocked address
 * family, which tailnetRoute ignores, and those of the built-in IKEv2 and legacy VPNs, which cannot
 * run alongside Tailscale (https://developer.android.com/reference/android/net/VpnService):
 * https://android.googlesource.com/platform/frameworks/base/+/refs/heads/android12L-release/services/core/java/com/android/server/connectivity/Vpn.java
 */
private fun isUnicast(route: RouteInfo): Boolean =
    Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU || route.type == RouteInfo.RTN_UNICAST
