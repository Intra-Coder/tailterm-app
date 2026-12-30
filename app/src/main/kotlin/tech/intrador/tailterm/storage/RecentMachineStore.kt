package tech.intrador.tailterm.storage

import android.content.Context
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.preferencesDataStore
import kotlinx.coroutines.flow.first
import tech.intrador.tailterm.RecentMachineStore

private val Context.recentMachinePreferences by preferencesDataStore(name = "recent_machines")
private val recentNames = stringPreferencesKey("names")

/**
 * The recent Machines' names in their own DataStore file, one per line, newest first. Names only:
 * nothing secret is written. The file is not backed up (`allowBackup="false"`).
 */
internal class DataStoreRecentMachineStore(context: Context) : RecentMachineStore {
    private val preferences = context.applicationContext.recentMachinePreferences

    override suspend fun load(): List<String> =
        preferences.data.first()[recentNames]?.split('\n')?.filter { it.isNotBlank() }.orEmpty()

    override suspend fun save(machines: List<String>) {
        preferences.edit { preferences ->
            if (machines.isEmpty()) preferences.remove(recentNames) else preferences[recentNames] = machines.joinToString("\n")
        }
    }
}
