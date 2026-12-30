package tech.intrador.tailterm

/** Stores MagicDNS short names in discovery order. An empty list is a saved configuration. */
interface SeedStore {
    suspend fun load(): List<String>
    suspend fun save(seeds: List<String>)
}
