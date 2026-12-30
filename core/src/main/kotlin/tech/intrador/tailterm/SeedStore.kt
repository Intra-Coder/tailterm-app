package tech.intrador.tailterm

/** Stores MagicDNS short names in discovery order. An empty list is a saved configuration. */
interface SeedStore {
    suspend fun load(): List<String>
    /** Targets built from one snapshot of the saved list and its Login user. */
    suspend fun targets(): List<Machine> = load().map(MachineDirectory::seedMachine)

    suspend fun save(seeds: List<String>)
}
