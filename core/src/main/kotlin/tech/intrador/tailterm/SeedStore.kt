package tech.intrador.tailterm

/** Stores MagicDNS short names in discovery order. An empty list is a saved configuration. */
interface SeedStore {
    suspend fun load(): List<String>
    /** Targets built from one snapshot of the saved list and its Login user. */
    suspend fun targets(): List<Machine> = load().map(MachineDirectory::seedMachine)

    suspend fun save(seeds: List<String>)
}

/** The account used when a Machine has no Login user of its own. */
data class MachineLoginDefaults(val sharedUser: String? = null, val legacy: Boolean = false) {
    fun forOs(os: MachineOs?): String? =
        sharedUser ?: if (legacy) Machine.defaultLoginUser(os) else null
}

/** Seed order and the account that survives changes to that order. */
data class SeedSettings(
    val names: List<String>,
    val loginUser: String?,
    val retainLegacyLogin: Boolean = false,
) {
    val loginDefaults: MachineLoginDefaults
        get() = MachineLoginDefaults(loginUser, loginUser == null && (retainLegacyLogin || names.isNotEmpty()))

    fun saving(seeds: List<String>, editedUser: String? = null): SeedSettings {
        val user = editedUser?.trim()?.takeIf { it.isNotEmpty() } ?: loginUser
        return SeedSettings(seeds, user, user == null && loginDefaults.legacy)
    }
}
