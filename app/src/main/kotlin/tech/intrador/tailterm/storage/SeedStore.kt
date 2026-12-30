package tech.intrador.tailterm.storage

import android.content.Context
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.booleanPreferencesKey
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.preferencesDataStore
import java.io.IOException
import kotlinx.coroutines.flow.first
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.SeedSettings
import tech.intrador.tailterm.SeedStore

private val Context.seedPreferences by preferencesDataStore(name = "seeds")
private val seedOrder = stringPreferencesKey("order")
private val seedLoginUser = stringPreferencesKey("login_user")

private val retainLegacyLogin = booleanPreferencesKey("retain_legacy_login")

private fun Preferences.seedSettings() = SeedSettings(
    names = this[seedOrder]?.takeIf { it.isNotEmpty() }?.split('\n').orEmpty(),
    loginUser = this[seedLoginUser],
    retainLegacyLogin = this[retainLegacyLogin] == true,
)

internal class AndroidSeedStore(context: Context) : SeedStore {
    private val preferences = context.applicationContext.seedPreferences

    suspend fun settings(): SeedSettings = preferences.data.first().seedSettings()

    override suspend fun load(): List<String> = settings().names

    override suspend fun targets(): List<Machine> {
        val settings = settings()
        if (settings.names.isEmpty()) return emptyList()
        val user = settings.loginDefaults.forOs(null).orEmpty()
        if (user.isBlank()) throw IOException("Seed Login user is empty")
        return settings.names.map { Machine(it, loginUser = user) }
    }

    override suspend fun save(seeds: List<String>) = write(seeds, null)

    suspend fun save(seeds: List<String>, loginUser: String) = write(seeds, loginUser)

    private suspend fun write(seeds: List<String>, loginUser: String?) {
        preferences.edit { stored ->
            val next = stored.seedSettings().saving(seeds, loginUser)
            stored[seedOrder] = next.names.joinToString("\n")
            next.loginUser?.let { stored[seedLoginUser] = it }
            if (next.retainLegacyLogin) stored[retainLegacyLogin] = true else stored.remove(retainLegacyLogin)
        }
    }
}
