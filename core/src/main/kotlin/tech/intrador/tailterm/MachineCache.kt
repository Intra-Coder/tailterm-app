package tech.intrador.tailterm

import kotlinx.serialization.json.Json

/**
 * Stores the last usable discovery result: the Machines a Seed reported and the [ListSource] of
 * that answer, saved and loaded as one [MachineList]. Machines contain public data only.
 */
interface MachineCache {
    suspend fun load(): MachineList
    suspend fun save(list: MachineList)
}

object MachineCacheJson {
    private val json = Json { ignoreUnknownKeys = true }

    fun encode(machines: List<Machine>): String = json.encodeToString(machines)
    fun decode(payload: String): List<Machine> = json.decodeFromString(payload)
}
