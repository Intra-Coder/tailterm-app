package tech.intrador.tailterm

/** Public preferences for a Machine; a missing override means use its OS default. */
data class MachineOptions(
    val loginUserOverride: String? = null,
    val autoTmux: Boolean = false,
)

/**
 * Persists options independently of discovery, keyed by Machine name ([Machine.name]). Saving the
 * default [MachineOptions] forgets a Machine's options.
 */
interface MachineOptionsStore {
    suspend fun read(): Map<String, MachineOptions>
    suspend fun save(machine: String, options: MachineOptions)
}
