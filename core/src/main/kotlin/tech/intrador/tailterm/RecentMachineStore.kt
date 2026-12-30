package tech.intrador.tailterm

/**
 * The names of the Machines the owner opened most recently in a Session, newest first. Names
 * only: public data, nothing secret.
 */
interface RecentMachineStore {
    suspend fun load(): List<String>
    suspend fun save(machines: List<String>)
}

/** A [RecentMachineStore] that forgets everything when the process ends; for tests and as a default. */
class InMemoryRecentMachineStore : RecentMachineStore {
    @Volatile
    private var machines: List<String> = emptyList()

    override suspend fun load(): List<String> = machines

    override suspend fun save(machines: List<String>) {
        this.machines = machines.toList()
    }
}
