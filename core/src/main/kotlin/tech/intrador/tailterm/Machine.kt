package tech.intrador.tailterm

import kotlinx.serialization.Serializable

/** Operating systems a Machine can run; Tailscale SSH serves only these. */
enum class MachineOs {
    LINUX,
    MACOS,
}

/**
 * A tailnet node that accepts SSH.
 *
 * @property address MagicDNS name or tailnet (100.x) address a Session connects to. Discovered
 *   Machines use the first label of their MagicDNS name, manual Machines what the owner typed.
 * @property loginUser The local account a Session logs in as.
 * @property name What the owner sees and the Machine's identity in every per-Machine store
 *   (remembered host keys, options, manual Machines): the first label of the MagicDNS name, or
 *   the name or address the owner typed for a manual Machine.
 * @property os Null when unknown, as for a manual Machine no Seed reports.
 * @property magicDnsName Full MagicDNS name without the trailing dot, when known.
 * @property tailnetAddresses Tailscale IPs, IPv4 first as Tailscale reports them.
 * @property online Connected to the tailnet with an unexpired node key.
 * @property hostKeys SSH host keys the tailnet reports, one OpenSSH `type base64` line each.
 * @property autoTmux Whether interactive Sessions attach to or create the mobile tmux session.
 * @property manual Added by the owner rather than discovered from a Seed.
 */
@Serializable
data class Machine(
    val address: String,
    val loginUser: String = DEFAULT_LOGIN_USER,
    val name: String = address,
    val os: MachineOs? = null,
    val magicDnsName: String? = null,
    val tailnetAddresses: List<String> = emptyList(),
    val online: Boolean = true,
    val hostKeys: List<String> = emptyList(),
    val manual: Boolean = false,
    val autoTmux: Boolean = false,
) {
    companion object {
        /** Login user on Linux and for a manual Machine no Seed reports as macOS. */
        const val DEFAULT_LOGIN_USER = "alex"

        /** Login user on macOS. */
        const val MACOS_LOGIN_USER = "macuser"

        /** The default Login user for a Machine running [os]. */
        fun defaultLoginUser(os: MachineOs?): String =
            if (os == MachineOs.MACOS) MACOS_LOGIN_USER else DEFAULT_LOGIN_USER
    }
}
