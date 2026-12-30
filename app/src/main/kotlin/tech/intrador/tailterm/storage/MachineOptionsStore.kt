package tech.intrador.tailterm.storage

import android.content.Context
import androidx.datastore.preferences.core.booleanPreferencesKey
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.preferencesDataStore
import kotlinx.coroutines.flow.first
import tech.intrador.tailterm.MachineOptions
import tech.intrador.tailterm.MachineOptionsStore

private val Context.machineOptionsDataStore by preferencesDataStore("machine_options")

/**
 * Per-Machine options keyed by Machine name. Entries written by older versions were keyed by
 * address, which equals the name for every Machine the list could show then, so they still apply.
 */
class PreferencesMachineOptionsStore(context: Context) : MachineOptionsStore {
    private val dataStore = context.applicationContext.machineOptionsDataStore

    override suspend fun read(): Map<String, MachineOptions> {
        val preferences = dataStore.data.first()
        return preferences.asMap().keys.map { it.name.substringAfter('/') }.distinct().associateWith { machine ->
            MachineOptions(preferences[loginKey(machine)], preferences[tmuxKey(machine)] ?: false)
        }
    }

    override suspend fun save(machine: String, options: MachineOptions) {
        dataStore.edit { preferences ->
            val login = options.loginUserOverride
            if (login == null) preferences.remove(loginKey(machine)) else preferences[loginKey(machine)] = login
            if (options.autoTmux) preferences[tmuxKey(machine)] = true else preferences.remove(tmuxKey(machine))
        }
    }

    private fun loginKey(machine: String) = stringPreferencesKey("login/$machine")
    private fun tmuxKey(machine: String) = booleanPreferencesKey("tmux/$machine")
}
