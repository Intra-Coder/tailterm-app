package tech.intrador.tailterm

internal class InMemorySeedStore(private val loginUser: String = "") : SeedStore {
    private var seeds = emptyList<String>()

    override suspend fun targets(): List<Machine> = seeds.map { Machine(it, loginUser = loginUser) }

    override suspend fun load(): List<String> = seeds

    override suspend fun save(seeds: List<String>) {
        this.seeds = seeds.toList()
    }
}

internal suspend fun savedSeeds(vararg seeds: String, loginUser: String = ""): InMemorySeedStore =
    InMemorySeedStore(loginUser).apply { save(seeds.toList()) }
