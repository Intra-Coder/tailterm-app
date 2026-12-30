package tech.intrador.tailterm.storage

import android.content.Context
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.preferencesDataStore
import kotlinx.coroutines.flow.first
import tech.intrador.tailterm.ManualMachineStore

private val Context.manualMachinePreferences by preferencesDataStore(name = "manual_machines")
private val manualNames = stringPreferencesKey("names")

/**
 * The manually added Machines' names in their own DataStore file, one per line in the order
 * added. Names only: nothing secret is written. The file is not backed up (`allowBackup="false"`).
 */
internal class DataStoreManualMachineStore(context: Context) : ManualMachineStore {
    private val preferences = context.applicationContext.manualMachinePreferences

    override suspend fun load(): List<String> =
        preferences.data.first()[manualNames]?.split('\n')?.filter { it.isNotBlank() }.orEmpty()

    override suspend fun save(machines: List<String>) {
        preferences.edit { preferences ->
            if (machines.isEmpty()) preferences.remove(manualNames) else preferences[manualNames] = machines.joinToString("\n")
        }
    }
}
