package tech.intrador.tailterm.session

import java.net.Inet4Address
import java.net.InetAddress
import tech.intrador.tailterm.Machine

/** Route evidence for a Machine, not VPN provider identity or proof of reachability. */
enum class VpnRoute { Present, Absent, Unknown }

/**
 * One network the app can see, as Android reports it: whether it is a VPN, and its unicast
 * routes. [vpn] or [routes] is null when Android did not report it.
 */
data class ObservedNetwork(val vpn: Boolean?, val routes: List<IpRoute>?)

/** A unicast route to the [prefixLength]-bit prefix of [destination]. */
data class IpRoute(val destination: InetAddress, val prefixLength: Int) {
    /** A route to the numeric address [destination], e.g. `100.64.0.0` or `fd7a:115c:a1e0::`. */
    constructor(destination: String, prefixLength: Int) :
        this(requireNotNull(numericAddress(destination)) { "Not a numeric address: $destination" }, prefixLength)

    operator fun contains(address: InetAddress): Boolean {
        val prefix = destination.address
        val bytes = address.address
        if (prefix.size != bytes.size || prefixLength !in 0..prefix.size * 8) return false
        return (0 until prefixLength).all { bit -> bitAt(prefix, bit) == bitAt(bytes, bit) }
    }

    /** True when this route and [other] share at least one address. */
    fun overlaps(other: IpRoute): Boolean =
        destination.address.size == other.destination.address.size &&
            if (prefixLength <= other.prefixLength) other.destination in this else destination in other

    private fun bitAt(bytes: ByteArray, bit: Int): Int = (bytes[bit / 8].toInt() shr (7 - bit % 8)) and 1
}

/**
 * Whether any network in [networks] carries a tailnet route for [machine]: a VPN with a route to
 * one of the Machine's tailnet addresses or, when none is known, to the tailnet ranges. A route of
 * a network that is not a VPN (a carrier's CGNAT range, say) and a default route do not count.
 *
 * [VpnRoute.Absent] when no network does, which is how the app tells the Tailscale VPN is off.
 * [VpnRoute.Unknown] when the networks could not be observed ([networks] null), a VPN's routes
 * could not be read, or the Machine's numeric address lies outside the tailnet.
 */
fun tailnetRoute(machine: Machine, networks: List<ObservedNetwork>?): VpnRoute {
    val addresses = (machine.tailnetAddresses + machine.address).mapNotNull(::numericAddress)
    val inTailnet = addresses.filter(::inTailnet)
    // A literal outside the tailnet does not establish that this connection needs the VPN.
    if (addresses.isNotEmpty() && inTailnet.isEmpty()) return VpnRoute.Unknown
    if (networks == null) return VpnRoute.Unknown

    fun carries(route: IpRoute): Boolean = route.prefixLength > 0 &&
        if (inTailnet.isNotEmpty()) inTailnet.any { it in route } else TAILNET_RANGES.any(route::overlaps)

    return when {
        networks.any { it.vpn == true && it.routes.orEmpty().any(::carries) } -> VpnRoute.Present
        networks.any { it.vpn == null || it.vpn && it.routes == null } -> VpnRoute.Unknown
        else -> VpnRoute.Absent
    }
}

// Declared before TAILNET_RANGES, whose initialization parses addresses with them.
private val IPV4 = Regex("(0|[1-9][0-9]{0,2})(\\.(0|[1-9][0-9]{0,2})){3}")
private val IPV6_CHARS = Regex("[0-9A-Fa-f:.]+")

/** Tailscale's IPv4 (CGNAT) and IPv6 ULA ranges. */
private val TAILNET_RANGES = listOf(IpRoute("100.64.0.0", 10), IpRoute("fd7a:115c:a1e0::", 48))

/** True when [address] lies in one of Tailscale's ranges, 100.64.0.0/10 or fd7a:115c:a1e0::/48. */
fun inTailnet(address: InetAddress): Boolean = TAILNET_RANGES.any { address in it }

/** [text] as an address when it is an IPv4 or IPv6 literal; never a DNS lookup. */
private fun numericAddress(text: String): InetAddress? {
    if (IPV4.matches(text)) {
        val octets = text.split('.').map(String::toInt)
        if (octets.any { it > 255 }) return null
        return Inet4Address.getByAddress(ByteArray(4) { octets[it].toByte() })
    }
    if (':' !in text || !IPV6_CHARS.matches(text)) return null
    // A literal containing ':' is parsed, not resolved.
    return try {
        InetAddress.getByName(text)
    } catch (_: java.net.UnknownHostException) {
        null
    }
}
