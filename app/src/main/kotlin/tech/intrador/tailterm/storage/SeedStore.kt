package tech.intrador.tailterm.storage

import android.content.Context
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.preferencesDataStore
import java.io.IOException
import kotlinx.coroutines.flow.first
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.SeedStore

private val Context.seedPreferences by preferencesDataStore(name = "seeds")
private val seedOrder = stringPreferencesKey("order")
private val seedLoginUser = stringPreferencesKey("login_user")

internal data class SeedSettings(val names: List<String>, val loginUser: String?) {
    /** Lists saved before the Login user field keep their existing account. */
    val usesLegacyLogin get() = names.isNotEmpty() && loginUser == null
}

internal class AndroidSeedStore(context: Context) : SeedStore {
    private val preferences = context.applicationContext.seedPreferences

    suspend fun settings(): SeedSettings {
        val stored = preferences.data.first()
        val names = stored[seedOrder].orEmpty()
        return SeedSettings(
            if (names.isEmpty()) emptyList() else names.split('\n'),
            stored[seedLoginUser],
        )
    }

    override suspend fun load(): List<String> = settings().names

    override suspend fun targets(): List<Machine> {
        val settings = settings()
        if (settings.names.isEmpty()) return emptyList()
        val user = settings.loginUser ?: Machine.DEFAULT_LOGIN_USER
        if (user.isBlank()) throw IOException("Seed Login user is empty")
        return settings.names.map { Machine(it, loginUser = user) }
    }

    override suspend fun save(seeds: List<String>) = write(seeds, null)

    suspend fun save(seeds: List<String>, loginUser: String) = write(seeds, loginUser)

    private suspend fun write(seeds: List<String>, loginUser: String?) {
        preferences.edit {
            it[seedOrder] = seeds.joinToString("\n")
            // A list-only update leaves any configured account intact.
            if (loginUser != null) {
                if (loginUser.isBlank()) it.remove(seedLoginUser) else it[seedLoginUser] = loginUser
            }
        }
    }
}
