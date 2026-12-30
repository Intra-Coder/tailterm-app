package tech.intrador.tailterm.storage

import android.content.Context
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.preferencesDataStore
import kotlinx.coroutines.flow.first
import tech.intrador.tailterm.MachineDirectory
import tech.intrador.tailterm.SeedStore

private val Context.seedPreferences by preferencesDataStore(name = "seeds")
private val seedOrder = stringPreferencesKey("order")

internal class AndroidSeedStore(context: Context) : SeedStore {
    private val preferences = context.applicationContext.seedPreferences

    override suspend fun load(): List<String> = preferences.data.first()[seedOrder]?.let {
        if (it.isEmpty()) emptyList() else it.split('\n')
    } ?: MachineDirectory.DEFAULT_SEEDS

    override suspend fun save(seeds: List<String>) {
        preferences.edit { it[seedOrder] = seeds.joinToString("\n") }
    }
}
