package tech.intrador.tailterm

internal class InMemorySeedStore : SeedStore {
    private var seeds = MachineDirectory.DEFAULT_SEEDS

    override suspend fun load(): List<String> = seeds

    override suspend fun save(seeds: List<String>) {
        this.seeds = seeds.toList()
    }
}
