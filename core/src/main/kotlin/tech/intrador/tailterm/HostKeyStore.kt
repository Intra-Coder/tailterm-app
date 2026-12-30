package tech.intrador.tailterm

import java.util.concurrent.ConcurrentHashMap

/**
 * The SSH host keys the phone remembers per Machine, keyed by Machine name (ADR 0001).
 *
 * Holds public keys only, one OpenSSH `type base64` line each: a Seed's key trusted on first
 * contact, a manual Machine's key the owner confirmed on first use, and the keys a Seed response
 * publishes, which replace whatever was remembered.
 */
interface HostKeyStore {
    /** The keys remembered for the Machine named [machine]; empty when none. */
    suspend fun remembered(machine: String): List<String>

    /** Replaces the keys remembered for the Machine named [machine] with [keys]; empty forgets them. */
    suspend fun remember(machine: String, keys: List<String>)
}

/** A [HostKeyStore] that forgets everything when the process ends; for tests and as a default. */
class InMemoryHostKeyStore : HostKeyStore {
    private val keys = ConcurrentHashMap<String, List<String>>()

    override suspend fun remembered(machine: String): List<String> = keys[machine].orEmpty()

    override suspend fun remember(machine: String, keys: List<String>) {
        this.keys[machine] = keys.toList()
    }
}
