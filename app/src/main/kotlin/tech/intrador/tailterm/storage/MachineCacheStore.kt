package tech.intrador.tailterm.storage

import android.content.Context
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.longPreferencesKey
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.preferencesDataStore
import java.io.IOException
import kotlinx.coroutines.flow.first
import tech.intrador.tailterm.ListSource
import tech.intrador.tailterm.MachineCache
import tech.intrador.tailterm.MachineCacheJson
import tech.intrador.tailterm.MachineList

private val Context.machineCache by preferencesDataStore(name = "machine_cache")

class MachineCacheStore(context: Context) : MachineCache {
    private val store = context.applicationContext.machineCache
    private val snapshot = stringPreferencesKey("machines")
    private val sourceSeed = stringPreferencesKey("source_seed")
    private val sourceUpdatedAt = longPreferencesKey("source_updated_at")

    /**
     * The Machines and their source from one read of the file. A file written before sources
     * were kept has the Machines only, and loads them with no source.
     */
    override suspend fun load(): MachineList = try {
        val preferences = store.data.first()
        val machines = preferences[snapshot]?.let(MachineCacheJson::decode).orEmpty()
        val seed = preferences[sourceSeed]
        val updatedAt = preferences[sourceUpdatedAt]
        MachineList(machines, if (seed != null && updatedAt != null) ListSource(seed, updatedAt) else null)
    } catch (_: IOException) {
        MachineList.EMPTY
    } catch (_: IllegalArgumentException) {
        MachineList.EMPTY
    }

    /** One edit, so the Machines and the Seed and time they came from are never saved apart. */
    override suspend fun save(list: MachineList) {
        try {
            store.edit {
                it[snapshot] = MachineCacheJson.encode(list.machines)
                val source = list.source
                if (source != null) {
                    it[sourceSeed] = source.seed
                    it[sourceUpdatedAt] = source.updatedAt
                } else {
                    it.remove(sourceSeed)
                    it.remove(sourceUpdatedAt)
                }
            }
        } catch (_: IOException) {
            // A storage failure must not prevent using the Machines the Seed returned.
        }
    }
}
