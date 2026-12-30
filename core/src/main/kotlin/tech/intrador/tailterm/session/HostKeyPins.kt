package tech.intrador.tailterm.session

import java.util.Base64
import org.connectbot.sshlib.KeyFingerprint
import org.connectbot.sshlib.PublicKey
import tech.intrador.tailterm.HostKeyStore
import tech.intrador.tailterm.Machine

/**
 * A host key a Machine is pinned to, held as one OpenSSH `type base64` [line]: the form Tailscale
 * publishes in `sshHostKeys` and the phone remembers. A line that cannot be decoded still pins,
 * but matches no key.
 */
internal class PinnedKey private constructor(val line: String) {
    private val fields = line.split(WHITESPACE)

    /** The key type the line names, e.g. `ssh-ed25519`; null for a blank line. */
    val type: String? = fields.firstOrNull()?.takeIf { it.isNotEmpty() }

    private val encoded: ByteArray? = fields.getOrNull(1)?.let { blob ->
        try {
            Base64.getDecoder().decode(blob)
        } catch (_: IllegalArgumentException) {
            null
        }
    }

    /** True when [key] is this key, compared by its SSH wire encoding. */
    fun matches(key: PublicKey): Boolean = encoded?.contentEquals(key.encoded) == true

    companion object {
        fun parse(line: String): PinnedKey = PinnedKey(line.trim())

        fun of(key: PublicKey): PinnedKey = PinnedKey("${key.type} ${Base64.getEncoder().encodeToString(key.encoded)}")
    }
}

/**
 * The host keys a Machine must present: the ones Tailscale publishes for it, otherwise the ones
 * the phone remembers. Null when it has neither.
 */
internal suspend fun HostKeyStore.pinsFor(machine: Machine): List<PinnedKey>? =
    machine.hostKeys.ifEmpty { remembered(machine.name) }.ifEmpty { null }?.map(PinnedKey::parse)

/** True when [key] matches one of these pins. */
internal fun List<PinnedKey>.matches(key: PublicKey): Boolean = any { it.matches(key) }

/** Trust on first use: pins [machine] to [key] alone from now on. */
internal suspend fun HostKeyStore.pin(machine: Machine, key: PublicKey) {
    remember(machine.name, listOf(PinnedKey.of(key).line))
}

/** [key] as shown to the owner. */
internal fun hostKey(key: PublicKey): HostKey = HostKey(key.type, KeyFingerprint.sha256(key.encoded))

/**
 * [defaults] (sshlib's comma-separated host key algorithms) with those that yield a pinned key
 * type moved to the front, so a Machine offering several key types presents a pinned one.
 */
internal fun preferPinnedAlgorithms(defaults: String, pins: List<PinnedKey>?): String {
    val types = pins.orEmpty().mapNotNull { it.type }.toSet()
    if (types.isEmpty()) return defaults
    val (pinned, others) = defaults.split(',').partition { keyType(it) in types }
    return (pinned + others).joinToString(",")
}

private fun keyType(algorithm: String): String = if (algorithm.startsWith("rsa-sha2-")) "ssh-rsa" else algorithm

private val WHITESPACE = Regex("\\s+")
