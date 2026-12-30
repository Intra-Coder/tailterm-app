package tech.intrador.tailterm

import kotlinx.serialization.SerializationException
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull

/**
 * Reads the Machines out of `tailscale status --json`.
 *
 * Field names follow `Status` and `PeerStatus` in tailscale's `ipn/ipnstate/ipnstate.go`.
 */
internal object TailscaleStatus {
    /**
     * The peers that run Linux or macOS and carry SSH host keys, plus the Seed itself (`Self`),
     * which never carries host keys but is known to accept SSH because it answered. Null when
     * [json] is not a status document.
     */
    fun machines(json: String): List<Machine>? {
        val root = parse(json) ?: return null
        val self = root["Self"] as? JsonObject ?: return null
        val peers = (root["Peer"] as? JsonObject)?.values.orEmpty().filterIsInstance<JsonObject>()
        val seed = machine(self, online = true)
        val peerMachines = peers.mapNotNull { peer ->
            machine(peer, online = peer.flag("Online") && !peer.flag("Expired"))?.takeIf { it.hostKeys.isNotEmpty() }
        }
        return listOfNotNull(seed) + peerMachines
    }

    private fun parse(json: String): JsonObject? =
        try {
            Json.parseToJsonElement(json) as? JsonObject
        } catch (_: SerializationException) {
            null
        } catch (_: IllegalArgumentException) {
            null
        }

    private fun machine(node: JsonObject, online: Boolean): Machine? {
        val os = when (node.text("OS")) {
            "linux" -> MachineOs.LINUX
            "macOS" -> MachineOs.MACOS
            else -> return null
        }
        val magicDnsName = node.text("DNSName")?.removeSuffix(".")?.takeIf { it.isNotBlank() } ?: return null
        val name = magicDnsName.substringBefore('.')
        return Machine(
            address = name,
            loginUser = Machine.defaultLoginUser(os),
            name = name,
            os = os,
            magicDnsName = magicDnsName,
            tailnetAddresses = node.texts("TailscaleIPs"),
            online = online,
            hostKeys = node.texts("sshHostKeys").map { it.trim() }.filter { it.isNotEmpty() },
        )
    }

    private fun JsonObject.text(key: String): String? = (this[key] as? JsonPrimitive)?.takeIf { it.isString }?.content

    private fun JsonObject.texts(key: String): List<String> =
        (this[key] as? JsonArray).orEmpty().mapNotNull { element: JsonElement ->
            (element as? JsonPrimitive)?.takeIf { it.isString }?.content
        }

    private fun JsonObject.flag(key: String): Boolean = (this[key] as? JsonPrimitive)?.booleanOrNull ?: false
}
