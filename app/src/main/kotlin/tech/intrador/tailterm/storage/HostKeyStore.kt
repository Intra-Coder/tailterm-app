package tech.intrador.tailterm.storage

import android.content.Context
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.preferencesDataStore
import kotlinx.coroutines.flow.first
import tech.intrador.tailterm.HostKeyStore

/**
 * Remembered SSH host keys in their own DataStore file, one entry per Machine name holding its
 * OpenSSH `type base64` lines. Public keys only: nothing secret is written. The file is not backed
 * up (`allowBackup="false"`).
 */
class DataStoreHostKeyStore(private val dataStore: DataStore<Preferences>) : HostKeyStore {
    override suspend fun remembered(machine: String): List<String> =
        dataStore.data.first()[entry(machine)]?.lines()?.filter { it.isNotBlank() }.orEmpty()

    override suspend fun remember(machine: String, keys: List<String>) {
        dataStore.edit { preferences ->
            if (keys.isEmpty()) {
                preferences.remove(entry(machine))
            } else {
                preferences[entry(machine)] = keys.joinToString("\n") { it.trim() }
            }
        }
    }

    private fun entry(machine: String) = stringPreferencesKey(machine)
}

private val Context.hostKeyDataStore: DataStore<Preferences> by preferencesDataStore(name = "host_keys")

/** The app's remembered host keys, shared by every Session connector and the Machine directory. */
fun Context.hostKeyStore(): HostKeyStore = DataStoreHostKeyStore(applicationContext.hostKeyDataStore)
